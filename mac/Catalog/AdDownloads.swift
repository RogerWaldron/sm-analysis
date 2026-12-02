import Foundation
import Observation

enum AdExplorerStatus: Equatable, Sendable {
    case idle
    case busy(String)
    case succeeded(String)
    case partial(message: String, warning: String)
    case failed(String)

    var isBusy: Bool {
        if case .busy = self { true } else { false }
    }
}

/// Testable `@MainActor` coordinator for `AdExplorerView` downloads and status transitions.
@MainActor
@Observable
final class AdExplorerCoordinator {
    var status: AdExplorerStatus = .idle
    @ObservationIgnored private var activeTask: Task<Void, Never>?

    @discardableResult
    func runOperation(
        activity: String,
        work: @escaping @MainActor () async -> AdExplorerStatus
    ) -> Task<Void, Never>? {
        guard !status.isBusy else { return nil }
        status = .busy(activity)
        let task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let finalStatus = await work()
            guard !Task.isCancelled, let self else { return }
            self.activeTask = nil
            self.status = finalStatus
        }
        activeTask = task
        return task
    }

    func updateActivity(_ label: String) {
        if status.isBusy {
            status = .busy(label)
        }
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        if status.isBusy {
            status = .idle
        }
    }
}

struct AdDownloadSignIn: LocalizedError {
    let platform: Platform
    var errorDescription: String? { "Sign in to a \(platform.displayName) account to download this ad." }
}

struct AdDownloadCredential: Equatable {
    let path: String
    let label: String?

    static func resolve(platform: Platform, topic: String?, creatorID: String?, fallback: String,
                        defaults: UserDefaults = .standard, now: Date = Date()) throws -> Self? {
        // The account menu overrides automatic topic/creator routing for this platform.
        let profiles = ResearchSessionStore.loadProfiles(defaults: defaults)
        let activeID = ResearchSessionStore.activeProfileID(for: platform, defaults: defaults)
        let session: ResolvedResearchSession
        if let profile = profiles.first(where: { $0.platform == platform && $0.id == activeID }) {
            session = .resolve(profile, credentials: profile.loadHeaderValue(), source: .manualOverride(profile.name), now: now)
        } else {
            session = ResearchSessionStore.resolveSession(forPlatform: platform, term: topic, creatorID: creatorID,
                profiles: profiles, topicAssignments: ResearchSessionStore.allTopicAssignments(for: platform, defaults: defaults),
                creatorAssignments: ResearchSessionStore.allCreatorAssignments(for: platform, defaults: defaults),
                now: now, loadCookie: { $0.loadHeaderValue() })
        }
        switch session {
        case .authenticated(let profile, _, _): return Self(path: profile.authFilePath, label: profile.name)
        case .needsSignIn: throw AdDownloadSignIn(platform: platform)
        case .anonymous:
            if platform == .youtube { return nil }
            guard !fallback.isEmpty, FileManager.default.isReadableFile(atPath: fallback) else {
                throw AdDownloadSignIn(platform: platform)
            }
            return Self(path: fallback, label: nil)
        }
    }
}

struct AdDownloadCommand: Equatable {
    let url: String
    let topic: String?
    let handle: CreatorHandle?
    let credential: AdDownloadCredential?

    static func post(in raw: String) -> PostKey? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let route = URLComponents(string: text), let host = route.host?.lowercased(),
              let scheme = route.scheme?.lowercased(), ["http", "https"].contains(scheme),
              route.user == nil, route.password == nil,
              route.port == nil || route.port == (scheme == "https" ? 443 : 80) else { return nil }
        let path = route.percentEncodedPath
        if ["www.tiktok.com", "m.tiktok.com", "tiktok.com"].contains(host) {
            guard scheme == "https", let match = path.wholeMatch(of: /\/@[A-Za-z0-9._-]+\/video\/([0-9]+)\/?/) else { return nil }
            return PostKey(platform: .tiktok, postId: String(match.1))
        }
        let id: String
        if host == "youtu.be", let share = path.wholeMatch(of: /\/([A-Za-z0-9_-]{6,20})\/?/) {
            id = String(share.1)
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            if path == "/watch" || path == "/watch/" {
                let values = (route.queryItems ?? []).filter { $0.name == "v" }
                guard values.count == 1, let value = values.first?.value,
                      value.wholeMatch(of: /[A-Za-z0-9_-]{6,20}/) != nil else { return nil }
                id = value
            } else if let link = path.wholeMatch(of: /\/(?:shorts|embed)\/([A-Za-z0-9_-]{6,20})\/?/) {
                id = String(link.1)
            } else { return nil }
        } else if host == "youtube-nocookie.com" || host.hasSuffix(".youtube-nocookie.com"),
                  let link = path.wholeMatch(of: /\/embed\/([A-Za-z0-9_-]{6,20})\/?/) {
            id = String(link.1)
        } else { return nil }
        return PostKey(platform: .youtube, postId: id)
    }
}

struct AdDownloadReceipt: Decodable, Equatable {
    let savedPath: String
    var publicationError: String?
    var reloadError: String?

    var warnings: [String] {
        [publicationError.map { "Could not publish topic exports. " + $0 },
         reloadError.map { "Could not refresh the catalog. " + $0 }].compactMap { $0 }
    }

    var status: AdExplorerStatus {
        let message = "Saved to " + savedPath
        let issues = warnings
        return issues.isEmpty ? .succeeded(message) : .partial(message: message, warning: issues.joined(separator: "\n"))
    }
}

extension AdExplorerCoordinator {
    typealias Download = @MainActor (AdDownloadCommand) async throws -> AdDownloadReceipt
    typealias Resolve = (Platform, String?, String?) throws -> AdDownloadCredential?

    @discardableResult
    func download(url: String, topic: String, resolve: Resolve, save: @escaping Download) throws -> Task<Void, Never>? {
        guard !status.isBusy else { return nil }
        guard let post = AdDownloadCommand.post(in: url) else {
            status = .failed("Enter a TikTok video or YouTube video link.")
            return nil
        }
        let topic = CreativeDeconstruction.nonblank(topic)
        let command = try AdDownloadCommand(url: url.trimmingCharacters(in: .whitespacesAndNewlines), topic: topic,
                                            handle: nil, credential: resolve(post.platform, topic, nil))
        return runOperation(activity: "Downloading ad…") {
            do { return try await save(command).status }
            catch { return .failed(error.localizedDescription) }
        }
    }

    @discardableResult
    func download(_ posts: [Video], selectedTopic: String?, resolve: Resolve, save: @escaping Download,
                  didSave: @escaping @MainActor (PostKey) -> Void) throws -> Task<Void, Never>? {
        guard !posts.isEmpty, !status.isBusy else { return nil }
        var rows: [(key: PostKey, handle: CreatorHandle, command: AdDownloadCommand?)] = []
        for post in posts {
            let topic = CreativeDeconstruction.nonblank(post.topic) ?? CreativeDeconstruction.nonblank(selectedTopic)
            var command: AdDownloadCommand?
            if let url = post.downloadURL?.absoluteString, AdDownloadCommand.post(in: url) == post.id {
                command = try AdDownloadCommand(url: url, topic: topic, handle: post.handle,
                                                credential: resolve(post.platform, topic, post.creatorId))
            }
            rows.append((post.id, post.handle, command))
        }
        return runOperation(activity: "Starting ad downloads…") {
            var savedCount = 0
            var issues: [String] = []
            for (index, row) in rows.enumerated() {
                guard !Task.isCancelled else { return .idle }
                guard let command = row.command else {
                    issues.append("Cannot construct a download URL for \(row.key.postId).")
                    continue
                }
                self.updateActivity("Downloading ad \(index + 1) of \(rows.count) · @\(row.handle)")
                do {
                    let receipt = try await save(command)
                    guard !Task.isCancelled else { return .idle }
                    didSave(row.key)
                    if rows.count == 1 { return receipt.status }
                    savedCount += 1
                    issues += receipt.warnings.map { "@\(row.handle) (\(row.key.postId)): " + $0 }
                } catch {
                    issues.append("@\(row.handle) (\(row.key.postId)): \(error.localizedDescription)")
                }
            }
            let message = "Downloaded \(savedCount) of \(rows.count) ads."
            if issues.isEmpty { return .succeeded(message) }
            let warning = issues.joined(separator: "\n")
            return savedCount > 0 ? .partial(message: message, warning: warning) : .failed(warning)
        }
    }
}
