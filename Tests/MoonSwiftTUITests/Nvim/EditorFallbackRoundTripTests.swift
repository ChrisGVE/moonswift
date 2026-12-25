// File: Tests/MoonSwiftTUITests/Nvim/EditorFallbackRoundTripTests.swift
// Location: Tests/MoonSwiftTUITests/Nvim/
// Role: End-to-end test of the $EDITOR fallback reopen loop
//       (spawnEditorFallbackAndWait) — the 4a acceptance round-trip: a syntax
//       error triggers a reopen with the normative comment block injected, and
//       the user's edits are preserved across the reopen (block prepended, not
//       substituted). Drives the real production loop through the injectable
//       editor-runner seam, so no $EDITOR binary or TTY is required.
//       (REQUIREMENTS §F8 acceptance 4a, ARCHITECTURE §10.3e; P4 audit gap #5.)
//       The write-back outcome itself is covered by WriteBackIntegrationTests.

import CryptoKit
import Foundation
import MoonSwiftCore
import RatatuiKit
import Testing

@testable import MoonSwiftTUI

// MARK: - Helpers

/// A stand-in for the editor step: at each "open" it records the file content it
/// is handed (what the loop wrote/injected), then writes the next scripted
/// payload to simulate the user editing the buffer.
///
/// `@unchecked Sendable` is sound here because the instance is touched only on
/// the single thread that calls `spawnEditorFallbackAndWait` (the loop invokes
/// `runEditor` synchronously, never across a task boundary). Reference semantics
/// are required so the test can read `observedContents` after the call returns.
private final class FakeEditorRunner: @unchecked Sendable {
    private(set) var observedContents: [String] = []
    private var writes: [String]
    init(writes: [String]) { self.writes = writes }

    func run(_ url: URL) -> Bool {
        observedContents.append((try? String(contentsOf: url, encoding: .utf8)) ?? "")
        if !writes.isEmpty {
            let next = writes.removeFirst()
            try? next.write(to: url, atomically: true, encoding: .utf8)
        }
        return true
    }
}

/// The 1-based line of `text` that holds `BROKEN`, as Lua would count it.
private func lineOfBroken(in text: String) -> Int? {
    text.components(separatedBy: "\n").firstIndex { $0.contains("BROKEN") }.map { $0 + 1 }
}

private func projectState(root: URL) -> AppState {
    var s = AppState()
    s.launch = .project(root)
    s.project = .loaded(ProjectFile(luaVersion: "5.4"), diagnostics: [])
    return s
}

private func makeDriver(seed: AppState, lint: MockLintService) -> AppDriver {
    let channel = EventChannel()
    let pump = EventPump(source: ScriptedEventSource([]), channel: channel)
    let tick = TickSource(channel: channel)
    return AppDriver(
        channel: channel,
        pump: pump,
        tickSource: tick,
        suspender: RecordingTerminalSuspender(),
        seed: seed,
        lintService: lint
    )
}

// MARK: - Suite

@Suite("EditorFallback — 4a reopen round-trip")
struct EditorFallbackRoundTripTests {

    @Test("a syntax error reopens the editor with the comment block prepended to the preserved edit")
    func reopenInjectsCommentAndPreservesEdit() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fallback-roundtrip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("script.lua")
        try "return 1\n".write(to: fileURL, atomically: true, encoding: .utf8)

        // Whole-.lua fragment: the loop edits the source file directly.
        let provenance = FragmentProvenance(
            file: fileURL, jsonpath: nil, document: 0,
            byteRange: 0..<8, lineOffset: 0,
            contentHash: SHA256.hash(data: Data("return 1\n".utf8)))
        let fragment = LuaSourceFragment(code: "return 1\n", provenance: provenance)

        // The user introduces a broken edit, then fixes it on the reopen.
        let broken = "this is BROKEN lua (((\n"
        let fixed = "return 42\n"
        let fake = FakeEditorRunner(writes: [broken, fixed])

        // Content-aware pre-pass: broken code → diagnostic, fixed code → clean.
        let lint = MockLintService(prePass: { frag in
            frag.code.contains("BROKEN")
                ? Diagnostic(severity: .error, line: 1, message: "syntax error", source: .syntaxPrePass)
                : nil
        })

        let driver = makeDriver(seed: projectState(root: root), lint: lint)
        driver.spawnEditorFallbackAndWait(fragment: fragment, runEditor: { fake.run($0) })

        // The loop reopened exactly once after the error (open #1 = broken edit,
        // open #2 = after comment injection; the fixed edit ends the loop).
        #expect(fake.observedContents.count == 2)

        // On the reopen, the file the user saw carried the normative comment block
        // prepended to their broken edit — the edit is preserved, not replaced.
        let reopened = try #require(fake.observedContents.last)
        #expect(reopened.hasPrefix("-- SYNTAX ERROR: syntax error (line 1)"))
        #expect(reopened.contains("Delete this block to force-accept."))
        #expect(reopened.contains("this is BROKEN lua ((("))

        _ = fixed  // the fixed payload ends the loop; write-back covered elsewhere
    }

    @Test("a clean first edit ends the loop with no reopen")
    func cleanEditNoReopen() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fallback-clean-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("script.lua")
        try "return 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let provenance = FragmentProvenance(
            file: fileURL, jsonpath: nil, document: 0,
            byteRange: 0..<8, lineOffset: 0,
            contentHash: SHA256.hash(data: Data("return 1\n".utf8)))
        let fragment = LuaSourceFragment(code: "return 1\n", provenance: provenance)

        let fake = FakeEditorRunner(writes: ["return 7\n"])
        let lint = MockLintService(prePass: { _ in nil })  // always clean

        let driver = makeDriver(seed: projectState(root: root), lint: lint)
        driver.spawnEditorFallbackAndWait(fragment: fragment, runEditor: { fake.run($0) })

        // No syntax error → the editor opened once and the loop exited.
        #expect(fake.observedContents.count == 1)
    }

    @Test("a clean edit drives the seam through to a writeBackSucceeded event")
    func roundTripReachesWriteBackSuccess() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fallback-success-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("script.lua")
        try "return 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let fixed = "return 42\n"
        // Whole-.lua fragment, loaded before the edit: the hash is the one of the
        // original bytes, as in the app. The editor's own save changes it, and
        // that must not be reported as an external change (#44).
        let provenance = FragmentProvenance(
            file: fileURL, jsonpath: nil, document: 0,
            byteRange: 0..<8, lineOffset: 0,
            contentHash: SHA256.hash(data: Data("return 1\n".utf8)))
        let fragment = LuaSourceFragment(code: "return 1\n", provenance: provenance)

        let fake = FakeEditorRunner(writes: [fixed])
        let lint = MockLintService(prePass: { _ in nil })

        let channel = EventChannel()
        let pump = EventPump(source: ScriptedEventSource([]), channel: channel)
        let tick = TickSource(channel: channel)
        let driver = AppDriver(
            channel: channel, pump: pump, tickSource: tick,
            suspender: RecordingTerminalSuspender(),
            seed: projectState(root: root), lintService: lint)

        driver.spawnEditorFallbackAndWait(fragment: fragment, runEditor: { fake.run($0) })

        // The first write-back event decides: a conflict here is the defect.
        let event = await waitForEvent(in: channel) {
            switch $0 {
            case .writeBackSucceeded, .conflictDetected, .writeBackFailed: return true
            default: return false
            }
        }
        guard case .writeBackSucceeded = event else {
            Issue.record("expected writeBackSucceeded, got \(String(describing: event))")
            return
        }
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == fixed)
    }

    @Test("a structured field still reports a change made while the editor was open")
    func structuredFieldKeepsConflictCheck() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fallback-conflict-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("c.json")
        let loaded = #"{"s": "return 1"}"#
        let external = #"{"s": "return 3"}"#
        try loaded.write(to: fileURL, atomically: true, encoding: .utf8)
        let provenance = FragmentProvenance(
            file: fileURL, jsonpath: "$.s", document: 0,
            byteRange: 6..<16, lineOffset: 0,
            contentHash: SHA256.hash(data: Data(loaded.utf8)))
        let fragment = LuaSourceFragment(code: "return 1", provenance: provenance)

        let channel = EventChannel()
        let driver = AppDriver(
            channel: channel,
            pump: EventPump(source: ScriptedEventSource([]), channel: channel),
            tickSource: TickSource(channel: channel),
            suspender: RecordingTerminalSuspender(),
            seed: projectState(root: root), lintService: MockLintService(prePass: { _ in nil }))

        driver.spawnEditorFallbackAndWait(
            fragment: fragment,
            runEditor: { url in
                try? "return 2".write(to: url, atomically: true, encoding: .utf8)
                try? external.write(to: fileURL, atomically: true, encoding: .utf8)
                return true
            })

        let event = await waitForEvent(in: channel) {
            switch $0 {
            case .writeBackSucceeded, .conflictDetected, .writeBackFailed: return true
            default: return false
            }
        }
        guard case .conflictDetected = event else {
            Issue.record("expected conflictDetected, got \(String(describing: event))")
            return
        }
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == external)
    }

    @Test("a file with a syntax error stays untouched when no editor can be opened")
    func noEditorLeavesFileUntouched() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fallback-noeditor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("script.lua")
        let source = "this is BROKEN lua (((\n"
        try source.write(to: fileURL, atomically: true, encoding: .utf8)
        let provenance = FragmentProvenance(
            file: fileURL, jsonpath: nil, document: 0,
            byteRange: 0..<source.utf8.count, lineOffset: 0,
            contentHash: SHA256.hash(data: Data(source.utf8)))
        let fragment = LuaSourceFragment(code: source, provenance: provenance)
        let lint = MockLintService(prePass: { _ in
            Diagnostic(severity: .error, line: 1, message: "syntax error", source: .syntaxPrePass)
        })

        var opens = 0
        let driver = makeDriver(seed: projectState(root: root), lint: lint)
        driver.spawnEditorFallbackAndWait(
            fragment: fragment,
            runEditor: { _ in
                opens += 1
                return false
            })

        #expect(opens == 1)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == source)
    }

    /// Run the fallback on `script.lua` or on `$.s` of `c.json`, with a pre-pass
    /// that rejects any text containing `BROKEN`. `edits` maps the text the
    /// editor shows to the text it saves, one entry per opening.
    private func roundTrip(
        json: Bool, content given: String? = nil, edits: [(String) -> String], timeout: Double = 3
    ) async throws -> (shown: [String], event: AppEvent?, file: String) {
        let root = try WriteBackFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent(json ? "c.json" : "script.lua")
        let content = given ?? (json ? #"{"s": "return 1"}"# : "return 1\n")
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
        let provenance =
            json
            ? try WriteBackFixtures.structuredProvenance(fileURL: fileURL, jsonpath: "$.s", format: .json)
            : try WriteBackFixtures.luaProvenance(fileURL: fileURL)
        let channel = EventChannel()
        let driver = AppDriver(
            channel: channel,
            pump: EventPump(source: ScriptedEventSource([]), channel: channel),
            tickSource: TickSource(channel: channel),
            suspender: RecordingTerminalSuspender(),
            seed: projectState(root: root),
            lintService: MockLintService(prePass: { frag in
                lineOfBroken(in: frag.code).map {
                    Diagnostic(severity: .error, line: $0, message: "bad", source: .syntaxPrePass)
                }
            }))
        var shown: [String] = []
        driver.spawnEditorFallbackAndWait(
            fragment: LuaSourceFragment(code: "return 1", provenance: provenance),
            runEditor: { url in
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                shown.append(text)
                guard shown.count <= edits.count else { return false }
                try? edits[shown.count - 1](text).write(to: url, atomically: true, encoding: .utf8)
                return true
            })
        let event = await waitForEvent(in: channel, timeoutSeconds: timeout) {
            switch $0 {
            case .writeBackSucceeded, .conflictDetected, .writeBackFailed, .writeBackBlocked: return true
            default: return false
            }
        }
        return (shown, event, try String(contentsOf: fileURL, encoding: .utf8))
    }

    @Test("deleting the comment block force-accepts the text", arguments: [false, true])
    func deletedBlockForceAccepts(json: Bool) async throws {
        let result = try await roundTrip(json: json, edits: [{ _ in "BROKEN" }, { _ in "BROKEN" }])
        #expect(result.shown.count == 2)
        guard case .writeBackSucceeded = result.event else {
            Issue.record("expected writeBackSucceeded, got \(String(describing: result.event))")
            return
        }
        #expect(result.file == (json ? #"{"s": "BROKEN"}"# : "BROKEN"))
    }

    @Test("a kept comment block is not saved with the fixed text", arguments: [false, true])
    func keptBlockIsRemoved(json: Bool) async throws {
        let result = try await roundTrip(
            json: json,
            edits: [{ _ in "BROKEN" }, { $0.replacingOccurrences(of: "BROKEN", with: "-- mine\nreturn 2") }])
        guard case .writeBackSucceeded = result.event else {
            Issue.record("expected writeBackSucceeded, got \(String(describing: result.event))")
            return
        }
        #expect(result.file == (json ? #"{"s": "-- mine\nreturn 2"}"# : "-- mine\nreturn 2"))
    }

    @Test("the comment block names the line as the editor shows it", arguments: [false, true])
    func lineNumberCountsTheBlock(json: Bool) async throws {
        let result = try await roundTrip(json: json, edits: [{ _ in "a = 1\nBROKEN\n" }], timeout: 0.1)
        let shown = try #require(result.shown.last)
        #expect(lineOfBroken(in: shown) == 4)
        #expect(shown.hasPrefix("-- SYNTAX ERROR: bad (line 4)\n"))
    }

    @Test("line numbers inside Lua's own message count the block too")
    func lineNumberInsideMessage() async throws {
        let root = try WriteBackFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("script.lua")
        try "return 1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let driver = AppDriver(
            channel: EventChannel(),
            pump: EventPump(source: ScriptedEventSource([]), channel: EventChannel()),
            tickSource: TickSource(channel: EventChannel()),
            suspender: RecordingTerminalSuspender(),
            seed: projectState(root: root), lintService: LintService())
        var shown = ""
        var opens = 0
        driver.spawnEditorFallbackAndWait(
            fragment: LuaSourceFragment(
                code: "return 1\n", provenance: try WriteBackFixtures.luaProvenance(fileURL: fileURL)),
            runEditor: { url in
                shown = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                opens += 1
                guard opens == 1 else { return false }
                try? "if x then\n  y()\n".write(to: url, atomically: true, encoding: .utf8)
                return true
            })
        #expect(shown.contains("(to close 'if' at line 3)"), "\(shown)")
    }

    @Test("an old block in the source does not make a kept block accept the error")
    func oldBlockRemovedNewKept() async throws {
        let old = AppDriver.syntaxErrorCommentBlock(
            Diagnostic(severity: .error, line: 1, message: "bad", source: .syntaxPrePass))
        let result = try await roundTrip(
            json: false, content: old + "BROKEN\n",
            edits: [{ $0 + "-- x\n" }, { $0.replacingOccurrences(of: old, with: "") }], timeout: 0.1)
        // Not accepted: the editor opens a third time, on a text with one block.
        #expect(result.shown.count == 3)
        #expect(result.shown.last?.components(separatedBy: "-- SYNTAX ERROR").count == 2)
        #expect(result.file == "BROKEN\n-- x\n")
    }

    @Test("a second failed attempt shows one comment block, not two")
    func blocksDoNotPileUp() async throws {
        let result = try await roundTrip(
            json: false, edits: [{ _ in "BROKEN" }, { $0 + " still" }, { _ in "return 3" }])
        #expect(result.shown.count == 3)
        #expect(result.shown.last?.components(separatedBy: "-- SYNTAX ERROR").count == 2)
    }

    @Test("saving nothing cancels the edit instead of reopening for ever")
    func unchangedCancels() async throws {
        let first = try await roundTrip(json: false, content: "BROKEN\n", edits: Array(repeating: { $0 }, count: 5))
        #expect(first.shown.count == 1)
        #expect(first.file == "BROKEN\n")
        let second = try await roundTrip(json: false, edits: [{ _ in "BROKEN\n" }] + Array(repeating: { $0 }, count: 5))
        // The saved text comes back once; closing that again gives up.
        #expect(second.shown.count == 3)
        #expect(second.file == "BROKEN\n")
    }

    @Test("the comment block is taken out when the editor cannot be opened again")
    func editorGoneAfterAnnotation() async throws {
        let result = try await roundTrip(json: false, edits: [{ _ in "BROKEN\n" }], timeout: 0.1)
        #expect(result.shown.count == 2)
        #expect(result.file == "BROKEN\n")
    }

    @Test("CRLF line ends stay, and do not hide the comment block")
    func crlf() async throws {
        let broken = "BROKEN\r\nend\r\n"
        let result = try await roundTrip(
            json: false,
            edits: [{ _ in broken }, { $0.replacingOccurrences(of: "BROKEN", with: "do") }])
        #expect(result.shown.last?.utf8.filter { $0 == 0x0A }.count == 4)
        #expect(result.shown.last?.utf8.filter { $0 == 0x0D }.count == 4)
        #expect(result.file == "do\r\nend\r\n")
    }

    @Test("the final newline of an editor does not enter a value that had none")
    func fieldKeepsNoNewline() async throws {
        let result = try await roundTrip(json: true, edits: [{ _ in "return 5\n" }])
        #expect(result.file == #"{"s": "return 5"}"#)
    }

    @Test("a message over several lines gives a two-line block and removes no source line")
    func multiLineMessage() throws {
        let block = AppDriver.syntaxErrorCommentBlock(
            Diagnostic(
                severity: .error, line: 9, message: "'}' expected near '[[usage:\nend\r\nbye]]'",
                source: .syntaxPrePass))
        #expect(block.split(separator: "\n").count == 2)
        #expect(block.hasPrefix("-- SYNTAX ERROR: '}' expected near '[[usage: end bye]]' (line 9)\n"))
    }

    /// `removingBlock` on text, with `opened` as the text under `block`.
    private func cut(_ saved: String, block: String, opened: String) -> String? {
        AppDriver.removingBlock(block, from: Data(saved.utf8), opened: Data(opened.utf8))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    @Test("the comment block is found in any state, and nothing else is cut")
    func removingBlock() throws {
        let block = AppDriver.syntaxErrorCommentBlock(
            Diagnostic(severity: .error, line: 9, message: "bad", source: .syntaxPrePass))
        let lines = block.split(separator: "\n").map(String.init)
        let source = "f()\nend\n"
        #expect(cut(block + source, block: block, opened: source) == source)
        #expect(cut(source, block: block, opened: source) == nil)
        let crlf = (block + source).split(separator: "\n").map { $0 + "\r\n" }.joined()
        #expect(cut(crlf, block: block, opened: source) == "f()\r\nend\r\n")
        // One line left, a line between them, text typed into them.
        #expect(cut(lines[1] + "\n" + source, block: block, opened: source) == source)
        #expect(cut(lines[0] + "\n\n" + lines[1] + "\n" + source, block: block, opened: source) == "\n" + source)
        #expect(cut(lines[0].dropLast() + " why?\n" + lines[1] + "\n" + source, block: block, opened: source) == source)
        #expect(cut("local a = 1" + block + source, block: block, opened: source) == "local a = 1\n" + source)
        #expect(cut("local a = 1" + crlf, block: block, opened: source) == "local a = 1\r\nf()\r\nend\r\n")
        // The same words in the source stay, with the block and without it.
        let own = source + block
        #expect(cut(block + own, block: block, opened: own) == own)
        #expect(cut(own, block: block, opened: own) == nil)
        // Text behind a complete line may be code that was joined onto it.
        #expect(cut(lines[0] + "\n" + lines[1] + source, block: block, opened: source) == source)
        #expect(cut(lines[0] + source, block: block, opened: source) == source)
        let noted = lines[0] + " why?\n" + lines[1] + "\n" + source
        #expect(cut(noted, block: block, opened: source) == " why?\n" + source)
        #expect(cut(lines[0] + " " + lines[1] + " " + source, block: block, opened: source) == " " + source)
        #expect(cut(lines[0] + " \n" + lines[1] + "\t\n" + source, block: block, opened: source) == source)
    }

    @Test("a kept block counts as kept when an older block was deleted from the source")
    func removingBlockWithOldOne() throws {
        func block(_ line: Int) -> String {
            AppDriver.syntaxErrorCommentBlock(
                Diagnostic(severity: .error, line: line, message: "bad", source: .syntaxPrePass))
        }
        let source = "f()\nend\n"
        let opened = block(2) + source
        #expect(cut(block(6) + source, block: block(6), opened: opened) == source)
        #expect(cut(block(6) + opened, block: block(6), opened: opened) == opened)
        #expect(cut(opened, block: block(6), opened: opened) == nil)
        #expect(cut(source, block: block(6), opened: opened) == nil)
        // The instruction line is the same in both blocks: the one under the kept
        // message goes, also with code joined onto it.
        #expect(cut(block(6).dropLast() + source, block: block(6), opened: opened) == source)
    }

    @Test(
        "only the line end that the editor added is dropped",
        arguments: [
            ("a\r\nb\r\n", "a\r\nb", "a\r\nb"), ("a\n", "a", "a"), ("a\n", "a\n", "a\n"),
            ("a\r\n", "a\r\n", "a\r\n"), ("a", "a", "a"), ("a\n\n", "a", "a\n"), ("a\r\n", "a\r", "a\r"),
        ])
    func addedNewline(saved: String, loaded: String, expected: String) {
        let result = AppDriver.droppingAddedNewline(from: saved, loaded: loaded)
        #expect(Array(result.utf8) == Array(expected.utf8))
    }
}
