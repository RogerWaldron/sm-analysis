import Darwin
import Foundation
import SwiftUI

enum FirecrawlKeyStore {
    private static let backendDefaultsKey = "SMAnalysis.firecrawlBackend"
    private static let localURLDefaultsKey = "SMAnalysis.firecrawlLocalURL"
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
        if let env = environment["FIRECRAWL_API_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        if let saved = defaults.string(forKey: localURLDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return saved
        }
        return defaultLocalURL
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
        if let env = environment["FIRECRAWL_API_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        guard let raw = try? String(contentsOf: keyFileURL, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func hasEnvironmentAPIKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if let env = environment["FIRECRAWL_API_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return true
        }
        return false
    }

    static var isFromEnvironment: Bool {
        hasEnvironmentAPIKey()
    }

    static func save(_ key: String, to url: URL = keyFileURL) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if unlink(url.path) != 0 && errno != ENOENT { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            return
        }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(UUID().uuidString)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { unlink(temporary.path) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: Data(trimmed.utf8))
        try file.close()
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}

struct FirecrawlConnectionDraft {
    var backend: FirecrawlBackend
    var localURL: String
    var key: String

    func save(defaults: UserDefaults = .standard, environment: [String: String] = ProcessInfo.processInfo.environment,
              writeKey: (String) throws -> Void = { try FirecrawlKeyStore.save($0) }) throws {
        if backend == .cloud && !FirecrawlKeyStore.hasEnvironmentAPIKey(environment: environment) {
            try writeKey(key)
        }
        FirecrawlKeyStore.saveBackend(backend, defaults: defaults)
        FirecrawlKeyStore.saveLocalURL(localURL, defaults: defaults)
    }
}

struct FirecrawlConnectionSheet: View {
    let didSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = FirecrawlConnectionDraft(backend: FirecrawlKeyStore.loadBackend(),
        localURL: FirecrawlKeyStore.loadLocalURL(), key: FirecrawlKeyStore.isFromEnvironment ? "" : FirecrawlKeyStore.load() ?? "")
    @State private var hasStoredKey = FirecrawlKeyStore.load() != nil
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Firecrawl Connection").font(.title2.bold())
            Picker("Backend", selection: $draft.backend) {
                ForEach(FirecrawlBackend.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if draft.backend == .local {
                Text("Connects to `firecrawl-local serve` on localhost (no API key needed here; Alexandria queries use your `firecrawl-local login` session).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("Local URL", text: $draft.localURL, prompt: Text(FirecrawlKeyStore.defaultLocalURL))
                    .textFieldStyle(.roundedBorder)
            } else {
                Text("Connects directly to `https://api.firecrawl.dev/v2/scrape`. Stored locally with 0600 permissions in Application Support/SMAnalysis/firecrawl.key. You can also set FIRECRAWL_API_KEY in your environment.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if FirecrawlKeyStore.isFromEnvironment {
                    Text("Currently using FIRECRAWL_API_KEY from your shell environment.")
                        .font(.caption)
                        .foregroundStyle(.blue)
                } else {
                    SecureField("fc-...", text: $draft.key)
                        .textFieldStyle(.roundedBorder)
                }
            }

            if let errorMessage {
                Text(errorMessage).foregroundStyle(SwissColor.accent)
            }
            HStack {
                if draft.backend == .cloud && hasStoredKey && !FirecrawlKeyStore.isFromEnvironment {
                    Button("Clear key", role: .destructive) {
                        do {
                            try FirecrawlKeyStore.save("")
                            draft.key = ""
                            hasStoredKey = false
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
