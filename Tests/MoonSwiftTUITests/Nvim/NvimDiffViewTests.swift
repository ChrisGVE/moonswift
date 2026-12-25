// File: Tests/MoonSwiftTUITests/Nvim/NvimDiffViewTests.swift
// Location: Tests/MoonSwiftTUITests/Nvim/
// Role: TDD reducer sequence tests for Inc-9 — diff-view state transitions and
//       syntax pre-pass failure routing at the coordinator + reducer levels.
//       (ARCHITECTURE.md §10.8 Inc-9, §10.4.10, ux-spec §7.3, §7.4)
//
// Coverage:
//   1. DiffViewState off-thread construction (.building → .ready) at the
//      reducer level via AppEvent.diffViewReady.
//   2. diffView [c] cancel with no pending modal falls back to the code pane.
//   3. diffView j/k scrolling increments/decrements scrollOffset on .ready state.
//   4. Keys in .diffView(.building) are absorbed (no state change).
//   5. Syntax pre-pass failure in WriteBackCoordinator returns .syntaxPrePassBlocked
//      carrying the full Diagnostic (CR-006; integration with MockLintService seam).
//   6. writeBackBlocked event reducer path: transient text contains the message
//      and line number from the diagnostic (exact "Syntax error: <msg> (line N)").
//   7. DiffViewState equality — scrollOffset changes produce a new value.
//
// Relationships:
//   → Reducer.swift (Inc-9): reduceDiffViewKey, AppEvent.diffViewReady arm
//   → AppState.swift (Inc-9): DiffViewState, DiffViewPhase
//   → WriteBackCoordinator.swift: syntaxPrePass path (MockLintService seam)
//   → WriteBackTestSupport.swift: MockLintService, WriteBackFixtures

import CryptoKit
import Foundation
import MoonSwiftCore
import RatatuiKit
import Testing

@testable import MoonSwiftTUI

// MARK: - Private helpers

/// Apply one event and return (state, effects).
private func dvApply(_ state: AppState, _ event: AppEvent) -> (AppState, [Effect]) {
    reduce(state, event)
}

/// Build a minimal AppState with focus on `.diffView(phase)`.
private func makeDiffViewState(phase: DiffViewPhase) -> AppState {
    AppState(
        focus: .diffView(phase),
        terminalSize: TerminalSize(cols: 120, rows: 40)
    )
}

/// Build a ready DiffViewState for tests.
private func makeReadyDiffState(
    leftLines: [String] = ["old line 1", "old line 2"],
    rightLines: [String] = ["new line 1", "new line 2"],
    scrollOffset: Int = 0
) -> DiffViewState {
    DiffViewState(
        leftTitle: "On disk — test.lua",
        rightTitle: "Edited",
        leftLines: leftLines,
        rightLines: rightLines,
        scrollOffset: scrollOffset
    )
}

// MARK: - Suite: DiffView state transitions

@Suite("NvimDiffView — state transitions")
struct DiffViewStateTransitionTests {

    @Test("diffViewReady from .building transitions to .ready(state)")
    func diffViewReadyTransitionFromBuilding() {
        let s = makeDiffViewState(phase: .building)
        let diffState = makeReadyDiffState()
        let (next, effects) = dvApply(s, .diffViewReady(diffState))

        if case .diffView(.ready(let state)) = next.focus {
            #expect(state == diffState)
        } else {
            Issue.record("Expected .diffView(.ready), got \(next.focus)")
        }
        #expect(effects.isEmpty)
    }

    @Test("diffViewReady from .ready replaces the existing DiffViewState")
    func diffViewReadyReplacesExisting() {
        let initial = makeReadyDiffState(leftLines: ["initial"])
        let s = makeDiffViewState(phase: .ready(initial))
        let replacement = makeReadyDiffState(leftLines: ["replaced"])

        let (next, _) = dvApply(s, .diffViewReady(replacement))

        if case .diffView(.ready(let state)) = next.focus {
            #expect(state.leftLines == ["replaced"])
        } else {
            Issue.record("Expected .diffView(.ready), got \(next.focus)")
        }
    }
}

// MARK: - Suite: DiffView key handling

@Suite("NvimDiffView — key handling")
struct DiffViewKeyHandlingTests {

    @Test("[c] in .diffView(.ready) with no pending modal falls back to the code pane")
    func cancelWithNoPendingFallsBackToCodePane() {
        // `makeDiffViewState` sets no `pendingConflictModal`, so this exercises the
        // unexpected-nil fallback. It must land on the always-valid code pane —
        // fabricating an `.nvimPane` would strand a fallback-origin conflict on a
        // dead session (P4 audit gap #1, diff-cancel arm).
        let diffState = makeReadyDiffState()
        let s = makeDiffViewState(phase: .ready(diffState))
        let (next, _) = dvApply(s, .key(.char("c"), modifiers: []))

        if case .pane(.codePane) = next.focus {
            // correct
        } else {
            Issue.record("Expected .pane(.codePane), got \(next.focus)")
        }
    }

    @Test("[c] in .diffView(.ready) emits no action effects")
    func cancelEmitsNoEffects() {
        let diffState = makeReadyDiffState()
        let s = makeDiffViewState(phase: .ready(diffState))
        let (_, effects) = dvApply(s, .key(.char("c"), modifiers: []))
        let actionEffects = effects.filter {
            switch $0 {
            case .startTick, .stopTick: return false
            default: return true
            }
        }
        #expect(actionEffects.isEmpty)
    }

    @Test("[j] in .diffView(.ready) increments scrollOffset by 1")
    func jScrollsDown() {
        let diffState = makeReadyDiffState(scrollOffset: 0)
        let s = makeDiffViewState(phase: .ready(diffState))
        let (next, _) = dvApply(s, .key(.char("j"), modifiers: []))

        if case .diffView(.ready(let state)) = next.focus {
            #expect(state.scrollOffset == 1)
        } else {
            Issue.record("Expected .diffView(.ready), got \(next.focus)")
        }
    }

    @Test("[k] in .diffView(.ready) decrements scrollOffset by 1")
    func kScrollsUp() {
        let diffState = makeReadyDiffState(scrollOffset: 2)
        let s = makeDiffViewState(phase: .ready(diffState))
        let (next, _) = dvApply(s, .key(.char("k"), modifiers: []))

        if case .diffView(.ready(let state)) = next.focus {
            #expect(state.scrollOffset == 1)
        } else {
            Issue.record("Expected .diffView(.ready), got \(next.focus)")
        }
    }

    @Test("[k] does not decrement scrollOffset below zero")
    func kDoesNotGoNegative() {
        let diffState = makeReadyDiffState(scrollOffset: 0)
        let s = makeDiffViewState(phase: .ready(diffState))
        let (next, _) = dvApply(s, .key(.char("k"), modifiers: []))

        if case .diffView(.ready(let state)) = next.focus {
            #expect(state.scrollOffset == 0)
        } else {
            Issue.record("Expected .diffView(.ready), got \(next.focus)")
        }
    }

    @Test("down arrow in .diffView(.ready) increments scrollOffset by 1")
    func downArrowScrolls() {
        let diffState = makeReadyDiffState(scrollOffset: 0)
        let s = makeDiffViewState(phase: .ready(diffState))
        let (next, _) = dvApply(s, .key(.down, modifiers: []))

        if case .diffView(.ready(let state)) = next.focus {
            #expect(state.scrollOffset == 1)
        } else {
            Issue.record("Expected .diffView(.ready), got \(next.focus)")
        }
    }

    @Test("up arrow in .diffView(.ready) decrements scrollOffset by 1")
    func upArrowScrolls() {
        let diffState = makeReadyDiffState(scrollOffset: 3)
        let s = makeDiffViewState(phase: .ready(diffState))
        let (next, _) = dvApply(s, .key(.up, modifiers: []))

        if case .diffView(.ready(let state)) = next.focus {
            #expect(state.scrollOffset == 2)
        } else {
            Issue.record("Expected .diffView(.ready), got \(next.focus)")
        }
    }

    @Test("[j] does not scroll past max offset (left or right line count - 1)")
    func jClampsAtMax() {
        // 2 lines each → max offset = 1
        let diffState = makeReadyDiffState(
            leftLines: ["a", "b"],
            rightLines: ["x", "y"],
            scrollOffset: 1
        )
        let s = makeDiffViewState(phase: .ready(diffState))
        let (next, _) = dvApply(s, .key(.char("j"), modifiers: []))

        if case .diffView(.ready(let state)) = next.focus {
            #expect(state.scrollOffset == 1)
        } else {
            Issue.record("Expected .diffView(.ready), got \(next.focus)")
        }
    }

    @Test("all keys absorbed while .diffView(.building)")
    func keysAbsorbedWhileBuilding() {
        let s = makeDiffViewState(phase: .building)
        for key: KeyCode in [.char("j"), .char("k"), .char("c"), .enter, .escape] {
            let (next, effects) = dvApply(s, .key(key, modifiers: []))
            // Focus must remain .diffView(.building)
            if case .diffView(.building) = next.focus {
                // correct
            } else {
                Issue.record("Key \(key) changed focus from .building")
            }
            let actionEffects = effects.filter {
                switch $0 {
                case .startTick, .stopTick: return false
                default: return true
                }
            }
            #expect(actionEffects.isEmpty)
        }
    }
}

// MARK: - Suite: DiffViewState value semantics

@Suite("NvimDiffView — DiffViewState value semantics")
struct DiffViewStateValueSemanticsTests {

    @Test("DiffViewState with different scrollOffset is not equal")
    func diffScrollOffsetEquality() {
        let a = DiffViewState(
            leftTitle: "A",
            rightTitle: "B",
            leftLines: ["line"],
            rightLines: ["line"],
            scrollOffset: 0
        )
        var b = a
        b.scrollOffset = 1
        #expect(a != b)
    }

    @Test("DiffViewState with same fields is equal")
    func diffStateEquality() {
        let a = makeReadyDiffState()
        let b = makeReadyDiffState()
        #expect(a == b)
    }
}

// MARK: - Suite: Syntax pre-pass failure in WriteBackCoordinator

@Suite("NvimDiffView — WriteBackCoordinator syntax pre-pass failure")
struct WriteBackSyntaxPrePassTests {

    /// CR-006: syntax pre-pass failure now returns `.syntaxPrePassBlocked(Diagnostic)`.
    /// The diagnostic carries the line number directly — no string formatting needed.
    @Test("syntaxPrePass failure returns .syntaxPrePassBlocked carrying line and message")
    func syntaxPrePassFailureProducesReparseFailed() async throws {
        let dir = try WriteBackFixtures.tempDir()
        let fileURL = try WriteBackFixtures.copyFixture("hello.lua", into: dir)
        let provenance = try WriteBackFixtures.luaProvenance(fileURL: fileURL)
        let fragment = LuaSourceFragment(code: "return 1\n", provenance: provenance)

        let diagnostic = Diagnostic(
            severity: .error,
            line: 5,
            message: "unexpected symbol",
            source: .syntaxPrePass
        )
        let lint = MockLintService(stubbedDiagnostic: diagnostic)

        let result = await WriteBackCoordinator.write(
            fragment: fragment,
            editedText: "function(",
            projectRoot: dir,
            lintService: lint,
            force: false
        )

        // CR-006: coordinator returns .syntaxPrePassBlocked with the full Diagnostic.
        if case .syntaxPrePassBlocked(let diag) = result.outcome {
            #expect(diag.line == 5)
            #expect(diag.message == "unexpected symbol")
        } else {
            Issue.record("Expected .syntaxPrePassBlocked, got \(result.outcome)")
        }
        #expect(result.newData == nil)
    }

    /// CR-006: diagnostic message propagates verbatim inside .syntaxPrePassBlocked.
    @Test("syntaxPrePass failure reason propagates the diagnostic message")
    func syntaxPrePassReasonContainsDiagnosticMessage() async throws {
        let dir = try WriteBackFixtures.tempDir()
        let fileURL = try WriteBackFixtures.copyFixture("hello.lua", into: dir)
        let provenance = try WriteBackFixtures.luaProvenance(fileURL: fileURL)
        let fragment = LuaSourceFragment(code: "return 1\n", provenance: provenance)

        let diagnostic = Diagnostic(
            severity: .error,
            line: 3,
            message: "unexpected symbol near '<eof>'",
            source: .syntaxPrePass
        )
        let lint = MockLintService(stubbedDiagnostic: diagnostic)

        let result = await WriteBackCoordinator.write(
            fragment: fragment,
            editedText: "function(",
            projectRoot: dir,
            lintService: lint,
            force: false
        )

        // CR-006: message is in the diagnostic, not encoded in a string reason.
        if case .syntaxPrePassBlocked(let diag) = result.outcome {
            #expect(diag.message == "unexpected symbol near '<eof>'")
            #expect(diag.line == 3)
        } else {
            Issue.record("Expected .syntaxPrePassBlocked, got \(result.outcome)")
        }
    }
}

// writeBackBlocked and nvimWriteRequested reducer tests live in
// NvimWriteBackOutcomeTests.swift.

// MARK: - Diff content

@Suite("DiffView — content built from the file on disk")
struct DiffViewContentTests {

    @Test(
        "the left side shows the whole decoded value, or what replaced the string",
        arguments: [
            (#"{"s": "print(\"one\")\nreturn 1"}"#, ["print(\"one\")", "return 1"]),
            (#"{"s": 5}"#, ["5"]),
        ])
    func leftSideIsDecodedValue(onDisk: String, expected: [String]) async throws {
        let dir = try WriteBackFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("c.json")
        try onDisk.write(to: fileURL, atomically: true, encoding: .utf8)
        let provenance = try WriteBackFixtures.structuredProvenance(
            fileURL: fileURL, jsonpath: "$.s", format: .json)

        let channel = EventChannel()
        let driver = AppDriver(
            channel: channel,
            pump: EventPump(source: ScriptedEventSource([]), channel: channel),
            tickSource: TickSource(channel: channel),
            suspender: RecordingTerminalSuspender(),
            seed: AppState(), lintService: MockLintService())
        driver.executeBuildDiffView(
            fileURL: fileURL, expectedHash: provenance.contentHash, editedText: "return 2",
            fragment: LuaSourceFragment(code: "return 2", provenance: provenance))

        let event = await waitForEvent(in: channel) {
            if case .diffViewReady = $0 { return true }
            return false
        }
        guard case .diffViewReady(let diff) = event else {
            Issue.record("expected diffViewReady")
            return
        }
        #expect(diff.leftLines == expected)
        #expect(diff.rightLines == ["return 2"])
    }

    @Test("a diff that cannot be built returns to the conflict dialog")
    func failedBuildRestoresDialog() throws {
        let provenance = FragmentProvenance(
            file: URL(fileURLWithPath: "/tmp/c.json"), jsonpath: "$.s", document: 0,
            byteRange: 0..<1, lineOffset: 0, contentHash: SHA256.hash(data: Data()))
        let modal = ConflictModalState(
            fileURL: provenance.file, expectedHash: provenance.contentHash, editedText: "return 2",
            fragment: LuaSourceFragment(code: "return 1", provenance: provenance))
        var state = makeDiffViewState(phase: .building)
        state.pendingConflictModal = modal
        let (next, _) = dvApply(state, .writeBackFailed(.ioFailure("gone")))
        #expect(next.focus == .conflictModal(modal))
        #expect(next.pendingConflictModal == nil)
        #expect(next.transient?.text.contains("gone") == true)
    }

    @Test(
        "overwrite saves a text that was accepted with its syntax error, and an empty one", arguments: ["BROKEN", ""])
    func overwriteKeepsForceAccepted(edited: String) async throws {
        let dir = try WriteBackFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("c.json")
        try #"{"s": "return 1"}"#.write(to: fileURL, atomically: true, encoding: .utf8)
        let provenance = try WriteBackFixtures.structuredProvenance(
            fileURL: fileURL, jsonpath: "$.s", format: .json)
        var seed = AppState()
        seed.launch = .project(dir)
        seed.project = .loaded(ProjectFile(luaVersion: "5.4"), diagnostics: [])
        let channel = EventChannel()
        let driver = AppDriver(
            channel: channel,
            pump: EventPump(source: ScriptedEventSource([]), channel: channel),
            tickSource: TickSource(channel: channel),
            suspender: RecordingTerminalSuspender(), seed: seed,
            lintService: MockLintService(prePass: { _ in
                Diagnostic(severity: .error, line: 1, message: "bad", source: .syntaxPrePass)
            }))
        driver.executeWriteBack(
            fragment: LuaSourceFragment(code: "return 1", provenance: provenance),
            editedText: edited, force: true)
        let event = await waitForEvent(in: channel) {
            switch $0 {
            case .writeBackSucceeded, .writeBackFailed, .writeBackBlocked: return true
            default: return false
            }
        }
        guard case .writeBackSucceeded = event else {
            Issue.record("expected writeBackSucceeded, got \(String(describing: event))")
            return
        }
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == #"{"s": "\#(edited)"}"#)
    }
}
