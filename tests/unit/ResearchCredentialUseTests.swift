import Foundation
import Synchronization

extension CatalogTests {
    @MainActor static func testStatSessionAtDispatch() async throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
        let jar = "# Netscape HTTP Cookie File\nwww.tiktok.com\tFALSE\t/\tTRUE\t1001\tsessionid\tfixture\n"
        try Data(jar.utf8).write(to: file)
        let work = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: file.path, assignedKeywords: ["tea"])
        ResearchSessionStore.saveProfiles([work], defaults: defaults)
        let clock = Mutex(Date(timeIntervalSince1970: 1000))
        let sent = RecordingBox<String>()
        try await withCatalog { _, runner in
            let store = CatalogStore(cliRunner: runner, httpLoader: { request in
                let url = try require(request.url)
                guard url.path.contains("/video/") else { return (Data(), makeHTTPResponse(url: url, status: 404)) }
                let header = request.value(forHTTPHeaderField: "Cookie")
                await sent.append(header ?? "public")
                clock.withLock { $0 = Date(timeIntervalSince1970: 1001) }
                let count = header == nil ? 17 : 42
                return (Data("{\"stats\":{\"playCount\":\(count)}}".utf8), makeHTTPResponse(url: url))
            }, defaults: defaults, now: { clock.withLock { $0 } })
            let video = try metricVideo("123456789012", ["handle": "maker"])
            for _ in 0..<2 {
                try expectEqual(try await store.enrichVideoStats(videos: [video], topic: "tea").videosUpdated, 1)
            }
            try expectEqual(await sent.snapshot(), ["sessionid=fixture", "public"])
            let saved = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            try expectEqual(saved.projected(in: .account("Work"))?.views, 42)
            try expectEqual(saved.projected(in: .anonymous)?.views, 17)
        }
    }

    @MainActor static func testDownloadCredentialSnapshot() async throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
        try Data("sessionid=first".utf8).write(to: file)
        let work = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: file.path)
        ResearchSessionStore.saveProfiles([work], defaults: defaults)
        try ResearchSessionStore.setActiveProfileID(work.id, for: .tiktok, defaults: defaults)
        let command = try CatalogMovieDownload.command(for: metricVideo("123456789012", ["handle": "maker"]), defaults: defaults)
        try Data("sessionid=replacement".utf8).write(to: file)
        let paths = RecordingBox<String>()
        for shouldFail in [false, true] {
            do {
                _ = try await CatalogClient.downloadVideo(command) { args in
                    let arg = try require(args.first { $0.hasPrefix("--cookie-file=") })
                    let path = String(arg.dropFirst("--cookie-file=".count))
                    await paths.append(path)
                    try expect(path != file.path && args.contains("--session-label=Work"), "Expected private snapshot for Work")
                    let attributes = try FileManager.default.attributesOfItem(atPath: path)
                    try expectEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
                    let content = try String(contentsOfFile: path, encoding: .utf8)
                    try expectEqual(ResearchCookies.authenticatedHeader(content, for: URL(string: command.url)), "sessionid=first")
                    if shouldFail { throw URLError(.cannotLoadFromNetwork) }
                    return Data(#"{"savedPath":"/fixture"}"#.utf8)
                }
                try expect(!shouldFail, "Expected runner error")
            } catch let error as URLError { try expect(shouldFail && error.code == .cannotLoadFromNetwork, "Expected original error") }
            let path = try require(await paths.snapshot().last)
            try expect(!FileManager.default.fileExists(atPath: path), "Finished download retained a credential copy")
        }
        try expectEqual(try String(contentsOf: file, encoding: .utf8), "sessionid=replacement")
    }

    @MainActor static func testCredentialHealthHandoff() async throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
        try Data("sessionid=old".utf8).write(to: file)
        let work = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: file.path)
        ResearchSessionStore.saveProfiles([work], defaults: defaults)
        try ResearchSessionStore.setActiveProfileID(work.id, for: .tiktok, defaults: defaults)
        func resolve() -> ResolvedResearchSession { ResearchSessionStore.resolveSession(forPlatform: .tiktok, defaults: defaults) }
        let old = resolve()
        try Data("sessionid=new".utf8).write(to: file)
        typealias Health = FirecrawlLocalScraper.TikTokSessionHealth
        Health.expired.apply(to: old, defaults: defaults)
        let newer = resolve()
        try expect(newer.authHeader != nil, "Old file failure expired its replacement")
        let task = Task { @MainActor in Health.expired.apply(to: newer, defaults: defaults) }
        task.cancel()
        await task.value
        try expectEqual(resolve(), newer)
        Health.expired.apply(to: newer, defaults: defaults)
        Health.valid.apply(to: newer, defaults: defaults)
        try expect(resolve().needsSignIn, "A late success cleared a confirmed expiration")
        try Data("sessionid=rotated".utf8).write(to: file)
        try expect(!resolve().needsSignIn, "A replacement imported after expiration inherited the old file's failure")
        try Data("sessionid=new".utf8).write(to: file)
        try expect(resolve().needsSignIn, "Reinstalling the known expired credential should still require sign-in")
    }

    static func testTikTokLoginWallEvidence() async throws {
        let row = #"<script type="application/json">{"itemList":[{"id":"123456789012","author":{"uniqueId":"maker"},"video":{"duration":10},"stats":{"playCount":40,"diggCount":4},"createTime":100}]}</script>"#
        let empty = #"<script>const unused = "login-modal";</script><p>No results found</p>"#
        let wall = "<h1>Log in to TikTok</h1>"
        for (first, second, health, requests, ranks) in [
            (empty, empty, FirecrawlLocalScraper.TikTokSessionHealth.notApplicable, 2, 0),
            (wall, row, .expired, 1, -1),
            ("<p>Loading</p>", row, .notApplicable, 2, 1),
            (row, wall, .valid, 1, 1),
            (row + "<a href='/login'>Log in to TikTok</a>", wall, .valid, 1, 1),
        ] {
            let paths = RecordingBox<String>()
            let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: "tea", targetCount: 1,
                includeRelated: false, localBaseURL: "http://fixture.invalid", authHeader: "sessionid=fixture") { request in
                let payload = try JSONSerialization.jsonObject(with: try require(request.httpBody)) as? [String: Any]
                let target = try require((payload?["url"] as? String).flatMap(URL.init(string:)))
                await paths.append(target.path)
                let html = target.path == "/search/video" ? first : second
                let data = try JSONSerialization.data(withJSONObject: ["data": ["html": html]])
                return (data, makeHTTPResponse(url: try require(request.url)))
            }
            try expectEqual(outcome.sessionHealth, health)
            try expectEqual(await paths.snapshot().count, requests)
            try expectEqual((try? outcome.windowScrape.posts.count) ?? -1, ranks)
            if health == .expired {
                try expect(outcome.posts.isEmpty && !outcome.collectionSucceeded, "A wall published fallback evidence")
                do {
                    try outcome.requireSessionForResults()
                    throw TestFailure(description: "Discovery accepted the login wall as an empty collection")
                } catch let error as FirecrawlError {
                    try expect(error.localizedDescription.contains("sign-in"), "Expected sign-in recovery")
                }
            }
        }
        for (reported, expected) in [("https://www.tiktok.com/login", FirecrawlLocalScraper.TikTokSessionHealth.expired),
                                     ("https://www.tiktok.com/search?q=tea", .notApplicable)] {
            let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: "tea", targetCount: 1,
                includeRelated: false, localBaseURL: "http://fixture.invalid", authHeader: "sessionid=fixture") { request in
                let data = try JSONSerialization.data(withJSONObject: ["data": ["html": row, "metadata": ["url": reported]]])
                return (data, makeHTTPResponse(url: try require(request.url)))
            }
            try expectEqual(outcome.sessionHealth, expected)
            try expectEqual(outcome.posts.count, expected == .expired ? 0 : 1)
        }
    }

    static func testAssignmentLabelsUseMetadata() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let work = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: file.path)
        try expectEqual(work.assignmentLabel, "Work")
        for contents in ["theme=light", "sessionid=ready"] {
            try Data(contents.utf8).write(to: file)
            try expectEqual(work.assignmentLabel, "Work")
            try expectEqual(work.hasUsableCredentials(at: Date()), contents == "sessionid=ready")
        }
        try expectEqual(work.withExpired(true).assignmentLabel, "Work (Expired)")
    }

    static func testCookieFieldAdmission() throws {
        for platform in Platform.allCases {
            let host = platform == .tiktok ? "www.tiktok.com" : "www.youtube.com"
            let login = platform == .tiktok ? "sessionid" : "SID"
            let url = try require(URL(string: "https://" + host + "/"))
            func jar(_ field: String) -> String { "# Netscape HTTP Cookie File\r\n\(host)\tFALSE\t/\tTRUE\t0\t" + field + "\r\n" }
            for field in ["theme\tlight; \(login)=other", "\(login)=alias\tvalue", "\(login)\t", "\(login)\tvalue\u{0}"] {
                try expectEqual(ResearchCookies.authenticatedHeader(jar(field), for: url), nil)
                try expect(!ResearchCookies.usableForResearch(jar(field), platform: platform, at: Date()), "Malformed fields established sign-in")
            }
            try expectEqual(ResearchCookies.authenticatedHeader(jar("\(login)\tvalue=="), for: url), "\(login)=value==")
        }
    }

    static func testFollowerRequestLoginAdmission() async throws {
        let handle = CreatorHandle("bob")
        for (cookie, expected) in [(Optional("/search/video"), [String]()), ("/", ["sessionid=test; theme=light"]), (nil, ["public"])] {
            let jar = cookie.map { "www.tiktok.com\tFALSE\t\($0)\tTRUE\t0\tsessionid\ttest\nwww.tiktok.com\tFALSE\t/\tTRUE\t0\ttheme\tlight" }
            let sent = RecordingBox<String>()
            let counts = await YouTubeLocalScraper.fetchCreatorFollowers(platform: .tiktok, handles: [handle],
                localBaseURL: "http://fixture.invalid", authHeader: jar) { request in
                await sent.append(request.value(forHTTPHeaderField: "Cookie") ?? "public")
                let body = #"<script type="application/json">{"userInfo":{"user":{"uniqueId":"bob"},"stats":{"followerCount":42}}}</script>"#
                return (Data(body.utf8), makeHTTPResponse(url: try require(request.url)))
            }
            try expectEqual(await sent.snapshot(), expected)
            try expectEqual(counts[handle], expected.isEmpty ? nil : 42)
        }
    }
}
