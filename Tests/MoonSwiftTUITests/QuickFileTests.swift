// File: Tests/MoonSwiftTUITests/QuickFileTests.swift
// Location: MoonSwiftTUITests/
// Role: Quick-file mode (`mswift <file.lua>`) lists, loads, runs, lints and
//       reloads the file without a project, and writes no moonswift.toml
//       (issue #38, docs/user/cli.md).
// Upstream: QuickFileReducer.swift, Reducer.swift, AppDriver.swift

import CryptoKit
import Foundation
import MoonSwiftCore
import RatatuiKit
import Testing
import os

@testable import MoonSwiftTUI

@Suite("Quick-file mode (issue #38)")
struct QuickFileTests {

    private let script = SourceID(path: "script.lua")

    private func started(_ url: URL = URL(fileURLWithPath: "/work/script.lua")) -> (AppState, [Effect]) {
        reduce(AppState(launch: .quickFile(url)), .appStarted)
    }

    private func fragment(_ code: String) -> LuaSourceFragment {
        LuaSourceFragment(
            code: code,
            provenance: FragmentProvenance(
                file: URL(fileURLWithPath: "/work/script.lua"),
                jsonpath: nil,
                document: 0,
                byteRange: 0..<code.utf8.count,
                lineOffset: 0,
                contentHash: SHA256.hash(data: Data(code.utf8))))
    }

    private func loaded(_ code: String = "print(1)") -> AppState {
        reduce(started().0, .sourceLoaded(id: script, fragment: fragment(code))).0
    }

    private func isLoading(_ s: AppState) -> Bool {
        if case .loading = s.sources[script] { return true }
        return false
    }

    private func loadsSources(_ effects: [Effect]) -> Bool {
        effects.contains { if case .loadSources = $0 { true } else { false } }
    }

    // MARK: Reducer

    @Test("At startup the file is listed as loading, without a project")
    func startupListsFile() {
        let (s, effects) = started()
        #expect(s.navigatorOrder == [script])
        #expect(isLoading(s))
        #expect(s.project == .none)
        #expect(loadsSources(effects))
    }

    @Test("The loaded file is displayed without a key press")
    func loadedFileIsDisplayed() {
        #expect(loaded().selection == script)
    }

    @Test("r runs the file with the default run settings")
    func runs() {
        let (_, effects) = reduce(loaded(), .key(.char("r"), modifiers: []))
        let config = effects.compactMap { effect -> RunConfig? in
            if case .run(_, let config) = effect { config } else { nil }
        }
        #expect(config == [RunConfig()])
    }

    @Test("l lints the file")
    func lints() {
        var s = loaded()
        s.lintState = .idle
        let (_, effects) = reduce(s, .key(.char("l"), modifiers: []))
        #expect(effects.contains { if case .lint = $0 { true } else { false } })
    }

    @Test("<C-r> loads the file again and drops the findings of the old text")
    func reloads() {
        var s = loaded()
        s.lintState = .idle
        s =
            reduce(
                s,
                .lintFinished([
                    Diagnostic(severity: .warning, line: 1, message: "old finding", source: .luacheck)
                ])
            ).0
        #expect(!s.bottomPane.diagnostics.isEmpty)

        let (next, effects) = reduce(s, .key(.char("r"), modifiers: .ctrl))
        #expect(loadsSources(effects))
        #expect(!effects.contains { if case .reloadProject = $0 { true } else { false } })
        #expect(next.navigatorOrder == [script])
        #expect(isLoading(next))
        #expect(next.selection == script)
        #expect(next.bottomPane.diagnostics.isEmpty)
        #expect(next.codePane.gutterMarks.isEmpty)

        // The new text gets its syntax check, like at startup.
        let (_, after) = reduce(next, .sourceLoaded(id: script, fragment: fragment("print(2)")))
        #expect(after.contains { if case .syntaxPrePass = $0 { true } else { false } })
    }

    @Test("Resizing a pane saves nothing, because there is no project file")
    func resizeSavesNothing() {
        let (_, effects) = reduce(loaded(), .key(.char(">"), modifiers: []))
        #expect(!effects.contains { if case .persistSplitRatios = $0 { true } else { false } })
    }

    // MARK: Driver

    @Test("The driver loads the file, loads it again on <C-r>, and reports it missing")
    func driverLoadsAndReloads() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quick-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("script.lua")
        try "return 1".write(to: file, atomically: true, encoding: .utf8)

        let results = OSAllocatedUnfairLock<[String]>(initialState: [])
        let channel = EventChannel()
        let store = SourceStore(callback: { event in
            switch event {
            case .loaded(_, let fragment):
                results.withLock { $0.append(fragment.code) }
            case .failed(_, .missing):
                results.withLock { $0.append("missing") }
            default:
                results.withLock { $0.append("unexpected \(event)") }
            }
        })
        let pump = EventPump(source: ScriptedEventSource([]), channel: channel)
        let tick = TickSource(channel: channel)
        let driver = AppDriver(
            channel: channel, pump: pump, tickSource: tick,
            seed: AppState(launch: .quickFile(file)), sourceStore: store)
        Thread { _ = driver.run() }.start()

        func waitForResults(_ count: Int) {
            let deadline = Date(timeIntervalSinceNow: 30)
            while results.withLock({ $0.count }) < count, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        waitForResults(1)
        try "return 2".write(to: file, atomically: true, encoding: .utf8)
        channel.post(.key(.char("r"), modifiers: .ctrl))
        waitForResults(2)
        try FileManager.default.removeItem(at: file)
        channel.post(.key(.char("r"), modifiers: .ctrl))
        waitForResults(3)

        channel.post(.key(.char("q"), modifiers: []))
        Thread.sleep(forTimeInterval: 0.2)
        pump.stop()
        tick.stop()
        #expect(results.withLock { $0 } == ["return 1", "return 2", "missing"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test("A symlink is listed by its own name; load and save use its current target")
    func symlink() async throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory
            .appendingPathComponent("quick-link-\(UUID().uuidString)", isDirectory: true)
        let targets = dir.appendingPathComponent("targets", isDirectory: true)
        try files.createDirectory(at: targets, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        let elsewhere = dir.appendingPathComponent("elsewhere", isDirectory: true)
        try files.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try "return 'other'".write(
            to: elsewhere.appendingPathComponent("other.lua"), atomically: true, encoding: .utf8)
        for name in ["one", "two"] {
            try "return '\(name)'"
                .write(to: targets.appendingPathComponent("\(name).lua"), atomically: true, encoding: .utf8)
        }
        let link = dir.appendingPathComponent("link.lua")
        func point(to name: String) throws {
            try? files.removeItem(at: link)
            try files.createSymbolicLink(
                at: link, withDestinationURL: targets.appendingPathComponent("\(name).lua"))
        }

        let id = SourceID(path: "link.lua")
        let state = started(link).0
        #expect(state.navigatorOrder == [id])

        let (events, continuation) = AsyncStream.makeStream(of: SourceLoadEvent.self)
        let store = SourceStore(callback: { continuation.yield($0) })
        var arrived = events.makeAsyncIterator()
        func load() async throws -> LuaSourceFragment {
            store.loadQuickFile(at: link, as: id)
            guard case .loaded(id, let fragment) = await arrived.next() else {
                struct NotLoaded: Error {}
                throw NotLoaded()
            }
            return fragment
        }
        try point(to: "one")
        #expect(try await load().code == "return 'one'")
        try point(to: "two")
        let fragment = try await load()
        #expect(fragment.code == "return 'two'")
        #expect(fragment.provenance.displayName == "link.lua")

        let channel = EventChannel()
        let driver = AppDriver(
            channel: channel, pump: EventPump(source: ScriptedEventSource([]), channel: channel),
            tickSource: TickSource(channel: channel), seed: state, lintService: LintService(),
            sourceStore: store)
        // The symlink moves to another directory while the text is edited: the save
        // goes to the file that was loaded.
        try files.removeItem(at: link)
        try files.createSymbolicLink(
            at: link, withDestinationURL: elsewhere.appendingPathComponent("other.lua"))
        // Two saves of one nvim session, with the reload that follows a save between.
        var current = fragment
        for text in ["return 'first'", "return 'new'"] {
            driver.state.sources[id] = .loaded(current)
            driver.executeWriteBack(fragment: current, editedText: text, force: false)
            var posted: [AppEvent] = []
            for _ in 0..<3000 where posted.isEmpty {
                posted = channel.drainAll()
                try await Task.sleep(for: .milliseconds(20))
            }
            guard case .writeBackSucceeded(id)? = posted.first else {
                Issue.record("not saved: \(posted)")
                return
            }
            driver.executeLoadSource(id: id)
            guard case .loaded(id, let reloaded) = await arrived.next() else {
                Issue.record("not reloaded")
                return
            }
            #expect(reloaded.code == text)
            current = reloaded
        }
        #expect(
            try String(contentsOf: targets.appendingPathComponent("two.lua"), encoding: .utf8)
                == "return 'new'")
        #expect(try files.destinationOfSymbolicLink(atPath: link.path).hasSuffix("other.lua"))
        #expect(
            try String(contentsOf: elsewhere.appendingPathComponent("other.lua"), encoding: .utf8)
                == "return 'other'")
    }
}
