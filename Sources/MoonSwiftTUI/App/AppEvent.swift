// File: Sources/MoonSwiftTUI/App/AppEvent.swift
// Location: MoonSwiftTUI/App/
// Role: Defines every input the Elm-style reducer can process. All mutations
//       to AppState enter as an AppEvent — key presses, service callbacks,
//       terminal resizes, tick pulses, and lifecycle signals. Nothing writes
//       AppState except the reducer after receiving one of these events.
// Upstream: RatatuiKit (KeyCode, KeyModifiers, TerminalSize), MoonSwiftCore
//           (SourceID, LuaSourceFragment, Diagnostic, SourceLoadEvent)
// Downstream: EventChannel (carries events), Reducer (consumes events),
//             EventPump (produces key/resize/mouse/paste events),
//             TickSource (produces .tick), AppDriver (posts service results)

import CryptoKit
import Foundation
import MoonSwiftCore
import RatatuiKit

// MARK: - RunOutcome

/// The result of a single run attempt, posted via AppEvent.runFinished.
///
/// Mirrors the terminal-free `RunServiceProtocol.run` return (PRD §4.3) but is
/// declared here because it lives in AppEvent, which is TUI-layer.
public enum RunOutcome: Sendable {
    /// The script executed to completion. `value` is a non-nil return if the
    /// evaluated chunk returned one; `duration` is wall-clock run time.
    case done(value: String?, duration: Duration)
    /// A syntax or runtime error occurred. The `Diagnostic` is fragment-relative.
    case error(Diagnostic, traceback: [String])
    /// The user cancelled the run (#22 cooperative cancellation).
    case cancelled
    /// An instruction or wall-clock limit was exceeded.
    case limitExceeded(kind: LimitKind)
    /// The Lua engine itself failed (not a script error) — e.g. state corruption,
    /// sandboxing failure, or LuaSwift internal error. Distinct from `.error`
    /// which is a script-level runtime error (ux-spec §4.2 "Lua engine error").
    case engineError(String)
}

extension RunOutcome {
    /// The outcome the engine reported. The traceback becomes one entry per frame
    /// line, newest frame first.
    init(_ core: CoreRunOutcome) {
        switch core {
        case .done(let value, let duration):
            self = .done(value: value, duration: duration)
        case .error(let diag, let traceback):
            self = .error(diag, traceback: tracebackLines(traceback))
        case .cancelled:
            self = .cancelled
        case .limitExceeded(.instructions(let count)):
            self = .limitExceeded(kind: .instructions(count: count))
        case .limitExceeded(.wallClock(let durationMs)):
            self = .limitExceeded(kind: .wallClock(durationMs: durationMs))
        }
    }
}

extension RunOutcome: Equatable {
    public static func == (lhs: RunOutcome, rhs: RunOutcome) -> Bool {
        switch (lhs, rhs) {
        case (.done(let lv, _), .done(let rv, _)):
            return lv == rv
        case (.error(let ld, let lt), .error(let rd, let rt)):
            return ld == rd && lt == rt
        case (.cancelled, .cancelled):
            return true
        case (.limitExceeded(let lk), .limitExceeded(let rk)):
            // LimitKind now carries associated values; delegate to LimitKind.Equatable.
            return lk == rk
        case (.engineError(let lm), .engineError(let rm)):
            return lm == rm
        default:
            return false
        }
    }
}

/// The kind of resource limit that ended a run.
///
/// Each case carries the **configured limit** (not the actual count executed)
/// so the renderer can emit the exact ux-spec §6.3 footer strings:
///   - `instruction limit exceeded (N instructions)`
///   - `wall-clock limit exceeded (Xms)`
public enum LimitKind: Sendable, Equatable {
    /// The instruction-count hook fired. `count` is the configured limit.
    case instructions(count: Int)
    /// The wall-clock timer expired. `durationMs` is the configured timeout.
    case wallClock(durationMs: Int)
}

// MARK: - AppEvent

/// Every input that can change `AppState`.
///
/// The event vocabulary covers five sources:
///   1. Terminal input (key, resize, mouse, paste) — from EventPump
///   2. Tick pulses — from TickSource
///   3. Lifecycle signals — from AppDriver at startup / quit
///   4. Service callbacks — from RunService, LintService, SourceStore,
///      ProjectStore, Highlighter, posted by AppDriver-constructed closures
///   5. Internal state signals — from the reducer itself via effects
///
/// All cross-thread events are `Sendable`; the EventChannel is the only
/// conduit into the loop (ARCHITECTURE.md §5.1).
public enum AppEvent: Sendable {

    // MARK: Lifecycle

    /// Posted by the AppDriver immediately after construction; the reducer
    /// returns Effect.loadSources and other startup effects (ARCH §3a).
    case appStarted

    /// The terminal I/O source failed irrecoverably (closed TTY / SIGHUP):
    /// `EventPump` posts this when `pollEvent` throws. The AppDriver loop treats
    /// it as a clean EOF quit (code 0). This is a DEDICATED fatal signal — it is
    /// deliberately NOT overloaded onto `resize(0,0)`, because a genuine content
    /// resize of 0×0 (which crossterm can emit transiently on the first input
    /// event) must remain a harmless no-op, not a quit (CR-019 revision; E2E
    /// first-keystroke-quit fix).
    case terminalClosed

    // MARK: Terminal input (EventPump → EventChannel)

    /// A key was pressed. The reducer dispatches based on focus and key.
    case key(KeyCode, modifiers: KeyModifiers)

    /// The terminal was resized.
    case resize(TerminalSize)

    /// A mouse event occurred.
    case mouse(
        kind: MouseKind,
        button: MouseButton,
        col: UInt16,
        row: UInt16,
        modifiers: KeyModifiers
    )

    /// Bracketed-paste text was received.
    case paste(String)

    // MARK: Tick source

    /// Posted by TickSource at the armed interval; drives coalescer flushes,
    /// highlight pulses, and transient expiry (ARCHITECTURE.md §3b, §3c).
    case tick

    // MARK: Project and source loading (SourceStore / ProjectStore callbacks)

    /// A project entry holds other sources than its loading rows announced
    /// (wildcard matches, or one failure for the whole file). Precedes the
    /// results of that entry.
    case sourcesResolved(expected: [SourceID], actual: [SourceID])

    /// A source loaded successfully.
    case sourceLoaded(id: SourceID, fragment: LuaSourceFragment)

    /// A source failed to load (missing file, I/O error, structured-file error).
    case sourceFailed(id: SourceID, state: SourceState)

    /// The project file was (re)loaded and the Lua version is supported.
    case projectLoaded(ProjectFile, diagnostics: [Diagnostic])

    /// The project file is malformed and could not be decoded.
    case projectMalformed(Diagnostic)

    /// The project file decoded but specifies an unsupported Lua version.
    ///
    /// The reducer sets `ProjectState.unsupportedVersion` so the renderer
    /// surfaces the degraded state (ux-spec §3.7): persistent bottom-pane
    /// header, disabled `r`/`l`, and `[Lua X.X: unsupported]` title badge.
    case projectUnsupportedVersion(ProjectFile, diagnostics: [Diagnostic])

    /// Designations were saved to the project file.
    case designationsSaved

    /// The structured-file picker tree has been parsed and is ready to display.
    ///
    /// Posted by the AppDriver after `Effect.loadPickerTree` completes. On
    /// success, `tree` is non-nil. On parse failure, `tree` is nil and
    /// `errorMessage` carries the human-readable parse error — the picker
    /// shows "Cannot parse file: <errorMessage>" (ux-spec §3.6).
    case pickerTreeReady(SourceID, tree: TreeValue?, errorMessage: String?)

    // MARK: Run service (RunService callbacks)

    /// One or more output lines from the running script (batched by Coalescer).
    case runOutput([String])

    /// The run completed (success, error, cancelled, or limit).
    case runFinished(RunOutcome)

    /// A transient status-bar message requested by a service callback.
    ///
    /// Posted by AppDriver-constructed closures — currently `RunService`'s
    /// `onTransient` (the LuaSwift#22-absent cancel degradation path). The
    /// reducer sets `AppState.transient` and arms the tick for its expiry.
    case transient(String)

    // MARK: Lint service (LintService callbacks)

    /// The lint engine is ready to accept requests.
    case lintEngineReady

    /// The lint engine failed to initialise (diagnostic carries the reason).
    case lintEngineFailed(String)

    /// The one-shot startup probe determined whether luaswift.toml is available.
    case catalogProbed(tomlAvailable: Bool)

    /// The syntax pre-pass completed. `nil` means no syntax error.
    case prePassResult(Diagnostic?)

    /// A full luacheck pass completed with zero or more diagnostics.
    case lintFinished([Diagnostic])

    // MARK: LuaLS (F7b — optional lua-language-server)

    /// lua-language-server published a fresh diagnostics batch (already mapped to
    /// `.luals`-sourced `Diagnostic`s). The reducer merges these into the
    /// Diagnostics tab alongside the luacheck/pre-pass findings.
    case lualsDiagnostics([Diagnostic])

    /// lua-language-server is unavailable (absent from PATH, or the child failed
    /// to spawn). The reducer shows a one-time status-bar note and otherwise
    /// leaves the native F7a behaviour intact.
    case lualsUnavailable

    // MARK: Highlighter (Highlighter callback)

    /// Tree-sitter highlight spans are ready for the given source. The reducer
    /// applies these to AppState.highlight (ARCHITECTURE.md §2 Highlighter row).
    case highlightReady(SourceID, spans: [HighlightSpan])

    // MARK: Init form (task 24)

    /// The project-directory scan completed. `files` is the sorted list of
    /// candidate paths (.lua/.json/.yaml/.toml relative to the project directory).
    case projectDirectoryScanned([String])

    /// The project file write completed. On success `projectURL` is the written
    /// file URL; on failure `error` carries the reason (used for a transient).
    case projectFileWritten(projectURL: URL?, error: String?)

    // MARK: Nvim editing (P4 F8b, ARCHITECTURE.md §10.4.2)

    /// A complete redraw batch from the nvim-rpc reader thread. Posted by
    /// NvimRedrawHandler exactly once per terminating `.flush` sub-event
    /// (ARCHITECTURE.md §10.4.8 flush invariant).
    case nvimRedrawBatch([NvimRedrawEvent])

    /// The BufWriteCmd autocmd fired — the user pressed `:w` inside nvim.
    ///
    /// Posted by the `moonswift_write` notification handler registered in
    /// EditorBridge.spawn (ARCHITECTURE.md §10.3c). The reducer responds by
    /// emitting `Effect.writeBack` (wired in Inc-9).
    case nvimWriteRequested

    /// nvim is absent or too old to use; the fallback path should activate.
    ///
    /// Payload is a human-readable reason string (e.g. "nvim not found" or
    /// "nvim 0.7 < 0.9 minimum"). The reducer emits `Effect.spawnEditorFallback`
    /// in Inc-8; Inc-7 records the event for compile-forced exhaustiveness.
    case nvimUnavailable(String)

    /// nvim exited — either a clean `:qa!` exit or an unexpected crash.
    ///
    /// Posted by `NvimProcessSupervisor.onExit` (registered in EditorBridge.spawn).
    /// The reducer emits `Effect.nvimCleanup` and, on unexpected exit, a transient
    /// error message (Inc-8 wiring).
    case nvimProcessExited(exitCode: Int32)

    /// The nvim spawn + handshake sequence completed successfully.
    ///
    /// Carries the live session (supervisor + RPC actor). AppDriver stores it
    /// as `nvimSession`; the reducer transitions focus to `.nvimPane` (Inc-8).
    case nvimReady(NvimSession)

    /// nvim acknowledged the `qa!` detach command.
    ///
    /// Posted by AppDriver after the `nvim_command "qa!"` notify completes
    /// (see `Effect.nvimDetach` execution body). The reducer emits
    /// `Effect.nvimCleanup` (Inc-8).
    case nvimDetached

    // MARK: Write-back outcomes (Inc-9, ARCHITECTURE.md §10.4.2, §10.3c)

    /// Write-back completed: the file was updated on disk.
    ///
    /// `id` identifies the source that was written so the reducer can post a
    /// `.loadSource(id)` reload effect. Posted by AppDriver after
    /// `WriteBackCoordinator.write` returns `.success` (ARCHITECTURE.md §10.3c).
    case writeBackSucceeded(SourceID)

    /// Write-back failed with a non-conflict error.
    ///
    /// The reducer maps each outcome to a status-bar diagnostic string:
    ///   - `.validateReadableRejection` → "Cannot read file: <reason>"
    ///   - `.spliceError`               → format-specific diagnostic
    ///   - `.ioFailure`                 → "Write failed: <reason>"
    /// (ARCHITECTURE.md §10.6 error taxonomy, §10.8 Inc-9).
    case writeBackFailed(WriteBackCoordinator.Outcome)

    /// Write-back blocked by a syntax error in the edited buffer.
    ///
    /// Posted by AppDriver after `WriteBackCoordinator.write` returns
    /// `.spliceError` whose cause is a syntax pre-pass failure. The reducer
    /// sets a status-bar diagnostic. The error-comment block injected into the
    /// editing buffer (ux-spec §7.3 step 7) belongs to the $EDITOR syntax loop
    /// and lands with Inc-10 (ARCHITECTURE.md §10.8); the nvim-embed e2e
    /// acceptance for it is exercised in Inc-12.
    case writeBackBlocked(Diagnostic)

    /// The on-disk file was externally modified since the fragment was loaded.
    ///
    /// Posted by AppDriver after `WriteBackCoordinator.write` returns
    /// `.conflictDetected`. The reducer opens the conflict modal by transitioning
    /// focus to `.conflictModal(ConflictModalState)` (ARCHITECTURE.md §10.3d).
    case conflictDetected(
        fileURL: URL,
        expectedHash: SHA256Digest,
        editedText: String
    )

    /// The off-thread diff build completed; the diff view can now be shown.
    ///
    /// Posted by AppDriver after the `Effect.buildDiffView` background Task
    /// finishes constructing `DiffViewState` (ARCHITECTURE.md §10.4.10,
    /// §10.3d). The reducer transitions focus to `.diffView(.ready(state))`.
    case diffViewReady(DiffViewState)

    // MARK: Debug (P2 F6.1, ARCHITECTURE.md §10.9)

    /// The debug run paused at a breakpoint or step. Carries the snapshot
    /// published by the `DebugHookAdapter`'s `onPause` callback.
    ///
    /// Posted by `AppDriver+DebugEffects` inside the `onPause` closure passed to
    /// `SessionEngineProtocol.runForDebug`. The reducer updates `AppState` with
    /// the snapshot and auto-shows the Debug tab.
    case debugPaused(DebugSnapshot)

    /// The debug run finished (breakpoints exhausted, error, or cancellation).
    ///
    /// Posted by `AppDriver+DebugEffects` after `runForDebug` returns.
    /// The reducer clears the active debug session ID from `AppState`.
    case debugFinished(DebugSessionID, CoreRunOutcome)

    /// The paused VM resumed executing (step or continue command delivered).
    ///
    /// Posted by `AppDriver+DebugEffects` via the `onResumed` callback passed to
    /// `makeDebugHookHandler` (F6.0 §step 5b / ARCH-07). This triggers the
    /// §6.9 Case-2 "VM running after a pause" state: the Debug tab retains the
    /// last pause snapshot but renders it dimmed under the `VM running…
    /// (showing last pause)` header. The reducer clears `currentDebugSnapshot`
    /// so the tab's rendering branch switches to Case 2.
    ///
    /// A stale `sessionID` (session already torn down) is a silent no-op.
    case debugResumed(DebugSessionID)

    /// A post-run live-state introspection snapshot is ready (F5.4). Posted by
    /// the AppDriver after `Effect.queryLiveState` reads the session engine's
    /// `liveState()` (introspection-backed — `registeredValueServerNames` /
    /// `globalValue` etc., never TUI bookkeeping). The reducer stores it in
    /// `AppState.mockLiveState`; the navigator's Mock Environment section then
    /// shows the live values instead of `(run to populate live state)`.
    case mockLiveStateReady(MockLiveState)

    // MARK: Lua invocation (P2 F5.3, ARCH-R7-01)

    /// The F5.3 invoke succeeded: the FIRST return value rendered to a display
    /// string (ux-spec §6.3/§7.5). Posted by `AppDriver+InvokeEffects` after
    /// `SessionEngineProtocol.invokeLuaCall` returns. The reducer appends
    /// `→ <display>` to the Output tab, closes the invoke form, and returns focus
    /// to the navigator (the invoke is a one-shot action, §6.6 lifecycle).
    case luaInvocationResult(String)

    /// The F5.3 lint gate (control 1) rejected the call expression. Carries the
    /// raw syntax-error detail; the reducer shows `Invalid call expression:
    /// <detail>` inline in the invoke form and keeps the form open with the typed
    /// text preserved (§6.5/§6.6).
    case luaInvocationLintFailed(String)

    /// The F5.3 target no-dots check (control 2) rejected the call target (a
    /// dotted / indexed / method head). The reducer shows `Invalid function name.`
    /// inline and keeps the form open (§6.5/§6.6).
    case luaInvocationTargetInvalid

    /// The F5.3 evaluate step (control 3) raised a runtime error that is NOT the
    /// not-a-function case (e.g. a sandbox-blocked argument or an error thrown by
    /// the function body). Carries the error message; the reducer shows it inline
    /// and keeps the form open for correction (§6.6 lifecycle). The not-a-function
    /// and no-session cases surface as `.transient` instead.
    case luaInvocationFailed(String)

    // MARK: Completions & hover (P3 F7a.2, ARCHITECTURE.md §4.7)

    /// Completion items are ready for the popup (F7a.2). Posted by
    /// `AppDriver+CompletionEffects` after `Effect.queryCompletions` reads
    /// `LuaModuleCatalog.completionItems(prefix:liveMocks:tomlProbed:)`. The
    /// reducer opens the popup when the list is non-empty; an empty list is a
    /// no-op (nothing to complete at the cursor prefix — ux-spec §7.6).
    case completionsReady([CompletionItem])

    /// Hover data is ready for the overlay (F7a.2). Posted by
    /// `AppDriver+CompletionEffects` after `Effect.queryHover` resolves the
    /// symbol under the cursor. The payload is `nil` when the symbol has no
    /// catalog entry; the reducer opens the overlay REGARDLESS, titled by
    /// `AppState.hoverPendingSymbol` over `(no documentation available)`
    /// (UX-R3-01 — `K` is never a silent no-op).
    case hoverReady(CompletionItem?)
}

// MARK: - HighlightSpan

/// One syntax-highlighted span within a source fragment.
///
/// `line` and `column` are 0-based fragment-relative positions. `length` is
/// the span's character count. `tokenKind` identifies the semantic token type
/// mapped from a tree-sitter capture name via CaptureMapping.
public struct HighlightSpan: Sendable, Equatable {
    public let line: Int
    public let column: Int
    public let length: Int
    public let tokenKind: ThemeToken

    public init(line: Int, column: Int, length: Int, tokenKind: ThemeToken) {
        self.line = line
        self.column = column
        self.length = length
        self.tokenKind = tokenKind
    }
}

// MARK: - ThemeToken

/// Semantic token types used by the ThemeEngine and Highlighter.
///
/// The 18 canonical tokens are defined in ux-spec.md §8.1 and cover all P1 UI
/// surfaces. Swift case names follow camelCase; the spec uses snake_case. All
/// names match the spec directly except `operatorToken`: `operator` is a Swift
/// reserved word, so the case is spelled `operatorToken` while the spec name
/// is `operator`. This deviation is intentional and documented here to prevent
/// any future reader from "fixing" it back to `.operator`.
public enum ThemeToken: Sendable, Equatable, CaseIterable {
    // Syntax highlight tokens (ux-spec §8.1, §8.2)
    case keyword  // Lua keywords
    case string  // String literals
    case comment  // Line/block comments
    case number  // Numeric literals
    case functionName  // Function/method declaration names (spec: function_name)
    case identifier  // Local variables, parameters, field access
    case operatorToken  // Operators (spec: operator — reserved word in Swift)
    // Diagnostic and status tokens
    case error  // Error-severity diagnostics; ✖ prefixes
    case warning  // Warning-severity diagnostics; ⚠ prefixes
    case added  // Picker marks (●); newly-added items
    // UI chrome tokens
    case focusBorder  // Focused pane border; active tab underline (spec: focus_border)
    case focusBg  // Cursor-line background; cursor-row ▶ gutter mark (spec: focus_bg)
    case highlightBg  // Jump-target line background, persistent (spec: highlight_bg)
    case highlightPulse  // 500 ms pulse animation start color (spec: highlight_pulse)
    case dim  // Non-markable fields, dividers, secondary labels
    case running  // [running…] status indicator; spinner color
    case gutterBg  // Gutter column background (line numbers + marks) (spec: gutter_bg)
    case paneBg  // Default pane content background (spec: pane_bg)
}
