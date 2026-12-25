// File: Sources/MoonSwiftTUI/App/AppDriver+DebugEffects.swift
// Location: MoonSwiftTUI/App/
// Role: AppDriver extension that executes P2 F6.1/F6.2 debug effects:
//       `Effect.debugRun`, `Effect.stopDebug`, `Effect.sendDebugCommand`.
//       All impure debug I/O lives here; the reducer (DebugReducer.swift) stays
//       pure. AppDriver is the sole layer that calls
//       `SessionEngineProtocol.runForDebug` and posts `AppEvent.debug*`
//       (ARCHITECTURE.md §5.1).
//
//       Threading note: `runForDebug` blocks the session engine's serial queue
//       until the run finishes (the VM thread parks at each pause). AppDriver
//       wraps it in a background `Task` — the same pattern as `executeRun` — so
//       the UI thread is never blocked. The `onPause` and `onResumed` callbacks
//       post to the EventChannel from whatever thread the VM parks on;
//       `EventChannel.post` is thread-safe by design.
//
//       Session engine ownership: the session engine (`SessionEngineProtocol`) is
//       the same engine used by `sessionRun` (F5.0). It is accessed here as a
//       stored property on `AppDriver`; see `AppDriver.swift` for the ownership
//       comment (the driver never holds the debug session object itself — IMPL-02).
//
// Upstream: AppDriver.swift (calls `executeDebugRun`, `executeStopDebug`,
//           `executeSendDebugCommand`),
//           SessionEngineProtocol (runForDebug, sendDebugCommand),
//           EventChannel (posts AppEvent.debugPaused / debugResumed / debugFinished)
// Downstream: Reducer.swift / DebugReducer.swift (consumes the posted events)

import Foundation
import LuaSwift
import MoonSwiftCore

// MARK: - AppDriver + Debug Effects

extension AppDriver {

    // MARK: Effect.debugRun

    /// Execute `Effect.debugRun(id, fragment, breakpoints:)`.
    ///
    /// Starts a fresh session with the current mocks and run settings, as a plain
    /// run does (`executeSessionRun`), then launches `runForDebug` as session `id`,
    /// both on a background Task. The `onPause` closure is
    /// called on the VM thread (or whichever thread `DebugHookAdapter` parks on);
    /// it posts `AppEvent.debugPaused` via the `EventChannel`. After `runForDebug`
    /// returns, the Task posts `AppEvent.debugFinished` and the live state for the
    /// Mock Environment.
    ///
    /// The session engine is captured as `sessionEngine` (a stored property on
    /// `AppDriver`). If no session engine is injected (skeleton/test mode) this
    /// method posts a synthetic `debugFinished(.cancelled)` immediately.
    func executeDebugRun(
        _ id: DebugSessionID, _ fragment: LuaSourceFragment, breakpoints: Set<Int>
    ) {
        guard let engine = sessionEngine else {
            // Skeleton: post a synthetic finish immediately so the reducer can
            // clear any pending state without hanging.
            channel.post(.debugFinished(id, .cancelled))
            return
        }

        let config = state.project.file?.run ?? RunConfig()
        let mocks = state.mockStore
        let previous = debugRun?.task
        let task = Task { [channel] in
            // A run that was stopped or replaced may still be ending. Its session
            // calls must not mix with the ones below.
            await previous?.value
            await engine.endSession()
            do {
                try await engine.startSession(config: config, mocks: mocks)
            } catch {
                let diag = Diagnostic(
                    severity: .error, line: 0,
                    message: "Failed to start session: \(error.localizedDescription)",
                    source: .runtime)
                channel.post(.debugFinished(id, .error(diag, traceback: nil)))
                return
            }
            let (_, outcome) = await engine.runForDebug(
                fragment,
                id: id,
                breakpoints: breakpoints,
                onPause: { snapshot in
                    channel.post(.debugPaused(snapshot))
                },
                onResumed: { id in
                    // Posted once per advancing step/continue (ARCH-07). The
                    // session id arrives directly (CR-009) — no shared box bridges
                    // it from `onPause`, so an `onResumed` without a prior
                    // `onPause` can no longer silently drop `.debugResumed`.
                    channel.post(.debugResumed(id))
                }
            )
            channel.post(.debugFinished(id, outcome))
            channel.post(.mockLiveStateReady(await engine.liveState()))
        }
        debugRun = (id, task)
    }

    // MARK: Effect.stopDebug

    /// Execute `Effect.stopDebug(sessionID)`: the same as sending `.stop`.
    func executeStopDebug(_ sessionID: DebugSessionID) {
        executeSendDebugCommand(sessionID, .stop)
    }

    // MARK: Effect.sendDebugCommand

    /// Execute `Effect.sendDebugCommand(sessionID, command)` — F6.2 stepping.
    ///
    /// Delivers a `.stepOver`, `.stepInto`, `.stepOut`, `.continueRun`, or
    /// `.stop` command to the VM thread via the engine's nonisolated
    /// `sendDebugCommand` path (PERF-11 — no async hop, no executor contention).
    /// Stale id → silent no-op (ARCH-06).
    ///
    /// A `.stop` also cancels the run's Task, and does so first: the engine does
    /// not know the session until `runForDebug` registers it, and `runForDebug`
    /// looks at the cancellation right after that. So a stop is never lost.
    func executeSendDebugCommand(_ sessionID: DebugSessionID, _ command: LuaDebugCommand) {
        if command == .stop, let run = debugRun, run.id == sessionID { run.task.cancel() }
        sessionEngine?.sendDebugCommand(sessionID, command)
    }

    // MARK: Effect.requestGlobals

    /// Execute `Effect.requestGlobals(sessionID)` — F6.3 `g` globals capture.
    ///
    /// Latches a globals-capture request on the live session via the engine's
    /// nonisolated `requestGlobals` path (PERF-11 — same no-async-hop reasoning
    /// as `sendDebugCommand`: the executor is parked in the paused `runForDebug`
    /// block). The mailbox's two-predicate wake services the latch in-place; the
    /// adapter republishes a snapshot carrying `globals`, which returns as a fresh
    /// `AppEvent.debugPaused`. Stale id → silent no-op (ARCH-06).
    func executeRequestGlobals(_ sessionID: DebugSessionID) {
        sessionEngine?.requestGlobals(sessionID)
    }
}
