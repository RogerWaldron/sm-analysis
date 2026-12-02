import Foundation

extension CatalogTests {
    @MainActor static func testAssignmentPresentationAndCredentialDemand() throws {
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let work = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: "")
        let owner = ResearchSessionProfile(id: "owner", name: "Owner", platform: .tiktok, authFilePath: "")
        ResearchSessionStore.saveProfiles([work, owner], defaults: defaults)
        try ResearchSessionStore.setAssignedProfileID(work.id, forTopic: "Tea", platform: .tiktok, defaults: defaults)
        try ResearchSessionStore.setAssignedProfileID(owner.id, forCreatorID: "maker", platform: .tiktok, defaults: defaults)
        var reads: [String] = []
        func execute(term: String, creatorID: String? = nil, expired: Bool = false) -> ResolvedResearchSession {
            var selected = work
            selected.sessionExpired = expired
            return ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: term, creatorID: creatorID,
                profiles: [selected, owner], topicAssignments: ["tea": work.id], creatorAssignments: ["maker": owner.id],
                loadCookie: { reads.append($0.id); return nil })
        }
        let cases: [(SessionAssignmentMenu.Target, String?, SessionResolutionSource)] = [
            (.topic("TEA"), nil, .assignedTopic("tea")),
            (.creator(id: "maker", topics: ["tea"]), "maker", .assignedChannel)
        ]
        for (target, creatorID, source) in cases {
            let label = target.match(for: .tiktok, defaults: defaults)
            let request = execute(term: "TEA", creatorID: creatorID)
            try expectEqual(label.profile?.id, request.profile?.id)
            try expectEqual(label.source, source)
            try expectEqual(request.source, source)
        }
        try expect(execute(term: "tea", expired: true).needsSignIn, "Keep the expired assignment for sign-in")
        try expectEqual(execute(term: "coffee"), .anonymous)
        try expectEqual(reads, [work.id, owner.id])
    }

    @MainActor static func testAssignmentKeyRoundTrips() throws {
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = ["tea", "\u{301}tea", "\u{FE0F}:tea", ":tea:leaf"]
        let profiles = Platform.allCases.map { ResearchSessionProfile(id: $0.rawValue, name: $0.displayName, platform: $0, authFilePath: "") }
        ResearchSessionStore.saveProfiles(profiles, defaults: defaults)
        for profile in profiles {
            for key in keys {
                try ResearchSessionStore.setAssignedProfileID(profile.id, forTopic: key, platform: profile.platform, defaults: defaults)
                try ResearchSessionStore.setAssignedProfileID(profile.id, forCreatorID: key, platform: profile.platform, defaults: defaults)
            }
        }
        for profile in profiles {
            let expected = Dictionary(uniqueKeysWithValues: keys.map { ($0, profile.id) })
            try expectEqual(ResearchSessionStore.allTopicAssignments(for: profile.platform, defaults: defaults), expected)
            try expectEqual(ResearchSessionStore.allCreatorAssignments(for: profile.platform, defaults: defaults), expected)
            for key in keys {
                let topic = ResearchSessionStore.resolveProfile(forPlatform: profile.platform, term: key, defaults: defaults)
                let creator = ResearchSessionStore.resolveProfile(forPlatform: profile.platform, creatorID: key, defaults: defaults)
                try expectEqual(topic.profile?.id, profile.id)
                try expectEqual(topic.source, .assignedTopic(key))
                try expectEqual(creator.source, .assignedChannel)
            }
        }
    }

    @MainActor static func testCapturedTopicDeletion() async throws {
        try await withCatalog { store, runner in
            for term in ["tea", "coffee"] { await store.updateTopicState(term, to: .saved)?.value }
            var task: Task<Void, Never>?
            var selection = "tea"
            var pending: TopicDeletionRequest? = TopicDeletionRequest(term: selection) { task = store.deleteTopic($0) }
            let presented = try require(pending)
            selection = "coffee"
            pending = nil
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).savedNiches, ["coffee", "tea"])
            try expectEqual(presented.term, "tea")
            presented.confirm()
            try await require(task).value
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).savedNiches, [selection])
        }
    }

    @MainActor static func testRejectedAssignmentPreservesPreferences() throws {
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try ResearchSessionStore.addProfile(ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: ""), defaults: defaults)
        let setters: [(String, (String?) throws -> Void)] = [
            ("SMAnalysis.topicSessionAssignments", { try ResearchSessionStore.setAssignedProfileID($0, forTopic: "tea", platform: .tiktok, defaults: defaults) }),
            ("SMAnalysis.creatorSessionAssignments", { try ResearchSessionStore.setAssignedProfileID($0, forCreatorID: "tea", platform: .tiktok, defaults: defaults) })
        ]
        for (key, set) in setters {
            let malformed = Data(#"{"youtube:tea":"other","tiktok:tea":42}"#.utf8)
            for attempted in ["work", nil] as [String?] {
                defaults.set(malformed, forKey: key)
                try expect((try? set(attempted)) == nil, "Reject unreadable rows before writing")
                try expectEqual(defaults.data(forKey: key), malformed)
                defaults.set(42, forKey: key)
                try expect((try? set(attempted)) == nil, "A wrong storage type is not a missing map")
                try expectEqual(defaults.integer(forKey: key), 42)
            }
            let original = ["youtube:tea": "other"]
            defaults.set(try JSONEncoder().encode(original), forKey: key)
            try set("work")
            func read() throws -> [String: String] {
                try JSONDecoder().decode([String: String].self, from: require(defaults.data(forKey: key)))
            }
            try expectEqual(try read(), ["youtube:tea": "other", "tiktok:tea": "work"])
            try set(nil)
            try expectEqual(try read(), original)
        }
    }

    @MainActor static func testDashboardSuggestionOwnership() async throws {
        try await withCatalog { store, _ in
            let work = SessionContext.authenticated(label: "Work")
            for (term, platform, session, suggestion) in [
                ("Masse", Platform.youtube, work, "mass"),
                ("Maße", .tiktok, work, "dimensions"),
                ("Masse", .tiktok, .anonymous, "anonymous"),
                ("Maße", .youtube, work, "length")
            ] {
                try await store.saveNicheMetadata(query: term, platform: platform, session: session, suggestions: [suggestion], users: nil)
            }
            let library = store.library
            try expectEqual(library.dashboardSuggestions(for: " MASSE ", platform: .youtube, scope: .account("Work")), ["mass"])
            try expectEqual(library.dashboardSuggestions(for: "Maße", platform: .youtube, scope: .account("Work")), ["length"])
            try expectEqual(library.dashboardSuggestions(for: "Masse", platform: .tiktok, scope: .account("Work")), [])
            try expectEqual(library.dashboardPlatform(for: "Masse", scope: .account("Work"), retaining: .tiktok), .youtube)
            try expectEqual(library.dashboardPlatform(for: "Masse", scope: .anonymous, retaining: .youtube), .tiktok)
            for current in Platform.allCases {
                try expectEqual(library.dashboardPlatform(for: "Maße", scope: .account("Work"), retaining: current), current)
                try expectEqual(library.dashboardPlatform(for: "Empty", scope: .anonymous, retaining: current), current)
            }
        }
    }

    @MainActor static func testHistoricalScopeAfterSignOut() throws {
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("sessionid=fixture".utf8).write(to: file)
        let work = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: file.path)
        ResearchSessionStore.saveProfiles([work], defaults: defaults)
        try ResearchSessionStore.setAssignedProfileID(work.id, forTopic: "tea", platform: .tiktok, defaults: defaults)
        try expect(ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "tea", defaults: defaults).authHeader != nil,
                   "Establish the assigned signed-in state before removing its file")
        try FileManager.default.removeItem(at: file)
        let saved = try metricVideo("account", ["topic": "tea", "views": 41, "sessionMode": "authenticated", "sessionLabel": "Work"])
        let anonymous = try metricVideo("public", ["topic": "tea", "views": 12])
        let videos = [anonymous, saved]
        let scope = SessionDataScope.preferredScope(term: "tea", videos: videos, allowAllAccounts: true, defaults: defaults)
        try expectEqual(scope, .account("Work"))
        try expectEqual(videos.compactMap { $0.projected(in: scope)?.views }, [41])
        try expect(ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "tea", defaults: defaults).needsSignIn,
                   "A saved observation does not authorize another authenticated request")
    }
}
