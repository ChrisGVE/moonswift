// File: Sources/MoonSwiftTUI/App/AppDriver+NvimEffects.swift
// Location: MoonSwiftTUI/App/
// Role: AppDriver extension that implements the nvim-specific effect execution
//       methods called from executeSingle. Extracted from AppDriver.swift to
//       stay within the 400-line per-file budget (codesize plan, §9 risk
//       tracking). All methods are UI-thread-only (render/terminal-class).
//       $EDITOR / clipboard helpers live in AppDriver+EditorEffects.swift.
//
// Methods (effect bodies):
//   executeSpawnNvim(_:rect:)                    — launch EditorBridge.spawn
//   executeNvimInput(_:)                         — forward key-notation to nvim RPC
//   executeNvimDetach()                          — send qa! + post .nvimDetached
//   executeNvimResize(_:)                        — fire-and-forget nvim_ui_try_resize
//   executeNvimCleanup()                         — nil session + pipe teardown (§10.6)
//   executeWriteBack(_:editedText:force:)        — full write-back pipeline
//   executeBuildDiffView(_:expectedHash:…)       — diff state builder
//
// Upstream: AppDriver.executeSingle (Effect arms .spawnNvim, .nvimInput,
//           .nvimDetach, .nvimResize, .nvimCleanup, .writeBack, .buildDiffView),
//           NvimProcessSupervisor, WriteBackCoordinator
// Downstream: EventChannel (posts AppEvent results)

import CryptoKit
import Darwin
import Foundation
import MoonSwiftCore
import RatatuiKit

// MARK: - AppDriver: nvim effect bodies

extension AppDriver {

    // MARK: Nvim effects (P4 F8b, ARCHITECTURE.md §10.4.1, §10.6)

    /// Launch the EditorBridge spawn sequence on a background Task.
    ///
    /// Explicit `[channel]` capture — never capture `self` (CR-013).
    func executeSpawnNvim(fragment: LuaSourceFragment, rect: Rect) {
        Task { [channel] in
            await EditorBridge.spawn(fragment: fragment, rect: rect, channel: channel)
        }
    }

    /// Forward a key-notation string to the running nvim instance.
    ///
    /// Guards with the session reference captured synchronously on the UI thread;
    /// if teardown already nil-ed the session this is a no-op.
    func executeNvimInput(_ keyNotation: String) {
        // Fire-and-forget, queued so that keys arrive in the order typed.
        nvimSession?.rpc.enqueueNotify(method: "nvim_input", params: [.string(keyNotation)])
    }

    /// Forward pasted text to the running nvim instance via `nvim_paste`.
    ///
    /// `nvim_paste(data, crlf, phase)` with `phase = -1` inserts the whole
    /// payload in a single call (not a streamed paste) as one undo block, and —
    /// unlike `nvim_input` — does not interpret termcode notation or control
    /// bytes in `data`. `crlf = false`: the payload uses `\n` line separators.
    /// Guarded with the session reference captured synchronously on the UI
    /// thread; a no-op if teardown already nil-ed the session.
    func executeNvimPaste(_ text: String) {
        // `nvim_paste(phase: -1)` submits the whole payload in one call, so its
        // boolean "continue" return is meaningless here and a notification is
        // correct. A streaming paste (phases 1/2/3) must use `request` and honor
        // the continue flag, or data is silently dropped.
        nvimSession?.rpc.enqueueNotify(
            method: "nvim_paste",
            params: [.string(text), .bool(false), .int(-1)]
        )
    }

    /// Send `qa!` to detach; post `.nvimDetached` after the notify returns.
    ///
    /// Note: no leading colon — `nvim_command` takes an Ex command, not a
    /// command-line string; leading colons are harmless but noise-free without.
    func executeNvimDetach() {
        nvimSession?.rpc.enqueueNotify(method: "nvim_command", params: [.string("qa!")]) { [channel] in
            channel.post(.nvimDetached)
        }
    }

    /// Fire-and-forget resize notification.
    ///
    /// Debouncing is applied by the reducer dispatch in Inc-8; at this layer we
    /// just forward the call.
    func executeNvimResize(_ size: TerminalSize) {
        nvimSession?.rpc.enqueueNotify(
            method: "nvim_ui_try_resize",
            params: [.int(Int64(size.cols)), .int(Int64(size.rows))]
        )
    }

    /// Nil the session reference synchronously then tear down the process.
    ///
    /// Step 1 (ARCHITECTURE.md §10.4.5 / §10.6 nil-before-teardown invariant):
    /// nil `nvimSession` before any async work so in-flight `nvimInput` tasks see
    /// nil and skip the write. CR-003: close the stdout write-end before
    /// `shutdownReader` so the reader's blocking `read(2)` immediately returns
    /// 0 (EOF) instead of waiting for the 2 s semaphore timeout. The `Task`
    /// handle is stored in `nvimCleanupTask` so `teardown()` can await it.
    func executeNvimCleanup() {
        guard let session = nvimSession else { return }
        nvimSession = nil
        nvimCleanupTask = Task {
            session.supervisor.stdoutPipe?.fileHandleForWriting.closeFile()
            session.rpc.shutdownReader()
            session.supervisor.teardown()
        }
    }

    /// Execute the full write-back pipeline.
    ///
    /// Resolves the project root and lint service synchronously on the UI thread,
    /// then dispatches `WriteBackCoordinator.write` on a background `Task`.
    /// When `editedText` is the empty sentinel the buffer is fetched from nvim
    /// via `nvim_buf_get_lines` before invoking the coordinator (§10.3c).
    ///
    /// CR-002: if `editedText` is empty but `nvimSession` is already nil, posts
    /// `.writeBackFailed` immediately — overwriting with zero bytes is the worst
    /// silent data-loss failure class.
    func executeWriteBack(
        fragment: LuaSourceFragment,
        editedText: String,
        force: Bool
    ) {
        guard let projectRoot = saveRoot(for: fragment) else { return }
        let lint: any LintServiceProtocol
        if let svc = lintService {
            lint = svc
        } else {
            // Skeleton: no lint service — post success immediately.
            let fragmentID = sourceID(for: fragment, projectRoot: projectRoot)
            Task { [channel] in
                channel.post(.writeBackSucceeded(fragmentID))
            }
            return
        }
        // Capture session reference synchronously on UI thread before the Task.
        // If editedText is the empty sentinel (nvimWriteRequested path) and the
        // session was already nil-ed by cleanup, surface the failure immediately.
        let session = nvimSession
        let fragmentID = sourceID(for: fragment, projectRoot: projectRoot)
        Task { [channel] in
            let resolvedText: String
            // `force` always carries the text: an emptied field is then a real edit.
            if editedText.isEmpty, !force {
                guard let session else {
                    channel.post(
                        .writeBackFailed(
                            .ioFailure("session closed before buffer could be read"))
                    )
                    return
                }
                do {
                    let lines = try await session.rpc.request(
                        method: "nvim_buf_get_lines",
                        params: [
                            .int(0),  // buffer 0 = current
                            .int(0),  // start line
                            .int(-1),  // end = all
                            .bool(false),
                        ]
                    ) { value -> [String] in
                        guard case .array(let arr) = value else { return [] }
                        return arr.compactMap {
                            if case .string(let s) = $0 { return s }
                            return nil
                        }
                    }
                    resolvedText = NvimBufferText.text(from: lines, for: fragment)
                } catch {
                    channel.post(
                        .writeBackFailed(
                            .ioFailure("Buffer read failed: \(error.localizedDescription)"))
                    )
                    return
                }
            } else {
                resolvedText = editedText
            }

            let result = await WriteBackCoordinator.write(
                fragment: fragment,
                editedText: resolvedText,
                projectRoot: projectRoot,
                lintService: lint,
                force: force,
                // `[o]verwrite`: the text passed the check, or was accepted with its
                // error, before the conflict was found. Refusing it now would lose it.
                acceptSyntaxErrors: force
            )

            switch result.outcome {
            case .success:
                // Saved: `:q` must not complain about unsaved changes.
                session?.rpc.enqueueNotify(
                    method: "nvim_buf_set_option",
                    params: [.int(0), .string("modified"), .bool(false)]
                )
                channel.post(.writeBackSucceeded(fragmentID))
            case .conflictDetected:
                channel.post(
                    .conflictDetected(
                        fileURL: fragment.provenance.file,
                        expectedHash: fragment.provenance.contentHash,
                        editedText: resolvedText
                    )
                )
            case .syntaxPrePassBlocked(let diagnostic):
                channel.post(.writeBackBlocked(diagnostic))
            case .spliceError(let err):
                channel.post(.writeBackFailed(.spliceError(err)))
            case .validateReadableRejection(let rejection):
                channel.post(.writeBackFailed(.validateReadableRejection(rejection)))
            case .ioFailure(let reason):
                channel.post(.writeBackFailed(.ioFailure(reason)))
            }
        }
    }

    /// Build the `DiffViewState` off the UI thread (ARCHITECTURE.md §10.4.10).
    ///
    /// Re-reads the on-disk file, evaluates the field's JSONPath on it, and
    /// constructs left/right line arrays from the decoded value. Posts
    /// `.diffViewReady` on success or `.writeBackFailed(.ioFailure)` on any error.
    func executeBuildDiffView(
        fileURL: URL,
        expectedHash: SHA256Digest,
        editedText: String,
        fragment: LuaSourceFragment
    ) {
        Task { [channel] in
            do {
                let currentData = try Data(contentsOf: fileURL)
                let leftText: String
                if let jsonpath = fragment.provenance.jsonpath,
                    let fmt = StructuredFileFormat.from(
                        extension: fileURL.pathExtension)
                {
                    let expr = try JSONPathExpression(parsing: jsonpath)
                    guard let text = String(data: currentData, encoding: .utf8)
                    else {
                        channel.post(
                            .writeBackFailed(
                                .ioFailure("File is not valid UTF-8")))
                        return
                    }
                    let tree = try Self.decodeTreeForDiff(
                        text, format: fmt, document: fragment.provenance.document)
                    let matches = expr.evaluate(on: tree)
                    guard let first = matches.first else {
                        channel.post(
                            .writeBackFailed(
                                .ioFailure("JSONPath matched nothing in current file")))
                        return
                    }
                    // The decoded value, as the right side is: the bytes in the
                    // file carry escapes or indentation the edit does not have.
                    if case .string(let value) = first.value {
                        leftText = value
                    } else {
                        // No longer a string: show it as it is written.
                        let span = try SpanLocator.locateSpan(
                            in: currentData, format: fmt, path: first.path.steps,
                            document: fragment.provenance.document)
                        leftText = String(decoding: currentData[span.byteRange], as: UTF8.self)
                    }
                } else {
                    leftText = String(data: currentData, encoding: .utf8) ?? ""
                }

                let isConflict = SpanSplicer.hasConflict(
                    currentData: currentData, expected: expectedHash)
                let leftTitle =
                    isConflict
                    ? "On disk (changed) — \(fileURL.lastPathComponent)"
                    : "On disk — \(fileURL.lastPathComponent)"

                let diffState = DiffViewState(
                    leftTitle: leftTitle,
                    rightTitle: "Edited",
                    leftLines: leftText.components(separatedBy: "\n"),
                    rightLines: editedText.components(separatedBy: "\n")
                )
                channel.post(.diffViewReady(diffState))
            } catch {
                channel.post(
                    .writeBackFailed(
                        .ioFailure("Diff build failed: \(error.localizedDescription)")))
            }
        }
    }

}
