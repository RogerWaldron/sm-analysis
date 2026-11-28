import AppKit
import Foundation
import SwiftUI

enum SessionLensFilter: String, CaseIterable, Identifiable {
    case all = "All lenses"
    case anonymous = "Anonymous"
    case authenticated = "Logged in"

    var id: String { rawValue }
    func matches(_ session: SessionContext) -> Bool {
        switch self {
        case .all: true
        case .anonymous: !session.isAuthenticated
        case .authenticated: session.isAuthenticated
        }
    }
}

struct ResearchSessionProfile: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var platform: Platform
    var authFilePath: String
    var notes: String

    func isFileReadable(fileManager: FileManager = .default) -> Bool {
        !authFilePath.isEmpty && fileManager.isReadableFile(atPath: authFilePath)
    }

    func loadHeaderValue(fileManager: FileManager = .default) -> String? {
        guard isFileReadable(fileManager: fileManager),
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

    static func loadProfilesResult(defaults: UserDefaults = .standard) -> Result<[ResearchSessionProfile], Error> {
        guard let data = defaults.data(forKey: profilesKey) else {
            return .success([])
        }
        return Result { try JSONDecoder().decode([ResearchSessionProfile].self, from: data) }
    }

    static func loadProfiles(defaults: UserDefaults = .standard) -> [ResearchSessionProfile] {
        (try? loadProfilesResult(defaults: defaults).get()) ?? []
    }

    @discardableResult
    static func saveProfilesResult(_ profiles: [ResearchSessionProfile], defaults: UserDefaults = .standard) -> Result<Void, Error> {
        Result {
            let data = try JSONEncoder().encode(profiles)
            defaults.set(data, forKey: profilesKey)
        }
    }

    static func saveProfiles(_ profiles: [ResearchSessionProfile], defaults: UserDefaults = .standard) {
        _ = saveProfilesResult(profiles, defaults: defaults)
    }

    /// Returns the active profile ID for a platform, or nil when Anonymous (logged-out) is active.
    static func activeProfileID(for platform: Platform, defaults: UserDefaults = .standard) -> String? {
        let saved = defaults.string(forKey: activePrefix + platform.rawValue)
        return (saved?.isEmpty == false) ? saved : nil
    }

    static func setActiveProfileID(_ id: String?, for platform: Platform, defaults: UserDefaults = .standard) {
        if let id, !id.isEmpty {
            defaults.set(id, forKey: activePrefix + platform.rawValue)
        } else {
            defaults.removeObject(forKey: activePrefix + platform.rawValue)
        }
    }
}

struct ResearchSessionMenu: View {
    @State private var isHovered = false
    let platform: Platform
    let profiles: [ResearchSessionProfile]
    @Binding var activeProfileID: String?
    let onManage: () -> Void

    private var platformProfiles: [ResearchSessionProfile] {
        profiles.filter { $0.platform == platform }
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
                ResearchSessionStore.setActiveProfileID(nil, for: platform)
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
                        ResearchSessionStore.setActiveProfileID(profile.id, for: platform)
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
            Button("Manage \(platform.displayName) sessions…", action: onManage)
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
            .background(isHovered ? SwissColor.surfaceMuted.opacity(0.65) : Color.clear, in: Rectangle())
            .overlay {
                Rectangle().strokeBorder(
                    isAnon
                        ? (isHovered ? SwissColor.ink.opacity(0.45) : SwissColor.hairline)
                        : SwissColor.accent.opacity(isHovered ? 0.85 : 0.5),
                    lineWidth: 1
                )
            }
            .animation(SwissMotion.hover, value: isHovered)
            .onHover { isHovered = $0 }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

struct ResearchSessionManagerSheet: View {
    let platform: Platform
    @Binding var profiles: [ResearchSessionProfile]
    @Binding var activeProfileID: String?
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var authFilePath = ""
    @State private var notes = ""

    private var platformProfiles: [ResearchSessionProfile] {
        profiles.filter { $0.platform == platform }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(platform.displayName) Research Sessions").font(.title2.bold())
            Text("Keep an Anonymous (logged-out) baseline for unbiased discovery, or add named account profiles pointing to local session files to study personalized feeds and ads.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if !platformProfiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Saved \(platform.displayName) profiles").font(.headline)
                    ForEach(platformProfiles) { profile in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(profile.name).font(.callout.weight(.semibold))
                                    if !profile.isFileReadable() {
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
                                    ResearchSessionStore.setActiveProfileID(profile.id, for: platform)
                                }
                                .controlSize(.small)
                            }
                            Button(role: .destructive) {
                                profiles.removeAll { $0.id == profile.id }
                                ResearchSessionStore.saveProfiles(profiles)
                                if activeProfileID == profile.id {
                                    activeProfileID = nil
                                    ResearchSessionStore.setActiveProfileID(nil, for: platform)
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

            SwissHairline()
            SwissKicker("Add \(platform.displayName) Account Profile")
            SwissTextField(placeholder: "Profile name (e.g. ASL Persona, App Ads Burner)", text: $name)
            HStack(spacing: 8) {
                SwissTextField(placeholder: "Session file path", text: $authFilePath)
                Button("Choose file…") { pickFile() }
                    .buttonStyle(SwissOutlineButtonStyle())
            }
            SwissTextField(placeholder: "Optional notes (e.g. Warmed on ASL & learning apps)", text: $notes)

            HStack {
                Button("Switch to Anonymous") {
                    activeProfileID = nil
                    ResearchSessionStore.setActiveProfileID(nil, for: platform)
                }
                .buttonStyle(SwissOutlineButtonStyle())
                .disabled(activeProfileID == nil)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(SwissOutlineButtonStyle())
                Button("Add profile") {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedPath = authFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedName.isEmpty, !trimmedPath.isEmpty else { return }
                    let profile = ResearchSessionProfile(
                        id: UUID().uuidString,
                        name: trimmedName,
                        platform: platform,
                        authFilePath: trimmedPath,
                        notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    profiles.append(profile)
                    ResearchSessionStore.saveProfiles(profiles)
                    activeProfileID = profile.id
                    ResearchSessionStore.setActiveProfileID(profile.id, for: platform)
                    name = ""
                    authFilePath = ""
                    notes = ""
                }
                .buttonStyle(SwissPrimaryButtonStyle())
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || authFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.title = "Select \(platform.displayName) Session File"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            authFilePath = url.path
        }
    }
}
