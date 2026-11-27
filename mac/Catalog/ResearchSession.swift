import AppKit
import Foundation
import SwiftUI

enum SessionLensFilter: String, CaseIterable, Identifiable {
    case all = "All lenses"
    case anonymous = "Anonymous"
    case authenticated = "Logged in"

    var id: String { rawValue }
    var modeKey: String? {
        switch self {
        case .all: nil
        case .anonymous: "anonymous"
        case .authenticated: "authenticated"
        }
    }
}

struct ResearchSessionProfile: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var platform: String
    var authFilePath: String
    var notes: String

    var isReadable: Bool {
        !authFilePath.isEmpty && FileManager.default.isReadableFile(atPath: authFilePath)
    }

    func loadHeaderValue() -> String? {
        guard isReadable,
              let raw = try? String(contentsOfFile: authFilePath, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum ResearchSessionStore {
    private static let profilesKey = "SMAnalysis.researchSessionProfiles"
    private static let activePrefix = "SMAnalysis.activeResearchSession."

    static func loadProfiles() -> [ResearchSessionProfile] {
        guard let data = UserDefaults.standard.data(forKey: profilesKey),
              let decoded = try? JSONDecoder().decode([ResearchSessionProfile].self, from: data) else {
            return []
        }
        return decoded
    }

    static func saveProfiles(_ profiles: [ResearchSessionProfile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: profilesKey)
        }
    }

    /// Returns the active profile ID for a platform, or nil when Anonymous (logged-out) is active.
    static func activeProfileID(for platform: String) -> String? {
        let saved = UserDefaults.standard.string(forKey: activePrefix + platform)
        return (saved?.isEmpty == false) ? saved : nil
    }

    static func setActiveProfileID(_ id: String?, for platform: String) {
        if let id, !id.isEmpty {
            UserDefaults.standard.set(id, forKey: activePrefix + platform)
        } else {
            UserDefaults.standard.removeObject(forKey: activePrefix + platform)
        }
    }
}

struct ResearchSessionMenu: View {
    let platform: NichePlatformFilter
    let profiles: [ResearchSessionProfile]
    @Binding var activeProfileID: String?
    let onManage: () -> Void

    private var platformProfiles: [ResearchSessionProfile] {
        profiles.filter { $0.platform == platform.platformKey }
    }

    private var activeProfile: ResearchSessionProfile? {
        guard let id = activeProfileID else { return nil }
        return platformProfiles.first { $0.id == id }
    }

    var body: some View {
        let isAnon = activeProfile == nil
        Menu {
            Button {
                activeProfileID = nil
                ResearchSessionStore.setActiveProfileID(nil, for: platform.platformKey)
            } label: {
                if isAnon {
                    Label("Anonymous (logged-out)", systemImage: "checkmark")
                } else {
                    Text("Anonymous (logged-out)")
                }
            }
            if !platformProfiles.isEmpty {
                Divider()
                ForEach(platformProfiles) { profile in
                    Button {
                        activeProfileID = profile.id
                        ResearchSessionStore.setActiveProfileID(profile.id, for: platform.platformKey)
                    } label: {
                        if activeProfileID == profile.id {
                            Label("Logged in: \(profile.name)", systemImage: "checkmark")
                        } else {
                            Text("Logged in: \(profile.name)")
                        }
                    }
                }
            }
            Divider()
            Button("Manage \(platform.rawValue) sessions…", action: onManage)
        } label: {
            HStack(spacing: 5) {
                Rectangle()
                    .fill(isAnon ? SwissColor.inkTertiary : SwissColor.accent)
                    .frame(width: 5, height: 5)
                Text(activeProfile.map { "Session: \($0.name)" } ?? "Anonymous")
                    .font(SwissFont.microStrong)
                    .foregroundStyle(isAnon ? SwissColor.inkSecondary : SwissColor.ink)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .overlay {
                Rectangle().strokeBorder(isAnon ? SwissColor.hairline : SwissColor.accent.opacity(0.5), lineWidth: 1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

struct ResearchSessionManagerSheet: View {
    let platform: NichePlatformFilter
    @Binding var profiles: [ResearchSessionProfile]
    @Binding var activeProfileID: String?
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var authFilePath = ""
    @State private var notes = ""

    private var platformProfiles: [ResearchSessionProfile] {
        profiles.filter { $0.platform == platform.platformKey }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(platform.rawValue) Research Sessions").font(.title2.bold())
            Text("Keep an Anonymous (logged-out) baseline for unbiased discovery, or add named account profiles pointing to local session files to study personalized feeds and ads.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if !platformProfiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Saved \(platform.rawValue) profiles").font(.headline)
                    ForEach(platformProfiles) { profile in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(profile.name).font(.callout.weight(.semibold))
                                    if !profile.isReadable {
                                        Text("File missing")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.orange.opacity(0.18), in: Capsule())
                                            .foregroundStyle(.orange)
                                    }
                                }
                                Text(URL(fileURLWithPath: profile.authFilePath).lastPathComponent)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if !profile.notes.isEmpty {
                                    Text(profile.notes).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if activeProfileID == profile.id {
                                Text("Active")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.18), in: Capsule())
                                    .foregroundStyle(.green)
                            } else {
                                Button("Use") {
                                    activeProfileID = profile.id
                                    ResearchSessionStore.setActiveProfileID(profile.id, for: platform.platformKey)
                                }
                                .controlSize(.small)
                            }
                            Button(role: .destructive) {
                                profiles.removeAll { $0.id == profile.id }
                                ResearchSessionStore.saveProfiles(profiles)
                                if activeProfileID == profile.id {
                                    activeProfileID = nil
                                    ResearchSessionStore.setActiveProfileID(nil, for: platform.platformKey)
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(8)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            Divider()
            Text("Add \(platform.rawValue) account profile").font(.headline)
            TextField("Profile name (e.g. ASL Persona, App Ads Burner)", text: $name)
                .textFieldStyle(.roundedBorder)
            HStack {
                TextField("Session file path", text: $authFilePath)
                    .textFieldStyle(.roundedBorder)
                Button("Choose file…") { pickFile() }
            }
            TextField("Optional notes (e.g. Warmed on ASL & learning apps)", text: $notes)
                .textFieldStyle(.roundedBorder)

            HStack {
                Button("Switch to Anonymous") {
                    activeProfileID = nil
                    ResearchSessionStore.setActiveProfileID(nil, for: platform.platformKey)
                }
                .disabled(activeProfileID == nil)
                Spacer()
                Button("Done") { dismiss() }
                Button("Add profile") {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedPath = authFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedName.isEmpty, !trimmedPath.isEmpty else { return }
                    let profile = ResearchSessionProfile(
                        id: UUID().uuidString,
                        name: trimmedName,
                        platform: platform.platformKey,
                        authFilePath: trimmedPath,
                        notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    profiles.append(profile)
                    ResearchSessionStore.saveProfiles(profiles)
                    activeProfileID = profile.id
                    ResearchSessionStore.setActiveProfileID(profile.id, for: platform.platformKey)
                    name = ""
                    authFilePath = ""
                    notes = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || authFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.title = "Select \(platform.rawValue) Session File"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            authFilePath = url.path
        }
    }
}
