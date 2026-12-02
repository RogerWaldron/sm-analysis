import Darwin
import Foundation
import SwiftUI

enum FirecrawlKeyStore {
    private static let backendDefaultsKey = "SMAnalysis.firecrawlBackend"
    static let localURLDefaultsKey = "SMAnalysis.firecrawlLocalURL"
    static let defaultLocalURL = "http://localhost:3002"

    static func loadBackend(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> FirecrawlBackend {
        if let raw = defaults.string(forKey: backendDefaultsKey),
           let backend = FirecrawlBackend(rawValue: raw) {
            return backend
        }
        if hasEnvironmentAPIKey(environment: environment) { return .cloud }
        return .local
    }

    static func saveBackend(_ backend: FirecrawlBackend, defaults: UserDefaults = .standard) {
        defaults.set(backend.rawValue, forKey: backendDefaultsKey)
    }

    static func loadLocalURL(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        resolveLocalURL(saved: defaults.string(forKey: localURLDefaultsKey), environment: environment)
    }

    static func resolveLocalURL(saved: String?, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        nonblank(environment["FIRECRAWL_API_URL"]) ?? nonblank(saved) ?? defaultLocalURL
    }

    static func nonblank(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func saveLocalURL(_ url: String, defaults: UserDefaults = .standard) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(trimmed.isEmpty ? defaultLocalURL : trimmed, forKey: localURLDefaultsKey)
    }
    private static var keyFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return base.appending(path: "SMAnalysis/firecrawl.key")
    }

    static func load(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let env = nonblank(environment["FIRECRAWL_API_KEY"]) { return env }
        return nonblank(try? String(contentsOf: keyFileURL, encoding: .utf8))
    }

    static func hasEnvironmentAPIKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        nonblank(environment["FIRECRAWL_API_KEY"]) != nil
    }

    static func save(_ key: String, to url: URL = keyFileURL) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if unlink(url.path) != 0 && errno != ENOENT { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            return
        }
        try PrivateFile.write(Data(trimmed.utf8), to: url)
    }
}

enum PrivateFile {
    static func write(_ data: Data, to url: URL, fileManager: FileManager = .default) throws {
        let directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(UUID().uuidString)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { unlink(temporary.path) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard fchmod(descriptor, 0o600) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        try file.write(contentsOf: data)
        try file.close()
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}

enum FirecrawlService {
    static func baseURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.query == nil, parts.fragment == nil else {
            throw FirecrawlError.apiError("Enter an absolute HTTP or HTTPS Firecrawl URL without a query or fragment.")
        }
        if let range = parts.rangeOfPort, let spelling = parts.string {
            guard let port = UInt16(spelling[range]), port > 0 else {
                throw FirecrawlError.apiError("Enter a Firecrawl port between 1 and 65535.")
            }
        }
        var path = parts.percentEncodedPath
        while path.last == "/" { path.removeLast() }
        parts.percentEncodedPath = path
        guard let url = parts.url else { throw FirecrawlError.apiError("Invalid Firecrawl service URL.") }
        return url
    }

    static func localToken(environment: [String: String]) -> String? {
        FirecrawlKeyStore.nonblank(environment["FIRECRAWL_LOCAL_TOKEN"])
    }
}

struct FirecrawlConnectionDraft {
    struct Settings {
        var backend: FirecrawlBackend
        var localURL: String
        var key: String
    }

    private var original: Settings
    var edits: Settings
    let usesEnvironmentURL: Bool
    let usesEnvironmentKey: Bool

    init(defaults: UserDefaults = .standard, environment: [String: String] = ProcessInfo.processInfo.environment,
         readStoredKey: () -> String? = { FirecrawlKeyStore.load(environment: [:]) }) {
        usesEnvironmentURL = FirecrawlKeyStore.nonblank(environment["FIRECRAWL_API_URL"]) != nil
        usesEnvironmentKey = FirecrawlKeyStore.hasEnvironmentAPIKey(environment: environment)
        original = Settings(backend: FirecrawlKeyStore.loadBackend(defaults: defaults, environment: environment),
                            localURL: FirecrawlKeyStore.loadLocalURL(defaults: defaults, environment: environment),
                            key: usesEnvironmentKey ? "" : readStoredKey() ?? "")
        edits = original
    }

    var canClearKey: Bool { edits.backend == .cloud && !usesEnvironmentKey && !original.key.isEmpty }

    mutating func clearKey(writeKey: (String) throws -> Void = { try FirecrawlKeyStore.save($0) }) throws {
        guard canClearKey else { return }
        try writeKey("")
        original.key = ""
        edits.key = ""
    }

    func save(defaults: UserDefaults = .standard, writeKey: (String) throws -> Void = { try FirecrawlKeyStore.save($0) }) throws {
        let changedURL = !usesEnvironmentURL && edits.localURL != original.localURL
        let activatingLocal = edits.backend == .local && original.backend != .local
        if changedURL || activatingLocal {
            _ = try FirecrawlService.baseURL(FirecrawlKeyStore.nonblank(edits.localURL) ?? FirecrawlKeyStore.defaultLocalURL)
        }
        if edits.backend == .cloud && !usesEnvironmentKey && edits.key != original.key {
            try writeKey(edits.key)
        }
        if edits.backend != original.backend {
            FirecrawlKeyStore.saveBackend(edits.backend, defaults: defaults)
        }
        if changedURL {
            FirecrawlKeyStore.saveLocalURL(edits.localURL, defaults: defaults)
        }
    }
}

struct FirecrawlConnectionSheet: View {
    let didSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = FirecrawlConnectionDraft()
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Firecrawl Connection").font(.title2.bold())
            Picker("Backend", selection: $draft.edits.backend) {
                ForEach(FirecrawlBackend.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if draft.edits.backend == .local {
                Text("Connects to `firecrawl-local serve` on localhost (no API key needed here; Alexandria queries use your `firecrawl-local login` session).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("Local URL", text: $draft.edits.localURL, prompt: Text(FirecrawlKeyStore.defaultLocalURL))
                    .textFieldStyle(.roundedBorder)
                    .disabled(draft.usesEnvironmentURL)
                if draft.usesEnvironmentURL {
                    Text("The local URL comes from FIRECRAWL_API_URL in your environment.")
                        .font(.caption)
                }
            } else {
                Text("Connects directly to `https://api.firecrawl.dev/v2/scrape`. Stored locally with 0600 permissions in Application Support/SMAnalysis/firecrawl.key. You can also set FIRECRAWL_API_KEY in your environment.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if draft.usesEnvironmentKey {
                    Text("Currently using FIRECRAWL_API_KEY from your shell environment.")
                        .font(.caption)
                        .foregroundStyle(.blue)
                } else {
                    SecureField("fc-...", text: $draft.edits.key)
                        .textFieldStyle(.roundedBorder)
                }
            }

            if let errorMessage {
                Text(errorMessage).foregroundStyle(SwissColor.accent)
            }
            HStack {
                if draft.canClearKey {
                    Button("Clear key", role: .destructive) {
                        do {
                            try draft.clearKey()
                            errorMessage = nil
                            didSave()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    do {
                        try draft.save()
                        didSave()
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 470)
    }
}
