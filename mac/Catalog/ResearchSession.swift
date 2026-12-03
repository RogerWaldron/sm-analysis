import AppKit
import CryptoKit
import Foundation
import SwiftUI
import WebKit

/// Strict per-source data scope so Anonymous and Account observations never silently mix and pollute metrics.
/// `.allAccounts` combines logged-in accounts for cross-platform / cross-niche views while strictly excluding `.anonymous`.
enum SessionDataScope: Hashable, Sendable {
    case anonymous
    case allAccounts
    case account(String)

    init(session: SessionContext) {
        switch session {
        case .anonymous: self = .anonymous
        case .authenticated(let label): self = .account(label ?? "Logged in")
        }
    }

    static func accountKey(_ label: String) -> String {
        let trimmed = label.trimmingUnicodeWhitespace
        return (trimmed.isEmpty ? "Logged in" : trimmed)
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.anonymous, .anonymous), (.allAccounts, .allAccounts): true
        case let (.account(a), .account(b)): accountKey(a) == accountKey(b)
        default: false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .anonymous: hasher.combine(0)
        case .allAccounts: hasher.combine(1)
        case .account(let name): hasher.combine(2); hasher.combine(Self.accountKey(name))
        }
    }

    func matches(_ session: SessionContext) -> Bool {
        switch self {
        case .anonymous:
            return !session.isAuthenticated
        case .allAccounts:
            return session.isAuthenticated
        case .account(let name):
            guard session.isAuthenticated else { return false }
            return Self.accountKey(session.label ?? "") == Self.accountKey(name)
        }
    }

    var displayName: String {
        switch self {
        case .anonymous: "Anonymous"
        case .allAccounts: "All Accounts"
        case .account(let name): name
        }
    }

    var isAccount: Bool {
        switch self {
        case .anonymous: false
        case .allAccounts, .account: true
        }
    }

    /// Discovers distinct data sources present in a slice of videos (Anonymous + named accounts).
    static func availableScopes(
        in videos: [Video],
        assignedAccountNames: [String] = [],
        metadataSessions: [SessionContext] = [],
        includeAllAccountsOption: Bool = false,
        including requestedScope: SessionDataScope? = nil,
        matching: ((Video, SessionDataScope) -> Bool)? = nil
    ) -> [(scope: SessionDataScope, count: Int)] {
        var anonCount = 0
        var authCount = 0
        var accountCounts: [String: (display: String, count: Int)] = [:]
        for video in videos {
            let sources = video.allObservedSessions.map(SessionDataScope.init(session:)).uniqued()
            func included(in scope: SessionDataScope) -> Bool {
                if matching == nil && sources.count == 1 { return true }
                guard let projected = video.projected(in: scope) else { return false }
                return matching?(projected, scope) ?? true
            }
            if includeAllAccountsOption && sources.contains(where: \.isAccount) && included(in: .allAccounts) {
                authCount += 1
            }
            for source in sources where included(in: source) {
                if case .account(let name) = source {
                    let key = accountKey(name)
                    accountCounts[key, default: (name, 0)].count += 1
                } else {
                    anonCount += 1
                }
            }
        }
        var accountNames = assignedAccountNames
        for session in metadataSessions where session.isAuthenticated {
            accountNames.append(session.label ?? "Logged in")
        }
        if case .account(let name) = requestedScope { accountNames.append(name) }
        for rawName in accountNames {
            let trimmed = rawName.trimmingUnicodeWhitespace
            guard !trimmed.isEmpty else { continue }
            let key = accountKey(trimmed)
            if accountCounts[key] == nil {
                accountCounts[key] = (trimmed, 0)
            }
        }
        var result: [(SessionDataScope, Int)] = []
        let sortedAccounts = accountCounts.values.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.display.localizedCaseInsensitiveCompare(rhs.display) == .orderedAscending
        }
        if includeAllAccountsOption && (sortedAccounts.count >= 2 || requestedScope == .allAccounts) {
            result.append((.allAccounts, authCount))
        }
        for entry in sortedAccounts {
            result.append((.account(entry.display), entry.count))
        }
        if anonCount > 0 || metadataSessions.contains(.anonymous) || result.isEmpty || requestedScope == .anonymous {
            result.append((.anonymous, anonCount))
        }
        return result
    }

    /// Pure functional core picking the cleanest isolated default scope (never mixing Anonymous with Accounts).
    static func preferredScope(
        assignedAccountNames: [String],
        videos: [Video],
        metadataSessions: [SessionContext] = [],
        allowAllAccounts: Bool = false,
        matching: ((Video, SessionDataScope) -> Bool)? = nil
    ) -> SessionDataScope {
        let cleanAssigned = assignedAccountNames
            .map(\.trimmingUnicodeWhitespace)
            .filter { !$0.isEmpty }
            .uniqued { accountKey($0) }
        if allowAllAccounts && cleanAssigned.count >= 2 {
            return .allAccounts
        }
        if let firstAssigned = cleanAssigned.first {
            return .account(firstAssigned)
        }
        let available = availableScopes(in: videos, metadataSessions: metadataSessions, includeAllAccountsOption: allowAllAccounts, matching: matching)
        return preferredAvailableScope(available.map(\.scope))
    }

    static func preferredAvailableScope(_ choices: [SessionDataScope], retaining selection: Self? = nil) -> Self {
        if let selection, choices.contains(selection) { return selection }
        if choices.contains(.allAccounts) { return .allAccounts }
        if choices.contains(.anonymous) { return .anonymous }
        return choices.first ?? .anonymous
    }

    /// Shell convenience resolving assigned account names without reading cookie files off disk.
    static func preferredScope(
        forPlatform platform: Platform? = nil,
        term: String? = nil,
        videos: [Video] = [],
        metadataSessions: [SessionContext] = [],
        allowAllAccounts: Bool = false,
        matching: ((Video, SessionDataScope) -> Bool)? = nil,
        defaults: UserDefaults = .standard
    ) -> SessionDataScope {
        let platforms: [Platform] = platform.map { [$0] } ?? (allowAllAccounts ? Platform.allCases : [])
        let assignedNames: [String] = platforms.compactMap { p in
            let match = ResearchSessionStore.resolveProfile(
                forPlatform: p,
                term: term,
                fallbackToActive: true,
                defaults: defaults
            )
            return match.profile?.name
        }
        let candidates = platform.map { p in videos.filter { $0.platform == p } } ?? videos
        return preferredScope(assignedAccountNames: assignedNames, videos: candidates, metadataSessions: metadataSessions, allowAllAccounts: allowAllAccounts, matching: matching)
    }
}

/// Top-of-screen banner clearly showing which isolated data source (Anonymous vs Account) is being viewed.
struct DataSourceBanner: View {
    @Binding var scope: SessionDataScope
    let videos: [Video]
    var assignedAccountNames: [String] = []
    var metadataSessions: [SessionContext] = []
    var includeAllAccountsOption: Bool = false
    var requestedScope: SessionDataScope? = nil

    var matching: ((Video, SessionDataScope) -> Bool)? = nil

    private var options: [(scope: SessionDataScope, count: Int)] {
        SessionDataScope.availableScopes(
            in: videos,
            assignedAccountNames: assignedAccountNames, metadataSessions: metadataSessions,
            includeAllAccountsOption: includeAllAccountsOption, including: requestedScope, matching: matching
        )
    }

    private var sourceDescription: String {
        switch scope {
        case .anonymous: "Anonymous (Logged-Out)"
        case .allAccounts: "All Logged-In Accounts (Excludes Anonymous)"
        case .account(let name): "\(name) (Account)"
        }
    }

    var body: some View {
        let options = self.options
        let choices = options.map(\.scope)
        let activeCount = options.first { $0.scope == scope }?.count ?? 0
        let selection = SessionDataScope.preferredAvailableScope(choices, retaining: scope)
        let isAccount = scope.isAccount
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Rectangle()
                    .fill(isAccount ? SwissColor.positive : SwissColor.inkTertiary)
                    .frame(width: 7, height: 7)
                Text("DATA SOURCE:")
                    .font(SwissFont.kicker)
                    .foregroundStyle(SwissColor.inkTertiary)
                Text(sourceDescription)
                    .font(SwissFont.microStrong)
                    .foregroundStyle(isAccount ? SwissColor.positive : SwissColor.ink)
                Text("· \(activeCount) video\(activeCount == 1 ? "" : "s")")
                    .font(SwissFont.microTabular)
                    .foregroundStyle(SwissColor.inkSecondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                ForEach(options, id: \.scope) { item in
                    Button("\(item.scope.displayName) (\(item.count))") {
                        scope = item.scope
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: scope == item.scope, compact: true))
                }
            }
        }
        .onChange(of: scope != selection, initial: true) { _, needsSelection in
            if needsSelection && !choices.contains(scope) { scope = selection }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 8)
        .background(isAccount ? SwissColor.positive.opacity(0.06) : SwissColor.surfaceMuted.opacity(0.45))
    }
}

struct ResearchSessionProfile: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var platform: Platform
    var authFilePath: String
    var notes: String
    var assignedKeywords: [String]
    var signInRevision: UUID?
    var lastSignedInAt: Double?
    var sessionExpired: Bool
    private(set) var expiredFileDigest: Data?

    init(
        id: String,
        name: String,
        platform: Platform,
        authFilePath: String,
        notes: String = "",
        assignedKeywords: [String] = [],
        lastSignedInAt: Double? = nil,
        sessionExpired: Bool = false
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.authFilePath = authFilePath
        self.notes = notes
        self.assignedKeywords = Self.cleanKeywords(assignedKeywords)
        self.lastSignedInAt = lastSignedInAt
        self.sessionExpired = sessionExpired
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, platform, authFilePath, notes
        case assignedKeywords, signInRevision, lastSignedInAt, sessionExpired, expiredFileDigest
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        platform = try c.decode(Platform.self, forKey: .platform)
        authFilePath = try c.decodeIfPresent(String.self, forKey: .authFilePath) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        assignedKeywords = Self.cleanKeywords(try c.decodeIfPresent([String].self, forKey: .assignedKeywords) ?? [])
        signInRevision = try c.decodeIfPresent(UUID.self, forKey: .signInRevision)
        lastSignedInAt = try c.decodeIfPresent(Double.self, forKey: .lastSignedInAt)
        sessionExpired = try c.decodeIfPresent(Bool.self, forKey: .sessionExpired) ?? false
        expiredFileDigest = try c.decodeIfPresent(Data.self, forKey: .expiredFileDigest)
    }

    static func cleanKeywords(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in raw {
            let clean = item
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            out.append(clean)
        }
        return out
    }

    static func parseKeywordsCSV(_ csv: String) -> [String] {
        cleanKeywords(csv.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" }).map(String.init))
    }

    func credentialsForRequest(read: (Self) -> String? = { $0.loadHeaderValue() }) -> String? {
        guard !sessionExpired || expiredFileDigest != nil else { return nil }
        return read(self)
    }

    func hasUsableCredentials(at now: Date) -> Bool {
        guard let credentials = credentialsForRequest() else { return false }
        return accepts(credentials, at: now)
    }

    fileprivate func accepts(_ credentials: String, at now: Date) -> Bool {
        !rejectsCredential(credentials) && ResearchCookies.usableForResearch(credentials, platform: platform, at: now)
    }

    fileprivate func rejectsCredential(_ credentials: String) -> Bool {
        guard sessionExpired else { return false }
        guard let expiredFileDigest else { return true }
        return expiredFileDigest == Data(SHA256.hash(data: Data(credentials.utf8)))
    }

    var assignmentLabel: String {
        guard sessionExpired else { return name }
        return expiredFileDigest == nil ? "\(name) (Expired)" : "\(name) (Previous login expired)"
    }

    func matchesSignIn(_ other: Self) -> Bool {
        platform == other.platform && id == other.id && signInRevision == other.signInRevision &&
            lastSignedInAt == other.lastSignedInAt && authFilePath.utf8.elementsEqual(other.authFilePath.utf8)
    }

    func withSignedIn(cookieFilePath: String, at date: Date, revision: UUID) -> Self {
        var next = self
        next.signInRevision = revision
        next.authFilePath = cookieFilePath
        next.lastSignedInAt = date.timeIntervalSince1970
        next.sessionExpired = false
        next.expiredFileDigest = nil
        return next
    }

    func withExpired(_ expired: Bool, credential: String? = nil) -> Self {
        var next = self
        next.sessionExpired = !authFilePath.isEmpty && expired
        next.expiredFileDigest = nil
        if next.sessionExpired, signInRevision == nil, let credential {
            next.expiredFileDigest = Data(SHA256.hash(data: Data(credential.utf8)))
        }
        return next
    }

    func loadHeaderValue(fileManager: FileManager = .default) -> String? {
        guard !authFilePath.isEmpty, !authFilePath.utf8.contains(0) else { return nil }
        let url = URL(fileURLWithPath: authFilePath)
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // Older built-in captures discarded domain and path information. Recapture them at sign-in.
        let managedDirectory = ResearchSessionStore.sessionsDirectoryURL(fileManager: fileManager)
        if url.deletingLastPathComponent().standardizedFileURL.path == managedDirectory.standardizedFileURL.path,
           !raw.hasPrefix("# Netscape HTTP Cookie File") { return nil }
        return ResearchCookies.credentials(from: raw, platform: platform)
    }
}

/// Explains why a session resolution selected a given account.
enum SessionResolutionSource: Equatable, Sendable {
    case anonymous
    case assignedChannel
    case assignedTopic(String)
    case matchedKeyword(String)
    case defaultSession
    case manualOverride(String)

    var isAssignedMatch: Bool {
        switch self {
        case .assignedChannel, .assignedTopic, .matchedKeyword: true
        case .anonymous, .defaultSession, .manualOverride: false
        }
    }

    var displayReason: String {
        switch self {
        case .anonymous: "Anonymous"
        case .assignedChannel: "Assigned to channel"
        case .assignedTopic(let term): "Assigned to \"\(term)\""
        case .matchedKeyword(let kw): "Matched keyword \"\(kw)\""
        case .defaultSession: "Default session"
        case .manualOverride(let name): "Manual override: \(name)"
        }
    }
}

/// Explicit sum type replacing loose `(profile?, context, authHeader?, isAssignedMatch)` products.
/// Prevents silently losing track of an assigned account that still needs sign-in or re-auth.
enum ResolvedResearchSession: Equatable, Sendable {
    case anonymous
    case authenticated(profile: ResearchSessionProfile, cookieHeader: String, source: SessionResolutionSource)
    case needsSignIn(profile: ResearchSessionProfile, source: SessionResolutionSource)

    static func resolve(_ profile: ResearchSessionProfile, credentials: String?, source: SessionResolutionSource,
                        now: Date) -> Self {
        guard let credentials, profile.accepts(credentials, at: now) else {
            return .needsSignIn(profile: profile, source: source)
        }
        return .authenticated(profile: profile, cookieHeader: credentials, source: source)
    }

    var profile: ResearchSessionProfile? {
        switch self {
        case .anonymous: nil
        case .authenticated(let p, _, _), .needsSignIn(let p, _): p
        }
    }

    var authHeader: String? {
        switch self {
        case .authenticated(_, let header, _): header
        case .anonymous, .needsSignIn: nil
        }
    }

    var context: SessionContext {
        switch self {
        case .authenticated(let p, _, _): .authenticated(label: p.name)
        case .anonymous, .needsSignIn: .anonymous
        }
    }

    var source: SessionResolutionSource {
        switch self {
        case .anonymous: .anonymous
        case .authenticated(_, _, let src), .needsSignIn(_, let src): src
        }
    }

    var matchedReason: String { source.displayReason }
    var isAssignedMatch: Bool { source.isAssignedMatch }

    var needsSignIn: Bool {
        if case .needsSignIn = self { true } else { false }
    }

    var readableCookieFilePath: String? {
        switch self {
        case .authenticated(let p, _, _):
            return p.authFilePath.isEmpty ? nil : p.authFilePath
        case .anonymous, .needsSignIn:
            return nil
        }
    }
}

enum ResearchSessionStore {
    static let didChangeNotification = Notification.Name("SMAnalysis.researchSessionsDidChange")

    private static let profilesKey = "SMAnalysis.researchSessionProfiles"
    private static let activePrefix = "SMAnalysis.activeResearchSession."
    private static let topicAssignmentsKey = "SMAnalysis.topicSessionAssignments"
    private static let creatorAssignmentsKey = "SMAnalysis.creatorSessionAssignments"

    private static func notifyChangedIfStandard(_ defaults: UserDefaults) {
        if defaults === UserDefaults.standard {
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    // MARK: - Secure Cookie Storage

    static func sessionsDirectoryURL(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return base.appending(path: "SMAnalysis/sessions", directoryHint: .isDirectory)
    }

    static func sessionFileURL(forProfileID profileID: String, directory: URL? = nil, fileManager: FileManager = .default) -> URL {
        let fileName: String
        if UUID(uuidString: profileID)?.uuidString == profileID {
            fileName = profileID + ".cookie"
        } else {
            let digest = SHA256.hash(data: Data(profileID.utf8)).map { String(format: "%02x", $0) }.joined()
            fileName = "profile-" + digest + ".cookie"
        }
        let dir = directory ?? sessionsDirectoryURL(fileManager: fileManager)
        return dir.appending(path: fileName)
    }

    @discardableResult
    static func saveCookieHeader(
        _ cookieHeader: String,
        forProfileID profileID: String,
        directory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> String {
        let trimmed = cookieHeader.hasPrefix("#") ? cookieHeader : cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileURL = sessionFileURL(forProfileID: profileID, directory: directory, fileManager: fileManager)
        try PrivateFile.write(Data(trimmed.utf8), to: fileURL, fileManager: fileManager)
        return fileURL.path
    }

    // MARK: - Profiles

    static func loadProfilesResult(defaults: UserDefaults = .standard) -> Result<[ResearchSessionProfile], Error> {
        guard let stored = defaults.object(forKey: profilesKey) else { return .success([]) }
        guard let data = stored as? Data else { return .failure(CocoaError(.coderReadCorrupt)) }
        return Result { try JSONDecoder().decode([ResearchSessionProfile].self, from: data) }
    }

    static func loadProfiles(defaults: UserDefaults = .standard) -> [ResearchSessionProfile] {
        (try? loadProfilesResult(defaults: defaults).get()) ?? []
    }

    @discardableResult
    static func saveProfilesResult(_ profiles: [ResearchSessionProfile], defaults: UserDefaults = .standard) -> Result<Void, Error> {
        let result = Result {
            let data = try JSONEncoder().encode(profiles)
            defaults.set(data, forKey: profilesKey)
        }
        if case .success = result { notifyChangedIfStandard(defaults) }
        return result
    }

    static func saveProfiles(_ profiles: [ResearchSessionProfile], defaults: UserDefaults = .standard) {
        _ = saveProfilesResult(profiles, defaults: defaults)
    }

    @MainActor static func expireSession(_ original: ResearchSessionProfile, using credentials: String, defaults: UserDefaults) {
        guard var profiles = try? editableProfiles(defaults),
              let index = profiles.firstIndex(where: { $0.id == original.id }) else { return }
        let current = profiles[index]
        guard current.matchesSignIn(original), !current.rejectsCredential(credentials),
              current.loadHeaderValue()?.utf8.elementsEqual(credentials.utf8) == true else { return }
        profiles[index] = current.withExpired(true, credential: credentials)
        saveProfiles(profiles, defaults: defaults)
    }

    /// Returns the active default profile ID for a platform, or nil when Anonymous (logged-out) is active.
    static func activeProfileID(for platform: Platform, defaults: UserDefaults = .standard) -> String? {
        let saved = defaults.string(forKey: activePrefix + platform.rawValue)
        return (saved?.isEmpty == false) ? saved : nil
    }

    static func activeProfileIDs(defaults: UserDefaults = .standard) -> [Platform: String] {
        Platform.allCases.reduce(into: [:]) { selections, platform in
            selections[platform] = activeProfileID(for: platform, defaults: defaults)
        }
    }

    @MainActor private static func validateSelection(_ id: String, for platform: Platform, defaults: UserDefaults) throws {
        guard try editableProfiles(defaults).contains(where: { $0.id == id && $0.platform == platform }) else {
            throw ResearchProfileError.unavailableSelection
        }
    }

    @MainActor static func setActiveProfileID(_ id: String?, for platform: Platform, defaults: UserDefaults = .standard) throws {
        if let id, !id.isEmpty {
            try validateSelection(id, for: platform, defaults: defaults)
            defaults.set(id, forKey: activePrefix + platform.rawValue)
        } else {
            defaults.removeObject(forKey: activePrefix + platform.rawValue)
        }
        notifyChangedIfStandard(defaults)
    }

    // MARK: - Per-Topic & Per-Creator Account Assignments

    private static func assignmentKey(platform: Platform, rawKey: String) -> String {
        return "\(platform.rawValue):\(rawKey)"
    }

    private static func readMap(forKey key: String, defaults: UserDefaults) throws -> [String: String] {
        guard let stored = defaults.object(forKey: key) else { return [:] }
        guard let data = stored as? Data else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    private static func loadMap(forKey key: String, defaults: UserDefaults) -> [String: String] {
        (try? readMap(forKey: key, defaults: defaults)) ?? [:]
    }

    private static func saveMap(_ map: [String: String], forKey key: String, defaults: UserDefaults) throws {
        let data = try JSONEncoder().encode(map)
        defaults.set(data, forKey: key)
        notifyChangedIfStandard(defaults)
    }

    @MainActor private static func setAssignment(_ profileID: String?, platform: Platform, key: String, in mapName: String, defaults: UserDefaults) throws {
        var map = try readMap(forKey: mapName, defaults: defaults)
        if let profileID, !profileID.isEmpty { try validateSelection(profileID, for: platform, defaults: defaults) }
        map[key] = profileID.flatMap { $0.isEmpty ? nil : $0 }
        try saveMap(map, forKey: mapName, defaults: defaults)
    }

    private static func assignments(in mapName: String, for platform: Platform, defaults: UserDefaults) -> [String: String] {
        let prefix = "\(platform.rawValue):".utf8
        var matches: [String: String] = [:]
        for (key, id) in loadMap(forKey: mapName, defaults: defaults) where key.utf8.starts(with: prefix) {
            let suffix = String(decoding: key.utf8.dropFirst(prefix.count), as: UTF8.self)
            matches[suffix] = id
        }
        return matches
    }

    static func assignedProfileID(forTopic term: String, platform: Platform, defaults: UserDefaults = .standard) -> String? {
        let normalized = AnalyticsCore.normalizedTerm(term)
        guard !normalized.isEmpty else { return nil }
        let map = loadMap(forKey: topicAssignmentsKey, defaults: defaults)
        return map[assignmentKey(platform: platform, rawKey: normalized)]
    }

    @MainActor static func setAssignedProfileID(_ profileID: String?, forTopic term: String, platform: Platform, defaults: UserDefaults = .standard) throws {
        let normalized = AnalyticsCore.normalizedTerm(term)
        guard !normalized.isEmpty else { return }
        try setAssignment(profileID, platform: platform, key: assignmentKey(platform: platform, rawKey: normalized), in: topicAssignmentsKey, defaults: defaults)
    }

    static func allTopicAssignments(for platform: Platform, defaults: UserDefaults = .standard) -> [String: String] {
        assignments(in: topicAssignmentsKey, for: platform, defaults: defaults)
    }

    static func assignedProfileID(forCreatorID creatorID: String, platform: Platform, defaults: UserDefaults = .standard) -> String? {
        let clean = creatorID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return nil }
        let map = loadMap(forKey: creatorAssignmentsKey, defaults: defaults)
        return map[assignmentKey(platform: platform, rawKey: clean)]
    }

    @MainActor static func setAssignedProfileID(_ profileID: String?, forCreatorID creatorID: String, platform: Platform, defaults: UserDefaults = .standard) throws {
        let clean = creatorID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return }
        try setAssignment(profileID, platform: platform, key: assignmentKey(platform: platform, rawKey: clean), in: creatorAssignmentsKey, defaults: defaults)
    }

    // Each manager action reads its target at submission. Main-actor writers run through
    // publication without suspending, including health updates from completed scrapes.
    @MainActor private static func editableProfiles(_ defaults: UserDefaults) throws -> [ResearchSessionProfile] {
        let profiles = try loadProfilesResult(defaults: defaults).get()
        guard Set(profiles.map(\.id)).count == profiles.count, !profiles.contains(where: { $0.id.isEmpty }) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return profiles
    }

    @MainActor static func addProfile(_ profile: ResearchSessionProfile, now: Date = Date(),
                                      defaults: UserDefaults = .standard) throws {
        var profiles = try editableProfiles(defaults)
        guard !profile.name.trimmingUnicodeWhitespace.isEmpty else { throw ResearchProfileError.emptyName }
        guard !profile.id.isEmpty, !profiles.contains(where: { $0.id == profile.id }) else { throw ResearchProfileError.duplicateID }
        guard !profiles.contains(where: { $0.platform == profile.platform &&
            SessionDataScope.accountKey($0.name) == SessionDataScope.accountKey(profile.name)
        }) else { throw ResearchProfileError.duplicateName }
        if !profile.authFilePath.isEmpty && !profile.hasUsableCredentials(at: now) { throw ResearchProfileError.noLogin }
        profiles.append(profile)
        try saveProfilesResult(profiles, defaults: defaults).get()
    }

    @MainActor static func changeKeywords(_ csv: String, for id: String, originally: [String], defaults: UserDefaults = .standard) throws {
        var profiles = try editableProfiles(defaults)
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { throw ResearchProfileError.removed }
        let keywords = ResearchSessionProfile.parseKeywordsCSV(csv)
        guard keywords != originally, keywords != profiles[index].assignedKeywords else { return }
        guard profiles[index].assignedKeywords == originally else { throw ResearchProfileError.keywordsChanged }
        profiles[index].assignedKeywords = keywords
        try saveProfilesResult(profiles, defaults: defaults).get()
    }

    @MainActor static func completeSignIn(_ jar: String, for original: ResearchSessionProfile, at now: Date,
                                          defaults: UserDefaults = .standard, directory: URL? = nil) throws {
        var profiles = try editableProfiles(defaults)
        guard let index = profiles.firstIndex(where: { $0.id == original.id }) else { throw ResearchProfileError.removed }
        let current = profiles[index]
        guard current.matchesSignIn(original) else { throw ResearchProfileError.changed }
        guard jar.hasPrefix("# Netscape HTTP Cookie File\n"),
              ResearchCookies.usableForResearch(jar, platform: current.platform, at: now) else { throw ResearchProfileError.noLogin }
        let file = sessionFileURL(forProfileID: current.id, directory: directory)
        profiles[index] = current.withSignedIn(cookieFilePath: file.path, at: now, revision: UUID())
        let data = try JSONEncoder().encode(profiles)
        try saveCookieHeader(jar, forProfileID: current.id, directory: directory)
        defaults.set(data, forKey: profilesKey)
        notifyChangedIfStandard(defaults)
    }

    @MainActor static func deleteProfile(_ id: String, defaults: UserDefaults = .standard) throws {
        var profiles = try editableProfiles(defaults)
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { throw ResearchProfileError.removed }
        let profile = profiles.remove(at: index)
        let data = try JSONEncoder().encode(profiles)
        var maps: [String: Data] = [:]
        for key in [topicAssignmentsKey, creatorAssignmentsKey] {
            let current = try readMap(forKey: key, defaults: defaults)
            let kept = current.filter { $0.value != id }
            if kept.count != current.count { maps[key] = try JSONEncoder().encode(kept) }
        }
        for (key, value) in maps { defaults.set(value, forKey: key) }
        if activeProfileID(for: profile.platform, defaults: defaults) == id {
            defaults.removeObject(forKey: activePrefix + profile.platform.rawValue)
        }
        defaults.set(data, forKey: profilesKey)
        notifyChangedIfStandard(defaults)
    }

    // MARK: - Whole-Word Keyword & Context Session Routing

    private static func wordTokens(of text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Returns true when every word in `keyword` appears as a whole word in `query`
    /// (e.g. "asl" matches "learn asl basics", never "asleep" or "aslan").
    static func query(_ query: String, matchesKeyword keyword: String) -> Bool {
        let kwTokens = wordTokens(of: keyword)
        guard !kwTokens.isEmpty else { return false }
        let querySet = Set(wordTokens(of: query))
        return kwTokens.allSatisfy { querySet.contains($0) }
    }

    static func resolveSession(
        forPlatform platform: Platform,
        term: String? = nil,
        creatorID: String? = nil,
        creatorTopics: [String] = [],
        profiles allProfiles: [ResearchSessionProfile],
        topicAssignments: [String: String],
        creatorAssignments: [String: String],
        defaultProfileID: String? = nil,
        fallbackToActive: Bool = true,
        now: Date = Date(),
        loadCookie: (ResearchSessionProfile) -> String?
    ) -> ResolvedResearchSession {
        guard let (profile, source) = selectProfile(
            forPlatform: platform, term: term, creatorID: creatorID, creatorTopics: creatorTopics,
            profiles: allProfiles, topicAssignments: topicAssignments, creatorAssignments: creatorAssignments,
            defaultProfileID: defaultProfileID, fallbackToActive: fallbackToActive
        ) else { return .anonymous }
        return .resolve(profile, credentials: profile.credentialsForRequest(read: loadCookie), source: source, now: now)
    }

    private static func selectProfile(
        forPlatform platform: Platform,
        term: String? = nil,
        creatorID: String? = nil,
        creatorTopics: [String] = [],
        profiles allProfiles: [ResearchSessionProfile],
        topicAssignments: [String: String],
        creatorAssignments: [String: String],
        defaultProfileID: String? = nil,
        fallbackToActive: Bool = true
    ) -> (ResearchSessionProfile, SessionResolutionSource)? {
        let profiles = allProfiles.filter { $0.platform == platform }
        let byID = Dictionary(profiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // 1. Direct creator assignment
        if let creatorID {
            let cleanCreator = creatorID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let assignedID = creatorAssignments[cleanCreator], let profile = byID[assignedID] {
                return (profile, .assignedChannel)
            }
        }

        func matchTerm(_ rawTerm: String) -> (ResearchSessionProfile, SessionResolutionSource)? {
            let normalized = AnalyticsCore.normalizedTerm(rawTerm)
            guard !normalized.isEmpty else { return nil }

            // 2. Exact per-dashboard topic assignment
            if let exactID = topicAssignments[normalized], let profile = byID[exactID] {
                return (profile, .assignedTopic(normalized))
            }

            // 3. Longest-first whole-word match across topic overrides and profile main keywords
            var keywordCandidates: [(keyword: String, profile: ResearchSessionProfile, source: SessionResolutionSource)] = []
            for (assignedTopic, pid) in topicAssignments {
                if let profile = byID[pid] {
                    keywordCandidates.append((assignedTopic, profile, .assignedTopic(assignedTopic)))
                }
            }
            for profile in profiles {
                for kw in profile.assignedKeywords {
                    keywordCandidates.append((kw, profile, .matchedKeyword(kw)))
                }
            }
            keywordCandidates.sort { lhs, rhs in
                let lTokens = wordTokens(of: lhs.keyword).count
                let rTokens = wordTokens(of: rhs.keyword).count
                if lTokens != rTokens { return lTokens > rTokens }
                if lhs.keyword.count != rhs.keyword.count { return lhs.keyword.count > rhs.keyword.count }
                return lhs.keyword < rhs.keyword
            }
            for candidate in keywordCandidates {
                if query(normalized, matchesKeyword: candidate.keyword) {
                    return (candidate.profile, candidate.source)
                }
            }
            return nil
        }

        if let term, let matched = matchTerm(term) {
            return matched
        }

        // 4. For creators without a direct assignment, match any of their known niche/topic keywords
        for topic in creatorTopics {
            if let matched = matchTerm(topic) {
                return matched
            }
        }

        // 5. Fallback to platform's active default session (if requested)
        if fallbackToActive,
           let defaultProfileID,
           let profile = byID[defaultProfileID] {
            return (profile, .defaultSession)
        }

        return nil
    }

    static func allCreatorAssignments(for platform: Platform, defaults: UserDefaults = .standard) -> [String: String] {
        assignments(in: creatorAssignmentsKey, for: platform, defaults: defaults)
    }

    /// Lightweight metadata-only resolution (never reads `.cookie` files off disk) — safe to call from SwiftUI `body`.
    static func resolveProfile(
        forPlatform platform: Platform,
        term: String? = nil,
        creatorID: String? = nil,
        creatorTopics: [String] = [],
        fallbackToActive: Bool = true,
        defaults: UserDefaults = .standard
    ) -> (profile: ResearchSessionProfile?, source: SessionResolutionSource) {
        let match = selectProfile(
            forPlatform: platform,
            term: term,
            creatorID: creatorID,
            creatorTopics: creatorTopics,
            profiles: loadProfiles(defaults: defaults),
            topicAssignments: allTopicAssignments(for: platform, defaults: defaults),
            creatorAssignments: allCreatorAssignments(for: platform, defaults: defaults),
            defaultProfileID: activeProfileID(for: platform, defaults: defaults),
            fallbackToActive: fallbackToActive
        )
        return (match?.0, match?.1 ?? .anonymous)
    }

    /// Imperative shell wrapper reading persisted profiles/assignments and loading cookie files.
    static func resolveSession(
        forPlatform platform: Platform,
        term: String? = nil,
        creatorID: String? = nil,
        creatorTopics: [String] = [],
        fallbackToActive: Bool = true,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) -> ResolvedResearchSession {
        resolveSession(
            forPlatform: platform,
            term: term,
            creatorID: creatorID,
            creatorTopics: creatorTopics,
            profiles: loadProfiles(defaults: defaults),
            topicAssignments: allTopicAssignments(for: platform, defaults: defaults),
            creatorAssignments: allCreatorAssignments(for: platform, defaults: defaults),
            defaultProfileID: activeProfileID(for: platform, defaults: defaults),
            fallbackToActive: fallbackToActive,
            now: now,
            loadCookie: { $0.loadHeaderValue(fileManager: fileManager) }
        )
    }
}

// MARK: - In-App WKWebView Sign-In Sheet

struct PlatformLoginWebView: NSViewRepresentable {
    let platform: Platform
    let profileID: String
    let reloadToken: Int
    let capture: LoginCookieCapture
    let onError: @MainActor (Error) -> Void
    let onCookiesCaptured: @MainActor (String) throws -> Void
    let onPageLoaded: @MainActor (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(platform: platform, capture: capture, onError: onError, onCookiesCaptured: onCookiesCaptured, onPageLoaded: onPageLoaded)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        if let uuid = UUID(uuidString: profileID) {
            config.websiteDataStore = WKWebsiteDataStore(forIdentifier: uuid)
        } else {
            config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        }
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        context.coordinator.attach(webView: webView)
        if let url = Self.loginURL(for: platform) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            context.coordinator.inspectCookies(forceCapture: true)
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.capture.close()
        coordinator.stopPolling()
    }

    private static func loginURL(for platform: Platform) -> URL? {
        switch platform {
        case .tiktok:
            URL(string: "https://www.tiktok.com/login")
        case .youtube:
            URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://www.youtube.com/")
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let platform: Platform
        let capture: LoginCookieCapture
        let onError: @MainActor (Error) -> Void
        let onCookiesCaptured: @MainActor (String) throws -> Void
        let onPageLoaded: @MainActor (String) -> Void
        var lastReloadToken = 0
        private weak var webView: WKWebView?
        private var pollTimer: Timer?

        init(
            platform: Platform,
            capture: LoginCookieCapture,
            onError: @escaping @MainActor (Error) -> Void,
            onCookiesCaptured: @escaping @MainActor (String) throws -> Void,
            onPageLoaded: @escaping @MainActor (String) -> Void
        ) {
            self.platform = platform
            self.capture = capture
            self.onError = onError
            self.onCookiesCaptured = onCookiesCaptured
            self.onPageLoaded = onPageLoaded
        }

        func attach(webView: WKWebView) {
            self.webView = webView
            stopPolling()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.inspectCookies(forceCapture: false)
                }
            }
        }

        func stopPolling() {
            pollTimer?.invalidate()
            pollTimer = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let urlStr = webView.url?.absoluteString {
                onPageLoaded(urlStr)
            }
            inspectCookies(forceCapture: false)
        }

        func inspectCookies(forceCapture: Bool) {
            guard let webView, let read = capture.begin(manual: forceCapture) else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                Task { @MainActor in
                    guard let self else { return }
                    let saved = self.capture.finish(read) {
                        guard let jar = ResearchCookies.jar(cookies, platform: self.platform) else { throw ResearchProfileError.noLogin }
                        try self.onCookiesCaptured(jar)
                    } onError: { self.onError($0) }
                    if saved { self.stopPolling() }
                }
            }
        }

    }
}

struct InAppPlatformLoginSheet: View {
    let profile: ResearchSessionProfile
    let save: (String, Date) throws -> Void
    @State private var capture = LoginCookieCapture()

    @Environment(\.dismiss) private var dismiss
    @State private var currentURL = ""
    @State private var statusMessage = "Sign in below. Session cookies will be captured automatically once login finishes."
    @State private var captured = false
    @State private var errorMessage: String?
    @State private var captureTrigger = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    SwissKicker("IN-APP \(profile.platform.displayName.uppercased()) SIGN-IN")
                    Text(profile.name)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                    Text(statusMessage)
                        .font(SwissFont.micro)
                        .foregroundStyle(captured ? SwissColor.positive : SwissColor.inkSecondary)
                        .lineLimit(2)
                }
                Spacer()
                Button("Capture Session Now") {
                    captureTrigger += 1
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                .disabled(captured)
                .help("Manually read cookies from this browser session now")
                if captured {
                    Button("Done") { capture.close(); dismiss() }
                        .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                } else {
                    Button("Cancel") { capture.close(); dismiss() }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(SwissColor.surface)

            if let errorMessage {
                Text(errorMessage)
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.accent)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }

            SwissHairline()

            PlatformLoginWebView(
                platform: profile.platform,
                profileID: profile.id,
                reloadToken: captureTrigger,
                capture: capture,
                onError: { errorMessage = $0.localizedDescription },
                onCookiesCaptured: { jar in
                    try save(jar, Date())
                    captured = true
                    errorMessage = nil
                    statusMessage = "Signed in and saved. Click Done to close."
                },
                onPageLoaded: { urlStr in
                    currentURL = urlStr
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !currentURL.isEmpty {
                SwissHairline()
                Text(currentURL)
                    .font(SwissFont.microTabular)
                    .foregroundStyle(SwissColor.inkTertiary)
                    .lineLimit(1)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                    .background(SwissColor.surface)
            }
        }
        .onDisappear { capture.close() }
        .frame(width: 780, height: 660)
        .background(SwissColor.surface)
    }
}

// MARK: - Menus & Account Assignment Pickers

struct ResearchSessionMenu: View {
    @State private var isHovered = false
    @State private var selectionError: String?
    let platform: Platform
    let profiles: [ResearchSessionProfile]
    @Binding var activeProfileID: String?
    var autoProfile: ResearchSessionProfile? = nil
    @State private var usableProfileIDs: Set<String> = []
    let onManage: () -> Void

    private var platformProfiles: [ResearchSessionProfile] {
        profiles.filter { $0.platform == platform }
    }

    private var manualProfile: ResearchSessionProfile? {
        guard let id = activeProfileID else { return nil }
        return platformProfiles.first { $0.id == id }
    }

    private var effectiveProfile: ResearchSessionProfile? {
        if let manualProfile { return manualProfile }
        return autoProfile
    }

    private var labelText: String {
        if let manualProfile {
            return "Session: \(manualProfile.name)"
        }
        if let profile = autoProfile {
            return "Auto: \(profile.name)"
        }
        return "Anonymous"
    }

    private func select(_ id: String?) {
        do {
            try ResearchSessionStore.setActiveProfileID(id, for: platform)
            activeProfileID = id
        } catch { selectionError = error.localizedDescription }
    }

    var body: some View {
        let isAnon = effectiveProfile == nil
        let isExpired = effectiveProfile.map { $0.sessionExpired && !usableProfileIDs.contains($0.id) } ?? false
        let needsSignIn = effectiveProfile.map { !usableProfileIDs.contains($0.id) } ?? false
        let warnState = isExpired || needsSignIn
        let displayText: String = {
            if isExpired { return "\(labelText) · Expired" }
            if needsSignIn { return "\(labelText) · Sign in" }
            return labelText
        }()
        Menu {
            Button {
                select(nil)
            } label: {
                let autoLabel = autoProfile.map { "Auto (\($0.name))" } ?? "Anonymous (logged-out)"
                if activeProfileID == nil {
                    Label(autoLabel, systemImage: "checkmark")
                } else {
                    Text(autoLabel)
                }
            }
            if !platformProfiles.isEmpty {
                Divider()
                ForEach(platformProfiles) { profile in
                    Button {
                        select(profile.id)
                    } label: {
                        let suffix = usableProfileIDs.contains(profile.id) ? "" : (profile.sessionExpired ? " (Expired)" : " (Not signed in)")
                        if activeProfileID == profile.id {
                            Label("Logged in: \(profile.name)\(suffix)", systemImage: "checkmark")
                        } else {
                            Text("Logged in: \(profile.name)\(suffix)")
                        }
                    }
                }
            }
            Divider()
            Button("Manage \(platform.displayName) accounts…", action: onManage)
        } label: {
            HStack(spacing: 5) {
                Rectangle()
                    .fill(warnState ? SwissColor.caution : (isAnon ? SwissColor.inkTertiary : SwissColor.positive))
                    .frame(width: 5, height: 5)
                Text(displayText)
                    .font(SwissFont.microStrong)
                    .foregroundStyle(isAnon ? SwissColor.inkSecondary : SwissColor.ink)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(isHovered ? SwissColor.surfaceMuted.opacity(0.65) : Color.clear, in: Rectangle())
            .overlay {
                Rectangle().strokeBorder(
                    warnState
                        ? SwissColor.caution.opacity(0.8)
                        : (isAnon
                            ? (isHovered ? SwissColor.ink.opacity(0.45) : SwissColor.hairline)
                            : SwissColor.positive.opacity(isHovered ? 0.85 : 0.55)),
                    lineWidth: 1
                )
            }
            .animation(SwissMotion.hover, value: isHovered)
            .onHover { isHovered = $0 }
        }
        .alert("Couldn’t change the default account", isPresented: Binding(
            get: { selectionError != nil }, set: { if !$0 { selectionError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(selectionError ?? "") }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .onChange(of: platformProfiles, initial: true) { _, current in
            let now = Date()
            usableProfileIDs = Set(current.filter { $0.hasUsableCredentials(at: now) }.map(\.id))
        }
    }
}

/// Compact per-niche or per-creator TikTok/YouTube account assignment menu with built-in manager sheet.
struct SessionAssignmentMenu: View {
    enum Target: Equatable {
        case topic(String)
        case creator(id: String, topics: [String])

        func match(for platform: Platform, defaults: UserDefaults = .standard) -> (profile: ResearchSessionProfile?, source: SessionResolutionSource) {
            switch self {
            case .topic(let term):
                ResearchSessionStore.resolveProfile(forPlatform: platform, term: term, fallbackToActive: false, defaults: defaults)
            case .creator(let id, let topics):
                ResearchSessionStore.resolveProfile(forPlatform: platform, creatorID: id, creatorTopics: topics, fallbackToActive: false, defaults: defaults)
            }
        }
    }

    let platform: Platform
    let target: Target

    @State private var profiles: [ResearchSessionProfile] = []
    @State private var activeProfileID: String? = nil
    @State private var assignedID: String? = nil
    @State private var match: (profile: ResearchSessionProfile?, source: SessionResolutionSource) = (nil, .anonymous)
    @State private var assignmentError: String?
    @State private var showManager = false
    @State private var isHovered = false

    private var platformProfiles: [ResearchSessionProfile] {
        profiles.filter { $0.platform == platform }
    }

    private func reloadState() {
        match = target.match(for: platform)
        profiles = ResearchSessionStore.loadProfiles()
        activeProfileID = ResearchSessionStore.activeProfileID(for: platform)
        switch target {
        case .topic(let term):
            assignedID = ResearchSessionStore.assignedProfileID(forTopic: term, platform: platform)
        case .creator(let id, _):
            assignedID = ResearchSessionStore.assignedProfileID(forCreatorID: id, platform: platform)
        }
    }

    private func assign(_ profileID: String?) {
        do {
            switch target {
            case .topic(let term):
                try ResearchSessionStore.setAssignedProfileID(profileID, forTopic: term, platform: platform)
            case .creator(let id, _):
                try ResearchSessionStore.setAssignedProfileID(profileID, forCreatorID: id, platform: platform)
            }
            reloadState()
        } catch {
            assignmentError = error.localizedDescription
        }
    }

    var body: some View {
        let current = match
        let isAssigned = current.profile != nil
        let isExpired = current.profile.map { $0.sessionExpired && $0.expiredFileDigest == nil } ?? false
        let labelText: String = {
            if let assignedID, let profile = platformProfiles.first(where: { $0.id == assignedID }) {
                return "\(platform.displayName): \(profile.name)"
            }
            if let profile = current.profile {
                return "\(platform.displayName): \(profile.name) (auto)"
            }
            return "\(platform.displayName): Anonymous"
        }()

        Menu {
            Button {
                assign(nil)
            } label: {
                let autoNote = (assignedID == nil && current.profile != nil)
                    ? "Auto (\(current.source.displayReason))"
                    : "Auto (by main keyword / Anonymous)"
                if assignedID == nil {
                    Label(autoNote, systemImage: "checkmark")
                } else {
                    Text(autoNote)
                }
            }

            if !platformProfiles.isEmpty {
                Divider()
                ForEach(platformProfiles) { profile in
                    Button {
                        assign(profile.id)
                    } label: {
                        if assignedID == profile.id {
                            Label(profile.assignmentLabel, systemImage: "checkmark")
                        } else {
                            Text(profile.assignmentLabel)
                        }
                    }
                }
            }

            Divider()
            Button("Manage & Sign In \(platform.displayName) Accounts…") {
                showManager = true
            }
        } label: {
            HStack(spacing: 5) {
                Rectangle()
                    .fill(isExpired ? SwissColor.caution : (isAssigned ? SwissColor.positive : SwissColor.inkTertiary))
                    .frame(width: 5, height: 5)
                Text(isExpired ? "\(labelText) · Expired" : labelText)
                    .font(SwissFont.microStrong)
                    .foregroundStyle(isAssigned ? SwissColor.ink : SwissColor.inkSecondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(isHovered ? SwissColor.surfaceMuted.opacity(0.65) : Color.clear, in: Rectangle())
            .overlay {
                Rectangle().strokeBorder(
                    isExpired
                        ? SwissColor.caution.opacity(0.8)
                        : (isAssigned ? SwissColor.positive.opacity(0.55) : SwissColor.hairline),
                    lineWidth: 1
                )
            }
            .animation(SwissMotion.hover, value: isHovered)
            .onHover { isHovered = $0 }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(current.source.displayReason)
        .onAppear { reloadState() }
        .onChange(of: platform) { _, _ in reloadState() }
        .onChange(of: target) { _, _ in reloadState() }
        .onReceive(NotificationCenter.default.publisher(for: ResearchSessionStore.didChangeNotification)) { _ in
            reloadState()
        }
        .alert("Couldn’t change the account assignment", isPresented: Binding(
            get: { assignmentError != nil }, set: { if !$0 { assignmentError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(assignmentError ?? "")
        }
        .sheet(isPresented: $showManager) {
            ResearchSessionManagerSheet(
                platform: platform,
                profiles: $profiles,
                activeProfileID: $activeProfileID,
                suggestedKeyword: {
                    if case .topic(let t) = target { return t }
                    return ""
                }()
            )
        }
    }
}

// MARK: - Session Manager Sheet

struct ResearchSessionManagerSheet: View {
    let platform: Platform
    @Binding var profiles: [ResearchSessionProfile]
    @Binding var activeProfileID: String?
    var suggestedKeyword: String = ""
    @Environment(\.dismiss) private var dismiss

    @State private var draft = ResearchProfileDraft()
    @State private var errorMessage: String?
    @State private var usableProfileIDs: Set<String> = []
    @State private var signingInProfile: ResearchSessionProfile?
    @State private var editingKeywordsForID: String?
    @State private var editingKeywordsDraft = ""
    @State private var originalKeywords: [String] = []

    private var platformProfiles: [ResearchSessionProfile] {
        profiles.filter { $0.platform == platform }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("\(platform.displayName.uppercased()) ACCOUNTS")
                    Text("\(platform.displayName) Research Accounts")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                    Text("Sign in directly inside the app and bind each account to main keywords (e.g. \"asl\", \"adhd\"). Every query, dashboard, tracked channel, and batch refresh matching that keyword automatically uses that account.")
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 14)

            SwissHairline(strong: true)
                .padding(.horizontal, 22)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    if !platformProfiles.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SwissKicker("Saved \(platform.displayName) Accounts (\(platformProfiles.count))")
                            ForEach(platformProfiles) { profile in
                                profileRow(profile)
                            }
                        }
                    }

                    SwissHairline()

                    VStack(alignment: .leading, spacing: 10) {
                        SwissKicker("Add \(platform.displayName) Account")
                        SwissTextField(
                            placeholder: "Account name (e.g. ASL TikTok, ADHD TikTok)",
                            text: $draft.name
                        )
                        SwissTextField(
                            placeholder: "Main keywords, comma-separated (e.g. asl, sign language)",
                            text: $draft.keywordsCSV
                        )
                        SwissTextField(
                            placeholder: "Optional notes (e.g. Warmed on ASL learning videos)",
                            text: $draft.notes
                        )

                        DisclosureGroup("Advanced: Import existing cookie file instead") {
                            HStack(spacing: 8) {
                                SwissTextField(placeholder: "Cookie file path (optional)", text: $draft.authFilePath)
                                Button("Choose file…") { pickFile() }
                                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                            }
                            .padding(.top, 6)
                        }
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)

                        HStack(spacing: 8) {
                            Button("Add & Sign In to \(platform.displayName)…") {
                                add(importingFile: false)
                            }
                            .buttonStyle(SwissPrimaryButtonStyle())
                            .disabled(draft.name.trimmingUnicodeWhitespace.isEmpty)

                            if !draft.authFilePath.isEmpty {
                                Button("Add with File") {
                                    add(importingFile: true)
                                }
                                .buttonStyle(SwissOutlineButtonStyle())
                                .disabled(draft.name.trimmingUnicodeWhitespace.isEmpty)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            SwissHairline()
                .padding(.horizontal, 22)

            HStack {
                Button("Default to Anonymous") {
                    selectDefault(nil)
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                .disabled(activeProfileID == nil)
                Spacer()
                Text("Cookies saved locally with 0600 permissions")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkTertiary)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: 600, height: 560)
        .background(SwissColor.surface)
        .onAppear {
            if draft.keywordsCSV.isEmpty {
                draft.keywordsCSV = suggestedKeyword.trimmingUnicodeWhitespace.lowercased()
            }
            if case .failure(let error) = ResearchSessionStore.loadProfilesResult() {
                errorMessage = error.localizedDescription
            }
        }
        .onChange(of: platformProfiles, initial: true) { _, current in
            let now = Date()
            usableProfileIDs = Set(current.filter { $0.hasUsableCredentials(at: now) }.map(\.id))
        }
        .alert("Couldn’t update the research account", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
        .sheet(item: $signingInProfile) { profile in
            InAppPlatformLoginSheet(profile: profile) { jar, now in
                try ResearchSessionStore.completeSignIn(jar, for: profile, at: now)
                reloadProfiles()
            }
        }
    }

    @ViewBuilder
    private func profileRow(_ profile: ResearchSessionProfile) -> some View {
        let hasCookie = usableProfileIDs.contains(profile.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .font(SwissFont.bodyStrong)
                            .foregroundStyle(SwissColor.ink)
                        if profile.sessionExpired && !hasCookie {
                            SwissTag("SESSION EXPIRED", tone: .caution)
                        } else if hasCookie {
                            SwissTag("SIGNED IN", tone: .positive)
                        } else {
                            SwissTag("NOT SIGNED IN", tone: .caution)
                        }
                        if activeProfileID == profile.id {
                            SwissTag("DEFAULT")
                        }
                    }

                    if !profile.assignedKeywords.isEmpty {
                        Text("Keywords: \(profile.assignedKeywords.joined(separator: ", "))")
                            .font(SwissFont.microStrong)
                            .foregroundStyle(SwissColor.accent)
                    } else {
                        Text("No main keywords assigned yet")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkTertiary)
                    }

                    HStack(spacing: 8) {
                        if let signedAt = profile.lastSignedInAt {
                            Text("Signed in \(Date(timeIntervalSince1970: signedAt).formatted(date: .abbreviated, time: .shortened))")
                                .font(SwissFont.microTabular)
                                .foregroundStyle(SwissColor.inkSecondary)
                        } else if hasCookie {
                            Text(URL(fileURLWithPath: profile.authFilePath).lastPathComponent)
                                .font(SwissFont.microTabular)
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                        if !profile.notes.isEmpty {
                            Text("· \(profile.notes)")
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                Button(hasCookie ? "Re-Sign In" : "Sign In…") {
                    signingInProfile = profile
                }
                .buttonStyle(SwissPrimaryButtonStyle(compact: true))

                Button("Keywords") {
                    if editingKeywordsForID == profile.id {
                        editingKeywordsForID = nil
                    } else {
                        editingKeywordsForID = profile.id
                        originalKeywords = profile.assignedKeywords
                        editingKeywordsDraft = profile.assignedKeywords.joined(separator: ", ")
                    }
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))

                if activeProfileID != profile.id {
                    Button("Set Default") {
                        selectDefault(profile.id)
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                }

                Button(role: .destructive) {
                    do {
                        try ResearchSessionStore.deleteProfile(profile.id)
                        reloadProfiles()
                    } catch { errorMessage = error.localizedDescription }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete account profile")
            }

            if editingKeywordsForID == profile.id {
                HStack(spacing: 8) {
                    SwissTextField(
                        placeholder: "Main keywords, comma-separated (e.g. asl, sign language)",
                        text: $editingKeywordsDraft,
                        font: SwissFont.micro,
                        onSubmit: { saveKeywords(for: profile.id) }
                    )
                    Button("Save") { saveKeywords(for: profile.id) }
                        .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
    }

    private func selectDefault(_ id: String?) {
        do {
            try ResearchSessionStore.setActiveProfileID(id, for: platform)
            activeProfileID = id
        } catch { errorMessage = error.localizedDescription }
    }

    private func reloadProfiles() {
        profiles = ResearchSessionStore.loadProfiles()
        activeProfileID = ResearchSessionStore.activeProfileID(for: platform)
    }

    private func saveKeywords(for profileID: String) {
        do {
            try ResearchSessionStore.changeKeywords(editingKeywordsDraft, for: profileID, originally: originalKeywords)
            reloadProfiles()
            editingKeywordsForID = nil
        } catch { errorMessage = error.localizedDescription }
    }

    private func add(importingFile: Bool) {
        do {
            let added = try draft.add(for: platform, importingFile: importingFile)
            reloadProfiles()
            if !importingFile { signingInProfile = added }
        } catch { errorMessage = error.localizedDescription }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.title = "Select \(platform.displayName) Session File"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            draft.authFilePath = url.path
        }
    }
}
