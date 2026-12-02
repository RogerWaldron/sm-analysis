import Foundation
import SwiftUI
import WebKit

@MainActor
private func withProfileStore(_ body: (UserDefaults, URL) throws -> Void) throws {
    let suite = UUID().uuidString
    let defaults = try require(UserDefaults(suiteName: suite))
    let directory = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
    try body(defaults, directory)
}

private func loginJar(_ value: String = "fixture", expiry: Int = 0, path: String = "/") -> String {
    "# Netscape HTTP Cookie File\nwww.tiktok.com\tFALSE\t\(path)\tTRUE\t\(expiry)\tsessionid\t\(value)\n"
}

extension CatalogTests {
    @MainActor static func testUnreadableProfileListRetainsDraft() throws {
        try withProfileStore { defaults, _ in
            let key = "SMAnalysis.researchSessionProfiles"
            let corrupt = Data("[{".utf8)
            var draft = ResearchProfileDraft(name: " Work ", keywordsCSV: " Tea;tea", notes: "memo")
            defaults.set(corrupt, forKey: key)
            try expect((try? draft.add(for: .tiktok, importingFile: false, defaults: defaults)) == nil, "Malformed data must reject add")
            try expectEqual(defaults.data(forKey: key), corrupt)
            defaults.set(42, forKey: key)
            try expect((try? draft.add(for: .tiktok, importingFile: false, defaults: defaults)) == nil, "Reject wrong type")
            try expectEqual(defaults.integer(forKey: key), 42)
            try expectEqual(draft.name, " Work ")
            try expectEqual(draft.keywordsCSV, " Tea;tea")
            try expectEqual(draft.notes, "memo")
            defaults.removeObject(forKey: key)
            let profile = try draft.add(for: .tiktok, importingFile: false, defaults: defaults)
            try expectEqual(profile.name, "Work")
            try expectEqual(profile.assignedKeywords, ["tea"])
            try expectEqual(ResearchSessionStore.loadProfiles(defaults: defaults), [profile])
            try expectEqual(draft.name, "")
        }
    }

    @MainActor static func testProfileCommandsUseCurrentRecord() throws {
        try withProfileStore { defaults, directory in
            var first = ResearchProfileDraft(name: "First")
            var second = ResearchProfileDraft(name: "Second")
            let original = try first.add(for: .tiktok, importingFile: false, defaults: defaults)
            let other = try second.add(for: .tiktok, importingFile: false, defaults: defaults)
            let now = Date(timeIntervalSince1970: 100)
            try ResearchSessionStore.changeKeywords("tea", for: original.id, originally: [], defaults: defaults)
            try ResearchSessionStore.completeSignIn(loginJar("first"), for: original, at: now, defaults: defaults, directory: directory)
            let signed = try require(ResearchSessionStore.loadProfiles(defaults: defaults).first)
            try expectEqual(signed.assignedKeywords, ["tea"])
            try ResearchSessionStore.changeKeywords("", for: original.id, originally: [], defaults: defaults)
            try expect((try? ResearchSessionStore.changeKeywords("stale", for: original.id, originally: [], defaults: defaults)) == nil, "Conflicting keyword edits need a fresh draft")
            ResearchSessionStore.markSessionExpired(profileID: signed.id, matching: signed, expired: true, defaults: defaults)
            try ResearchSessionStore.changeKeywords("coffee", for: original.id, originally: ["tea"], defaults: defaults)
            try expect((try? ResearchSessionStore.completeSignIn(loginJar("stale"), for: original, at: now, defaults: defaults, directory: directory)) == nil, "Reject an obsolete sign-in")
            try expectEqual(try String(contentsOfFile: signed.authFilePath, encoding: .utf8), loginJar("first"))
            let current = ResearchSessionStore.loadProfiles(defaults: defaults)
            try expectEqual(current.count, 2)
            try expectEqual(current.first?.sessionExpired, true)
            try expectEqual(current.first?.assignedKeywords, ["coffee"])
            try expectEqual(current.last, other)
            // A clock can repeat while both captures use the same managed file.
            try ResearchSessionStore.completeSignIn(loginJar("second"), for: signed, at: now, defaults: defaults, directory: directory)
            ResearchSessionStore.markSessionExpired(profileID: signed.id, matching: signed, expired: true, defaults: defaults)
            let refreshed = try require(ResearchSessionStore.loadProfiles(defaults: defaults).first)
            try expectEqual(refreshed.lastSignedInAt, signed.lastSignedInAt)
            try expectEqual(refreshed.authFilePath, signed.authFilePath)
            try expect(!refreshed.sessionExpired, "A health callback belongs to its own capture")
            try expect((try? ResearchSessionStore.completeSignIn(loginJar("late"), for: signed, at: now, defaults: defaults, directory: directory)) == nil, "Reject the superseded capture even when the timestamps agree")
            try expectEqual(try String(contentsOfFile: signed.authFilePath, encoding: .utf8), loginJar("second"))
            try ResearchSessionStore.deleteProfile(original.id, defaults: defaults)
            try expect((try? ResearchSessionStore.completeSignIn(loginJar(), for: signed, at: now, defaults: defaults, directory: directory)) == nil, "Late sign-in cannot restore deletion")
            try expect((try? ResearchSessionStore.changeKeywords("revived", for: signed.id, originally: ["coffee"], defaults: defaults)) == nil, "Late keyword edit cannot restore deletion")
            try expectEqual(ResearchSessionStore.loadProfiles(defaults: defaults), [other])
        }
    }

    @MainActor static func testProfileDeletionPreparesAllChanges() throws {
        try withProfileStore { defaults, _ in
            let work = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: "")
            let personal = ResearchSessionProfile(id: "personal", name: "Personal", platform: .tiktok, authFilePath: "")
            try ResearchSessionStore.addProfile(work, defaults: defaults)
            try ResearchSessionStore.addProfile(personal, defaults: defaults)
            for profile in [work, personal] {
                try ResearchSessionStore.setAssignedProfileID(profile.id, forTopic: profile.name, platform: .tiktok, defaults: defaults)
                try ResearchSessionStore.setAssignedProfileID(profile.id, forCreatorID: profile.name, platform: .tiktok, defaults: defaults)
            }
            try ResearchSessionStore.setActiveProfileID(personal.id, for: .tiktok, defaults: defaults)
            for key in ["SMAnalysis.topicSessionAssignments", "SMAnalysis.creatorSessionAssignments"] {
                let valid = try require(defaults.data(forKey: key))
                defaults.set("unreadable", forKey: key)
                let before = defaults.dictionaryRepresentation() as NSDictionary
                try expect((try? ResearchSessionStore.deleteProfile(work.id, defaults: defaults)) == nil, "Reject partial deletion")
                try expectEqual(defaults.dictionaryRepresentation() as NSDictionary, before)
                defaults.set(valid, forKey: key)
            }
            try ResearchSessionStore.deleteProfile(work.id, defaults: defaults)
            try expectEqual(ResearchSessionStore.activeProfileID(for: .tiktok, defaults: defaults), personal.id)
            try expectEqual(ResearchSessionStore.allTopicAssignments(for: .tiktok, defaults: defaults), ["personal": personal.id])
            try expectEqual(ResearchSessionStore.allCreatorAssignments(for: .tiktok, defaults: defaults), ["personal": personal.id])
            try ResearchSessionStore.deleteProfile(personal.id, defaults: defaults)
            try expectEqual(ResearchSessionStore.activeProfileID(for: .tiktok, defaults: defaults), nil)
            try expectEqual(ResearchSessionStore.loadProfiles(defaults: defaults), [])
        }
    }

    @MainActor static func testMenuRejectsUnavailableProfile() throws {
        try withProfileStore { defaults, _ in
            let old = ResearchSessionProfile(id: "old", name: "Old", platform: .tiktok, authFilePath: "")
            let work = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: "")
            let youtube = ResearchSessionProfile(id: "yt", name: "Work", platform: .youtube, authFilePath: "")
            for profile in [old, work, youtube] { try ResearchSessionStore.addProfile(profile, defaults: defaults) }
            try ResearchSessionStore.deleteProfile(old.id, defaults: defaults)
            let choices: [((String?) throws -> Void, () -> String?)] = [
                ({ try ResearchSessionStore.setActiveProfileID($0, for: .tiktok, defaults: defaults) },
                 { ResearchSessionStore.activeProfileID(for: .tiktok, defaults: defaults) }),
                ({ try ResearchSessionStore.setAssignedProfileID($0, forTopic: "tea", platform: .tiktok, defaults: defaults) },
                 { ResearchSessionStore.assignedProfileID(forTopic: "tea", platform: .tiktok, defaults: defaults) }),
                ({ try ResearchSessionStore.setAssignedProfileID($0, forCreatorID: "maker", platform: .tiktok, defaults: defaults) },
                 { ResearchSessionStore.assignedProfileID(forCreatorID: "maker", platform: .tiktok, defaults: defaults) })
            ]
            for (set, get) in choices {
                try set(work.id)
                for invalid in [old.id, youtube.id] {
                    try expect((try? set(invalid)) == nil, "Reject a removed or wrong-platform profile")
                    try expectEqual(get(), work.id)
                }
                try set(nil)
                try expectEqual(get(), nil)
            }
        }
    }

    @MainActor static func testProfileNamesRespectCatalogScope() throws {
        try withProfileStore { defaults, _ in
            var first = ResearchProfileDraft(name: "Café Straße")
            let original = try first.add(for: .youtube, importingFile: false, defaults: defaults)
            for alias in [" CAFÉ STRASSE ", "Cafe\u{301} Straße", "\u{a0}café straße"] {
                var draft = ResearchProfileDraft(name: alias)
                try expect((try? draft.add(for: .youtube, importingFile: false, defaults: defaults)) == nil, "Reject colliding observation label")
                try expectEqual(draft.name, alias)
            }
            var cross = ResearchProfileDraft(name: original.name)
            var distinct = ResearchProfileDraft(name: original.name + "\u{200b}")
            _ = try cross.add(for: .tiktok, importingFile: false, defaults: defaults)
            _ = try distinct.add(for: .youtube, importingFile: false, defaults: defaults)
            try expectEqual(ResearchSessionStore.loadProfiles(defaults: defaults).count, 3)
        }
    }

    @MainActor static func testProfileImportPreservesExactPath() throws {
        try withProfileStore { defaults, directory in
            let plain = directory.appending(path: "session")
            let spaced = directory.appending(path: "session ")
            try Data("sessionid=plain".utf8).write(to: plain)
            try Data("sessionid=spaced".utf8).write(to: spaced)
            var draft = ResearchProfileDraft(name: "Work", keywordsCSV: "tea", authFilePath: spaced.path)
            let saved = try draft.add(for: .tiktok, importingFile: true, defaults: defaults)
            try expectEqual(saved.authFilePath, spaced.path)
            let routed = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "tea", defaults: defaults)
            try expectEqual(ResearchCookies.header(routed.authHeader, for: URL(string: "https://www.tiktok.com/")), "sessionid=spaced")
            var malformed = ResearchProfileDraft(name: "Invalid", authFilePath: plain.path + "\0tail")
            try expect((try? malformed.add(for: .tiktok, importingFile: true, defaults: defaults)) == nil, "A path with NUL cannot select its prefix")
        }
    }

    @MainActor static func testCaptureAndImportRequireSearchLogin() throws {
        try withProfileStore { defaults, directory in
            let now = Date(timeIntervalSince1970: 100)
            let profile = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: "")
            try ResearchSessionStore.addProfile(profile, defaults: defaults)
            try ResearchSessionStore.completeSignIn(loginJar(), for: profile, at: now, defaults: defaults, directory: directory)
            let current = try require(ResearchSessionStore.loadProfiles(defaults: defaults).first)
            let file = directory.appending(path: "external")
            let epochCookie = try require(HTTPCookie(properties: [.domain: "www.tiktok.com", .path: "/", .name: "sessionid",
                                                                  .value: "old", .expires: Date(timeIntervalSince1970: 0)]))
            try expectEqual(ResearchCookies.jar([epochCookie], platform: .tiktok), nil)
            for invalid in [loginJar(expiry: 99), loginJar(expiry: 100), loginJar(path: "/watch"),
                            loginJar().replacingOccurrences(of: "sessionid", with: "theme"),
                            loginJar().replacingOccurrences(of: "tiktok.com", with: "youtube.com")] {
                try Data(invalid.utf8).write(to: file)
                var draft = ResearchProfileDraft(name: "Import", authFilePath: file.path)
                try expect((try? draft.add(for: .tiktok, importingFile: true, now: now, defaults: defaults)) == nil, "Reject unusable import")
                try expect((try? ResearchSessionStore.completeSignIn(invalid, for: current, at: now, defaults: defaults, directory: directory)) == nil, "Reject unusable replacement")
            }
            try expectEqual(ResearchSessionStore.loadProfiles(defaults: defaults), [current])
            try expectEqual(try String(contentsOfFile: current.authFilePath, encoding: .utf8), loginJar())
            try Data(loginJar(expiry: 101).utf8).write(to: file)
            var draft = ResearchProfileDraft(name: "Import", authFilePath: file.path)
            let imported = try draft.add(for: .tiktok, importingFile: true, now: now, defaults: defaults)
            for offset in [0, 1, 2] {
                let date = now.addingTimeInterval(Double(offset))
                try expectEqual(imported.hasUsableCredentials(at: date), offset == 0)
                let result = ResolvedResearchSession.resolve(imported, credentials: imported.loadHeaderValue(), source: .defaultSession, now: date)
                try expectEqual(result.needsSignIn, offset != 0)
            }
        }
    }

    @MainActor static func testLoginReadLifetime() throws {
        let capture = LoginCookieCapture()
        let first = try require(capture.begin(manual: false))
        try expectEqual(capture.begin(manual: true), nil)
        var attempts = 0, errors = 0
        func failure(_: Error) { errors += 1 }
        try expect(!capture.finish(first, save: { attempts += 1; throw ResearchProfileError.noLogin }, onError: failure), "Manual capture explains a missing login")
        try expectEqual(errors, 1)
        let retry = try require(capture.begin(manual: true))
        try expect(!capture.finish(first, save: { attempts += 1 }, onError: failure), "A stale reply cannot save")
        try expect(capture.finish(retry, save: { attempts += 1 }, onError: failure), "Retry commits once")
        try expect(!capture.finish(retry, save: { attempts += 1 }, onError: failure), "Ignore duplicate delivery")
        try expectEqual(capture.begin(manual: true), nil)
        let second = LoginCookieCapture()
        let automatic = try require(second.begin(manual: false))
        _ = second.finish(automatic, save: { throw ResearchProfileError.noLogin }, onError: failure)
        try expectEqual(errors, 1)
        let pending = try require(second.begin(manual: false))
        // Dispatch via the protocol witness, the same mechanism SwiftUI uses at teardown.
        func dismantle<V: NSViewRepresentable>(_ type: V.Type, view: V.NSViewType, coordinator: V.Coordinator) {
            type.dismantleNSView(view, coordinator: coordinator)
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        let coordinator = PlatformLoginWebView.Coordinator(platform: .tiktok, capture: second, onError: failure,
                                                           onCookiesCaptured: { _ in attempts += 1 }, onPageLoaded: { _ in })
        coordinator.attach(webView: view)
        dismantle(PlatformLoginWebView.self, view: view, coordinator: coordinator)
        try expect(!second.finish(pending, save: { attempts += 1 }, onError: failure), "Teardown invalidates an outstanding read")
        try expectEqual(second.begin(manual: false), nil)
        try expectEqual(attempts, 2)
    }

    @MainActor static func testWebKitCookieCaptureHandoff() async throws {
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        let profile = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: "", assignedKeywords: ["tea"])
        try ResearchSessionStore.addProfile(profile, defaults: defaults)
        var errors: [Error] = [], saves = 0
        let coordinator = PlatformLoginWebView.Coordinator(platform: .tiktok, capture: LoginCookieCapture(),
            onError: { errors.append($0) }, onCookiesCaptured: { jar in
                try ResearchSessionStore.completeSignIn(jar, for: profile, at: Date(), defaults: defaults, directory: directory)
                saves += 1
            }, onPageLoaded: { _ in })
        coordinator.attach(webView: view)
        defer { PlatformLoginWebView.dismantleNSView(view, coordinator: coordinator) }
        let jar = view.configuration.websiteDataStore.httpCookieStore
        func waitForCallback(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            while !condition() {
                guard ContinuousClock.now < deadline else { throw TestFailure(description: "No local WebKit cookie-store callback") }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let preference = try require(HTTPCookie(properties: [.domain: "www.tiktok.com", .path: "/", .name: "theme", .value: "light"]))
        await jar.setCookie(preference)
        coordinator.inspectCookies(forceCapture: true)
        try await waitForCallback { !errors.isEmpty }
        try expectEqual(errors.first as? ResearchProfileError, .noLogin)
        try expectEqual(ResearchSessionStore.loadProfiles(defaults: defaults), [profile])
        let login = try require(HTTPCookie(properties: [.domain: "www.tiktok.com", .path: "/", .name: "sessionid", .value: "test"]))
        await jar.setCookie(login)
        coordinator.inspectCookies(forceCapture: false)
        try await waitForCallback { saves == 1 }
        let resolved = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "tea", defaults: defaults)
        try expectEqual(resolved.context, .authenticated(label: "Work"))
        try expectEqual(ResearchCookies.authenticatedHeader(resolved.authHeader, for: URL(string: "https://www.tiktok.com/search/video")),
                        "sessionid=test; theme=light")
        try expectEqual(errors.count, 1)
    }

    @MainActor static func testPrivateCookiePublication() throws {
        try withProfileStore { defaults, directory in
            let profile = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: "")
            try ResearchSessionStore.addProfile(profile, defaults: defaults)
            let destination = ResearchSessionStore.sessionFileURL(forProfileID: profile.id, directory: directory)
            // A nonempty directory at the destination forces rename to fail after staging.
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let preserved = destination.appending(path: "keep")
            try Data([7]).write(to: preserved)
            try expect((try? ResearchSessionStore.completeSignIn(loginJar(), for: profile, at: Date(), defaults: defaults, directory: directory)) == nil, "Publication failure must surface")
            try expectEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [destination.lastPathComponent])
            try expectEqual(try Data(contentsOf: preserved), Data([7]))
            try expectEqual(ResearchSessionStore.loadProfiles(defaults: defaults), [profile])
            try FileManager.default.removeItem(at: destination)
            try Data("old".utf8).write(to: destination)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
            try ResearchSessionStore.completeSignIn(loginJar(), for: profile, at: Date(), defaults: defaults, directory: directory)
            try expectEqual(try String(contentsOf: destination, encoding: .utf8), loginJar())
            try expectEqual(try FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int, 0o600)
        }
    }

    @MainActor static func testLegacyProfileCookieFileIdentity() throws {
        try withProfileStore { _, directory in
            let canonical = UUID().uuidString
            let ids = ["ab", "a/b", "...", "/", canonical, canonical.lowercased()]
            for id in ids {
                _ = try ResearchSessionStore.saveCookieHeader(loginJar(id), forProfileID: id, directory: directory)
            }
            try expectEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, ids.count)
            for id in ids {
                let url = ResearchSessionStore.sessionFileURL(forProfileID: id, directory: directory)
                try expectEqual(try String(contentsOf: url, encoding: .utf8), loginJar(id))
                if id == canonical { try expectEqual(url.lastPathComponent, canonical + ".cookie") }
            }
        }
    }
}
