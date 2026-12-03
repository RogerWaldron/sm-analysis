import Foundation
import JavaScriptCore
import WebKit

extension CatalogTests {
    static func testEndedMediaClock() throws {
        for export in [false, true] {
            let js = try transportRuntime(export: export, media: true)
            for (command, time) in [
                ("p.play(); video.currentTime=3; video.ended=true; video.paused=true; advance(4000)", 3.0),
                ("advance(4500)", 3.5), ("p.seek(5); advance(5000)", 5),
                ("advance(6100)", 6), ("p.play(); advance(6200)", 0)
            ] {
                js.evaluateScript(command)
                try expect(js.exception == nil, js.exception?.toString() ?? command)
                try expectEqual(js.evaluateScript("state.time")?.toDouble(), time, command)
                try expectEqual(js.evaluateScript("state.playing")?.toBool(), time != 6)
            }
        }
    }

    static func testPlayerFailureOwnership() throws {
        for export in [false, true] {
            let js = try transportRuntime(export: export, media: true)
            js.evaluateScript("""
                const reject = [];
                video.play = function() {
                  this.paused = false;
                  return new Promise((resolve, fail) => reject.push(fail));
                };
                p.play(); p.seek(1); reject[0]();
                """)
            try expect(js.exception == nil, js.exception?.toString() ?? "Could not start player")
            try expectEqual(js.evaluateScript("state.playing && !state.failure && frames.size === 1")?.toBool(), true)
            js.evaluateScript("p.pause(); p.play(); reject[1]()")
            try expectEqual(js.evaluateScript("state.playing && !state.failure && frames.size === 1")?.toBool(), true)
            js.evaluateScript("reject[2]()")
            try expectEqual(js.evaluateScript("!!state.failure && !state.playing && video.paused && frames.size === 0")?.toBool(), true)
            js.evaluateScript("p.play(); advance(1500)")
            try expectEqual(js.evaluateScript("state.time")?.toDouble(), 1)
            try expectEqual(js.evaluateScript("frames.size")?.toInt32(), 0)
        }
    }

    @MainActor static func testSubtitleSurfaces() async throws {
        for style in TeaserVisualStyle.allCases {
            var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "", style: style)
            board.beats = TeaserBeatKind.allCases.enumerated().map { i, kind in
                .make(id: "beat-\(i)", kind: kind, start: Double(i), duration: 1,
                      headline: "Tea", keyword: "Brew", subtitle: "Steep")
            }
            let bundle = HyperframesHTMLCompiler.compile(board, exportVideoRelativeSrc: "source.mp4")
            for (html, video) in [(bundle.previewHTML, false), (bundle.exportHTML, true)] {
                let view = try await loadPlayerHTML(html)
                let colors = try await view.evaluateJavaScript("""
                    ['.hf-hook .hf-sub', '.hf-keyword-card .hf-sub', '.hf-point-sub', '.hf-cta-card .hf-sub']
                        .map(selector => getComputedStyle(document.querySelector(selector)).color)
                    """) as? [String]
                let card = style == .obsidianKinetic ? "rgb(248, 250, 252)"
                    : style == .studioClean ? "rgb(15, 23, 42)" : "rgb(18, 18, 20)"
                let hook = style == .obsidianKinetic ? "rgba(226, 232, 240, 0.84)"
                    : video ? "rgba(255, 255, 255, 0.88)"
                    : style == .studioClean ? "rgb(71, 85, 105)" : "rgb(69, 69, 77)"
                try expectEqual(colors, [hook, card, card, style == .obsidianKinetic ? card : "rgb(255, 255, 255)"])
            }
        }
    }

    @MainActor static func testPreviewFailureRecovery() async throws {
        let controller = HyperframesStageController()
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(controller, name: "hfPlayer")
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), configuration: config)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.navigationDelegate = controller
        defer { controller.detach(view) }
        func wait(line: UInt = #line, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try expect(condition(), "Preview did not settle, failure \(controller.failure ?? "none")", line: line)
        }
        var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "6s")
        let broken = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
        try "<html></html>".write(to: broken.htmlURL, atomically: true, encoding: .utf8)
        controller.load(in: view, preview: broken, duration: 6)
        try await wait { controller.failure != nil }
        try expect(!controller.isReady, "Missing player admitted transport")

        let badMovie = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: badMovie) }
        try Data("invalid movie".utf8).write(to: badMovie)
        board.sourceVideoPath = badMovie.path
        controller.load(in: view, preview: try VideoCreatorWorkspaceIO.stagePreview(storyboard: board), duration: 6)
        try await wait { controller.isReady || controller.failure != nil }
        if controller.isReady { controller.togglePlay() }
        try await wait { controller.failure?.contains("attached video") == true }
        try expect(!controller.isPlaying && !controller.isReady, "Media failure left transport active")

        board.sourceVideoPath = nil
        controller.load(in: view, preview: try VideoCreatorWorkspaceIO.stagePreview(storyboard: board), duration: 6)
        try await wait { controller.isReady }
        controller.seek(to: 2)
        controller.webViewWebContentProcessDidTerminate(WKWebView())
        try expect(controller.isReady, "Unrelated process loss retired the current document")
        controller.webViewWebContentProcessDidTerminate(view)
        try expect(controller.failure != nil && !controller.isReady && !controller.isPlaying, "Process loss left a live player")
        _ = try await view.evaluateJavaScript("hfPlayer.seek(5); true")
        controller.load(in: view, preview: try VideoCreatorWorkspaceIO.stagePreview(storyboard: board),
                        duration: 6, preservePlayhead: true)
        try await wait { controller.isReady }
        try expectEqual(controller.failure, nil)
        try expectEqual(controller.currentTime, 2)

        board.sourceVideoPath = URL(fileURLWithPath: "fixtures/role-study.mp4").path
        controller.load(in: view, preview: try VideoCreatorWorkspaceIO.stagePreview(storyboard: board), duration: 6)
        try await wait { controller.isReady }
        controller.toggleMute()
        controller.togglePlay()
        let deadline = ContinuousClock.now + .seconds(10)
        var played = false
        while !played && controller.failure == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            played = try await view.evaluateJavaScript("document.querySelector('video').played.length > 0") as? Bool == true
        }
        try expect(played, controller.failure ?? "The media itself must play, independently of the overlay clock")
        controller.pause()
    }

    @MainActor static func testPreviewPreparation() async throws {
        let source = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: source) }
        try Data([1]).write(to: source)
        var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "", sourceVideoPath: source.path)
        let stager = VideoCreatorWorkspaceIO.PreviewStager()
        let first = try await stager.stage(board)
        board.beats[0].subtitle = "Edited"
        let second = try await stager.stage(board)
        let original = first.readAccessURL.appending(path: "source.mp4")
        let reused = second.readAccessURL.appending(path: "source.mp4")
        let files = FileManager.default
        try expectEqual(try files.attributesOfItem(atPath: original.path)[.systemFileNumber] as? UInt64,
                        try require(files.attributesOfItem(atPath: reused.path)[.systemFileNumber] as? UInt64))
        try Data([2, 3]).write(to: source)
        let latest = try await stager.stage(board)
        try expectEqual(try Data(contentsOf: original), Data([1]))
        try expectEqual(try Data(contentsOf: latest.readAccessURL.appending(path: "source.mp4")), Data([2, 3]))

        let coordinator = VideoCreatorCoordinator()
        for fail in [true, false] {
            let gate = AsyncGate()
            let stale = coordinator.preparePreview {
                try? await gate.signalStartedAndWait()
                if fail { throw CocoaError(.fileReadUnknown) }
                return first
            }
            await gate.waitUntilStarted()
            try expect(coordinator.isPreparingPreview && coordinator.preview == nil, "Exposed old copy during preparation")
            await coordinator.preparePreview { latest }.value
            await stale.value
            try expect(coordinator.preview === latest && coordinator.previewFailure == nil, "Late preparation replaced the current result")
        }
        let gate = AsyncGate()
        let leaving = coordinator.preparePreview { try? await gate.signalStartedAndWait(); return second }
        await gate.waitUntilStarted()
        coordinator.finishEditing()
        await leaving.value
        try expect(!coordinator.isPreparingPreview && coordinator.preview == nil, "Departure admitted a pending preview")
    }

    static func testPreviewFileOwnership() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let a = root.appending(path: "a.mp4"), b = root.appending(path: "b.mp4")
        try Data([1]).write(to: a)
        try Data([2]).write(to: b)
        var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "", sourceVideoPath: a.path)
        let first = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
        defer { withExtendedLifetime(first) {} }
        board.sourceVideoPath = b.path
        board.beats[0].subtitle = "Second edit"
        func checkOverlap() throws -> URL {
            let next = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
            defer { withExtendedLifetime(next) {} }
            for (stage, byte) in [(first, UInt8(1)), (next, UInt8(2))] {
                let html = try String(contentsOf: stage.htmlURL, encoding: .utf8)
                try expectEqual(html.contains("Second edit"), byte == 2)
                try expectEqual(try Data(contentsOf: stage.readAccessURL.appending(path: "source.mp4")), Data([byte]))
            }
            return next.readAccessURL
        }
        let retired = try checkOverlap()
        try expect(!fm.fileExists(atPath: retired.path), "Released preview still on disk")
        try expect(fm.fileExists(atPath: first.htmlURL.path), "Sibling retirement removed the active preview")

        final class FailedCopy: FileManager, @unchecked Sendable {
            var attempted: URL?
            override func copyItem(at url: URL, to destURL: URL) throws {
                attempted = destURL.deletingLastPathComponent()
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let failure = FailedCopy()
        do {
            _ = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board, fileManager: failure)
            throw TestFailure(description: "Published a preview without its movie")
        } catch CocoaError.fileWriteUnknown {}
        let abandoned = try require(failure.attempted)
        try expect(!fm.fileExists(atPath: abandoned.path), "Failed stage left a directory")
        try expectEqual(try Data(contentsOf: b), Data([2]))
    }

    static func testRenderSnapshotIdentity() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let runner = root.appending(path: "renderer")
        let marker = root.appending(path: "ran")
        var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "")
        board.title = "Tea"
        board.beats[0].subtitle = "Café"
        var other = board
        other.beats[0].subtitle = "Cafe\u{301}"
        let dir = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
        let manifest = dir.appending(path: "storyboard.json")
        let movie = dir.appending(path: "tea.mp4")
        let fixture = URL(fileURLWithPath: "fixtures/role-study.mp4")
        try fm.copyItem(at: fixture, to: root.appending(path: "fixture.mp4"))
        try writeRenderer("touch ../ran\ncp ../fixture.mp4 \"$5\"", to: runner)
        func reject(_ project: VideoCreatorWorkspaceIO.RenderProject, _ submitted: HyperframesStoryboard) async throws {
            do {
                _ = try await VideoCreatorWorkspaceIO.renderMP4(project: project, storyboard: submitted, npxURL: runner)
                throw TestFailure(description: "Rendered a different project")
            } catch let error as NSError where error.domain == "VideoCreator" && error.code == 2 {}
            try expect(!fm.fileExists(atPath: movie.path), "Superseded movie was published")
        }
        for (saved, submitted) in [(board, other), (other, board)] {
            try JSONEncoder().encode(saved).write(to: manifest)
            try await reject(.init(dir), submitted)
        }
        let pinned = try VideoCreatorWorkspaceIO.RenderProject(dir)
        try expectEqual(try VideoCreatorWorkspaceIO.exportProject(storyboard: other, to: root), dir)
        try await reject(pinned, other)
        try expect(!fm.fileExists(atPath: marker.path), "Renderer launched for a mismatched snapshot")

        try JSONEncoder().encode(board).write(to: root.appending(path: "changed.json"))
        try writeRenderer("touch ../ran\ncp ../fixture.mp4 \"$5\"\ncp ../changed.json storyboard.json", to: runner)
        try await reject(.init(dir), other)
        try expect(fm.fileExists(atPath: marker.path), "Did not reach in-place edit during render")

        let legacy = JSONEncoder()
        legacy.outputFormatting = [.prettyPrinted]
        try legacy.encode(board).write(to: manifest)
        try writeRenderer("cp ../fixture.mp4 \"$5\"", to: runner)
        let result = try await VideoCreatorWorkspaceIO.renderMP4(projectDir: dir, storyboard: board, npxURL: runner)
        try expectEqual(try Data(contentsOf: result), try Data(contentsOf: fixture))
    }
}
