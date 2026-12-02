import Foundation

enum ResearchProfileError: LocalizedError {
    case emptyName, duplicateName, duplicateID, removed, unavailableSelection, changed, keywordsChanged, noLogin

    var errorDescription: String? {
        switch self {
        case .emptyName: "Enter an account name."
        case .duplicateName: "This platform already has a research account with that name. Choose a distinct name for its observations."
        case .duplicateID: "This account identifier is already in use. Try adding the account again."
        case .removed: "This research account has been removed."
        case .unavailableSelection: "That account is no longer available for this platform."
        case .changed: "This account's sign-in changed. Reopen Sign In to replace its current session."
        case .keywordsChanged: "The keywords changed in another window. Reopen Keywords to edit the current list."
        case .noLogin: "No usable login cookie was found for this platform's search. Finish signing in or choose a current cookie file."
        }
    }
}

struct ResearchProfileDraft {
    var name = ""
    var keywordsCSV = ""
    var authFilePath = ""
    var notes = ""

    @MainActor mutating func add(for platform: Platform, importingFile: Bool, now: Date = Date(),
                                 defaults: UserDefaults = .standard) throws -> ResearchSessionProfile {
        if importingFile && authFilePath.isEmpty { throw ResearchProfileError.noLogin }
        let profile = ResearchSessionProfile(
            id: UUID().uuidString, name: name.trimmingUnicodeWhitespace, platform: platform,
            authFilePath: importingFile ? authFilePath : "", notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            assignedKeywords: ResearchSessionProfile.parseKeywordsCSV(keywordsCSV)
        )
        try ResearchSessionStore.addProfile(profile, now: now, defaults: defaults)
        self = Self()
        return profile
    }
}

@MainActor
final class LoginCookieCapture {
    private enum Phase {
        case ready, reading(UUID, manual: Bool), saved, closed
    }

    private var phase = Phase.ready

    func begin(manual: Bool) -> UUID? {
        switch phase {
        case .ready:
            let id = UUID()
            phase = .reading(id, manual: manual)
            return id
        case .reading(let id, false) where manual:
            phase = .reading(id, manual: true)
            return nil
        default:
            return nil
        }
    }

    func close() { phase = .closed }

    /// Returns true only when this read has committed the account and its cookies.
    func finish(_ id: UUID, save: () throws -> Void, onError: (Error) -> Void) -> Bool {
        guard case let .reading(expected, manual) = phase, expected == id else { return false }
        do {
            try save()
            phase = .saved
            return true
        } catch {
            phase = .ready
            if manual || (error as? ResearchProfileError) != .noLogin { onError(error) }
            return false
        }
    }
}
