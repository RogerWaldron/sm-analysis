import Foundation
import FoundationModels

enum OutreachPitchTone: String, CaseIterable, Identifiable, Sendable {
    case casualDM = "Casual DM"
    case paidUGC = "Paid UGC Pitch"
    case affiliate = "Collab / Affiliate"

    var id: String { rawValue }
}

private func outreachText(_ text: String?) -> String? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
}

struct OutreachEvidence: Equatable, Sendable {
    struct FeaturedPost: Equatable, Sendable {
        let title: String?
        let views: Int
        let ratio: Double?
        let hook: String?
    }

    let creatorID: String
    let displayName: String
    let handle: CreatorHandle?
    let platform: Platform?
    let post: FeaturedPost?

    init(creator: Creator, library: Library) {
        creatorID = creator.id
        displayName = creator.displayName
        var best: (video: Video, views: Int)?
        for video in library.videos where video.creatorId == creator.id {
            guard let views = video.views, views >= 0 else { continue }
            if let best {
                if best.views > views { continue }
                if best.views == views,
                   (best.video.platform.rawValue, best.video.postId) <= (video.platform.rawValue, video.postId) { continue }
            }
            best = (video, views)
        }
        if let (video, views) = best {
            handle = video.handle.isPlaceholder ? nil : video.handle
            platform = video.platform
            post = FeaturedPost(title: outreachText(video.title), views: views,
                                ratio: library.punchAboveWeight(views: views, platform: video.platform, handle: video.handle)?.ratio,
                                hook: outreachText(video.hookType) ?? outreachText(video.deconstruction?.hookType))
        } else {
            let account = creator.accounts.first { !$0.handle.isPlaceholder } ?? creator.primaryAccount
            handle = account.flatMap { $0.handle.isPlaceholder ? nil : $0.handle }
            platform = account?.platform
            post = nil
        }
    }
}

struct OutreachSettings: Equatable, Sendable {
    let tone: OutreachPitchTone
    let productContext: String

    init(tone: OutreachPitchTone = .paidUGC, productContext: String = "") {
        self.tone = tone
        self.productContext = productContext.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var product: String { productContext.isEmpty ? "our mobile app" : productContext }
}

struct CreatorOutreachDraft: Equatable, Sendable {
    let evidence: OutreachEvidence
    let settings: OutreachSettings
    let subject: String
    let message: String
    let generatedByModel: Bool

    func refined(subject: String, message: String) throws -> Self {
        guard let subject = outreachText(subject), let message = outreachText(message) else {
            throw RefinementError.emptyResponse
        }
        return Self(evidence: evidence, settings: settings, subject: subject, message: message, generatedByModel: true)
    }

    enum RefinementError: Error { case emptyResponse }
}

@Generable
private struct GeneratedOutreachDraft {
    @Guide(description: "Concise email subject line under 60 characters.")
    var subject: String
    @Guide(description: "Short, personalized, human-sounding DM or outreach pitch (3-5 sentences max) using only the supplied creator and video facts. Avoid robotic corporate fluff.")
    var message: String
}

enum CreatorOutreachDrafter {
    static func instantDraft(evidence: OutreachEvidence, settings: OutreachSettings = OutreachSettings()) -> CreatorOutreachDraft {
        let recipient = evidence.handle?.display ?? evidence.displayName
        let videoRef = evidence.post.map { post in
            let title = post.title.map { "“\($0)”" } ?? "your video"
            return "\(title) (\(SwissNumber.compact(post.views)) views)"
        }
        let hookNote = evidence.post?.hook.map { " Your \($0.lowercased()) opening hook stood out right away." } ?? ""
        let ratioNote = evidence.post?.ratio.flatMap {
            $0 >= Library.punchAboveWeightThreshold ? " Getting \($0.formatted(.number.precision(.fractionLength(1))))× your audience size on that post is seriously impressive." : nil
        } ?? ""
        let subject: String
        let message: String
        switch settings.tone {
        case .casualDM:
            subject = evidence.post == nil ? "Quick collaboration idea" : "Quick idea after watching your \(evidence.platform?.displayName ?? "") video"
            let opening = videoRef.map { "Just watched \($0) and loved how naturally you broke it down." } ?? "I wanted to reach out about a collaboration."
            message = """
                Hey \(recipient) — \(opening)\(hookNote)\(ratioNote)

                We're building \(settings.product) and think your style would resonate huge with our audience. Would you be open to a quick paid collab or UGC clip this month? Happy to send over a 1-paragraph brief and rates!
                """
        case .paidUGC:
            subject = "Paid UGC partnership — \(recipient) × \(settings.productContext.isEmpty ? "Creator Collab" : settings.productContext)"
            let opening = videoRef.map { "I enjoyed \($0)." } ?? "I'd love to work with you on a paid collaboration."
            message = """
                Hi \(evidence.displayName),

                \(opening)\(hookNote)\(ratioNote)

                We're looking for 2–3 authentic short-form UGC videos for \(settings.product) (no forced scripts, built around your natural hook pacing). Could you share your rates for a 30s UGC video + usage rights?
                """
        case .affiliate:
            subject = "Creator partner invite for \(recipient)"
            let opening = videoRef.map { "Really enjoyed \($0)." } ?? "I wanted to invite you to our creator partner program."
            message = """
                Hey \(recipient)! \(opening)\(hookNote)\(ratioNote)

                We're inviting a small group of standout creators to partner on \(settings.product) with both a flat base fee and recurring revenue share. Interested in taking a quick look?
                """
        }
        return CreatorOutreachDraft(evidence: evidence, settings: settings, subject: subject, message: message, generatedByModel: false)
    }

    struct RefinementInput: Equatable, Sendable {
        let id: UUID
        let draft: CreatorOutreachDraft
        let message: String

        func prompt() throws -> String {
            let evidence = draft.evidence
            var payload: [String: Any] = [
                "currentDraft": message,
                "creatorName": evidence.displayName,
                "tone": draft.settings.tone.rawValue,
                "productContext": draft.settings.product
            ]
            payload["creatorHandle"] = evidence.handle?.display
            payload["platform"] = evidence.platform?.displayName
            payload["bestVideoTitle"] = evidence.post?.title
            payload["bestViews"] = evidence.post?.views
            payload["viewsToFollowersRatio"] = evidence.post?.ratio
            payload["topHookStyle"] = evidence.post?.hook
            let bytes = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    @MainActor static func refine(
        _ input: RefinementInput,
        current: () -> RefinementInput?,
        enhance: (RefinementInput) async -> (CreatorOutreachDraft?, String?),
        publish: (CreatorOutreachDraft?, String?) -> Void
    ) async {
        guard current() == input, !Task.isCancelled else { return }
        let (result, note) = await enhance(input)
        guard current() == input, !Task.isCancelled else { return }
        publish(result, note)
    }

    static func enhanceWithAI(_ input: RefinementInput) async -> (CreatorOutreachDraft?, String?) {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            return (nil, "Apple Intelligence unavailable. Your draft was kept.")
        }
        let instructions = """
            You are a founder writing a short, warm outreach DM to a social media creator.
            Keep it concise (3–4 sentences). Mention a specific video, metric or hook only if supplied.
            """
        do {
            let prompt = try input.prompt()
            let result: CreatorOutreachDraft? = try await withThrowingTaskGroup(of: CreatorOutreachDraft?.self) { group in
                group.addTask {
                    let session = LanguageModelSession(model: model, instructions: instructions)
                    #if compiler(>=6.4)
                    let options = GenerationOptions(samplingMode: .greedy)
                    #else
                    let options = GenerationOptions(sampling: .greedy)
                    #endif
                    let res = try await session.respond(to: prompt, generating: GeneratedOutreachDraft.self, options: options)
                    return try input.draft.refined(subject: res.content.subject, message: res.content.message)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(10))
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
            return (result, result == nil ? "Apple Intelligence timed out. Your draft was kept." : nil)
        } catch CreatorOutreachDraft.RefinementError.emptyResponse {
            return (nil, "Apple Intelligence returned an incomplete pitch. Your draft was kept.")
        } catch {
            return (nil, "Apple Intelligence could not refine the pitch. Your draft was kept.")
        }
    }
}

enum OutreachClipboard {
    enum CopyError: LocalizedError {
        case emptyMessage, writeFailed

        var errorDescription: String? {
            switch self {
            case .emptyMessage: "Enter a message before copying."
            case .writeFailed: "The message could not be copied. Try again."
            }
        }
    }

    @MainActor static func copy(_ message: String, write: (String) -> Bool,
                                then onCopied: @MainActor () async throws -> Void) async throws {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CopyError.emptyMessage }
        guard write(message) else { throw CopyError.writeFailed }
        try await onCopied()
    }
}
