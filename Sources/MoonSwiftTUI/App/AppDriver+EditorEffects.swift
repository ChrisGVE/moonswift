// File: Sources/MoonSwiftTUI/App/AppDriver+EditorEffects.swift
// Location: MoonSwiftTUI/App/
// Role: AppDriver extension that implements the $EDITOR / clipboard effect
//       helpers called from executeSingle and from AppDriver+NvimEffects.swift.
//       Extracted from AppDriver+NvimEffects.swift to stay within the 400-line
//       per-file budget (codesize plan, §9 risk tracking). All methods are
//       UI-thread-only (render/terminal-class).
//
// Methods:
//   spawnEditorFallbackAndWait(_:) — $EDITOR fallback loop (ARCHITECTURE §10.8)
//   syntaxErrorCommentBlock(_:)    — normative comment format (ux-spec §7.3)
//   spawnEditorAndWait(url:)       — pump-park / suspend / spawn / resume
//   yankToPasteboard(_:)           — pbcopy clipboard write
//
// Upstream: AppDriver.executeSingle (Effect arms .spawnEditor, .yank,
//           .spawnEditorFallback), AppDriver+NvimEffects.swift
// Downstream: EventChannel (posts AppEvent results)

import Darwin
import Foundation
import MoonSwiftCore
import RatatuiKit

// MARK: - AppDriver: $EDITOR / clipboard effect helpers

extension AppDriver {

    // MARK: Editor fallback spawn (Inc-10)

    /// Execute the full `$EDITOR` fallback sequence for the given source fragment.
    ///
    /// Implements ARCHITECTURE.md §10.8 Inc-10 and ux-spec §7.3:
    ///
    /// 1. For structured-file fragments: create a temp file in
    ///    `FileManager.default.temporaryDirectory` with a UUID name, opened with
    ///    `O_EXCL | O_WRONLY | O_CREAT` and mode 0600. A pre-existing file at
    ///    the path is surfaced as `.writeBackFailed(.ioFailure(…))` and returns.
    ///    For whole `.lua` files: use `fragment.provenance.file` directly.
    /// 2. Cap content at `structuredFileSizeLimit` before the pre-pass.
    /// 3. Syntax loop (ux-spec §7.3 §7):
    ///    a. Spawn `$EDITOR <path>` via `spawnEditorAndWait` mechanics
    ///       (pump-park, terminal suspend/resume). When no editor could be opened
    ///       (`$EDITOR` unset or invalid) the sequence ends here: looping would
    ///       annotate the same unedited file again and again.
    ///    b. Read the edited bytes from the temp file (or the file directly).
    ///    c. Take out the comment block of the previous pass, then run
    ///       `LintService.syntaxPrePass`. On error: inject the normative comment
    ///       block at the top of the file and loop back to (a) — unless the user
    ///       deleted the previous block, which force-accepts the text, or saved
    ///       nothing, which cancels the edit. On success: break.
    /// 4. Whole `.lua` file: post `.writeBackSucceeded`, which reloads the source.
    ///    The editor has already saved the file, so there is nothing to write and
    ///    no hash to compare: the edit itself always changes the hash.
    ///    Structured-file fragment: dispatch
    ///    `WriteBackCoordinator.write(…lintService:…)` in a background `Task`,
    ///    posting the appropriate `AppEvent` on completion — same events as
    ///    `Effect.writeBack` (writeBackSucceeded / writeBackFailed /
    ///    conflictDetected).
    ///
    /// Must be called from the UI thread (render/terminal-class, same constraint as
    /// `spawnEditorAndWait`).
    /// - Parameter runEditor: the per-iteration "open the editor on this file"
    ///   step. Defaults to the real `spawnEditorAndWait` (pump-park, terminal
    ///   suspend/resume, `$EDITOR` spawn). Tests inject a closure that mutates
    ///   the file in place to simulate the user editing, so the reopen loop can
    ///   be driven without a real `$EDITOR` or TTY (P4 audit gap #5). Returns
    ///   `false` when no editor was opened.
    func spawnEditorFallbackAndWait(
        fragment: LuaSourceFragment,
        runEditor: ((URL) -> Bool)? = nil
    ) {
        let editStep: (URL) -> Bool = runEditor ?? { [self] url in spawnEditorAndWait(url: url) }

        // Resolve the project root early; no-op if unavailable.
        guard let projectRoot = saveRoot(for: fragment) else {
            channel.post(.writeBackFailed(.ioFailure("Project root unavailable")))
            return
        }

        // Determine whether this is a structured-file fragment or a whole .lua file.
        let isStructured = fragment.provenance.jsonpath != nil

        // For structured fragments, create a temp file. For whole .lua files, edit
        // the source file directly (same behaviour as the existing spawnEditor path).
        let editURL: URL
        if isStructured {
            // Create temp file with a UUID name, O_EXCL, mode 0600.
            // EEXIST on the UUID path is surfaced as an error (no retry loop).
            let tmpDir = FileManager.default.temporaryDirectory
            let name = "moonswift-\(UUID().uuidString).lua"
            let url = tmpDir.appendingPathComponent(name)
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            if fd == -1 {
                let reason =
                    errno == EEXIST
                    ? "Temp file already exists: \(url.lastPathComponent)"
                    : "Cannot create temp file: \(String(cString: strerror(errno)))"
                channel.post(.writeBackFailed(.ioFailure(reason)))
                return
            }
            // CR-014: EINTR-safe full-count write(2) loop. A partial write (e.g.
            // EINTR on a large file) must be retried until all bytes are written
            // or a hard error is returned. `written < 0` alone misses the case
            // where write(2) returns fewer than `count` bytes without error.
            let fragmentData = Data(fragment.code.utf8)
            let writeOK = fragmentData.withUnsafeBytes { ptr -> Bool in
                guard let base = ptr.baseAddress, ptr.count > 0 else { return true }
                var sent = 0
                while sent < ptr.count {
                    let n = write(fd, base.advanced(by: sent), ptr.count - sent)
                    if n < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    sent += n
                }
                return true
            }
            close(fd)
            if !writeOK {
                // CR-017: remove the partially-written temp file before returning.
                try? FileManager.default.removeItem(at: url)
                channel.post(
                    .writeBackFailed(.ioFailure("Cannot write temp file: \(url.lastPathComponent)"))
                )
                return
            }
            editURL = url
        } else {
            editURL = fragment.provenance.file
        }

        // CR-017: defer deletion of the temp file on all structured-fragment exit
        // paths so the plain-text fragment content does not persist in $TMPDIR.
        // For whole .lua files `editURL == fragment.provenance.file`; removing it
        // would delete the source — guard with `isStructured` before removing.
        defer {
            if isStructured {
                try? FileManager.default.removeItem(at: editURL)
            }
        }

        // Skeleton path: if no lint service is injected, skip the pre-pass loop
        // and post synthetic success immediately (same skeleton contract as writeBack).
        guard let lint = lintService else {
            guard editStep(editURL) else { return }
            // CR-023 skeleton path: use fragment-derived SourceID, not state.selection.
            let fragmentID = sourceID(for: fragment, projectRoot: projectRoot)
            Task { [channel] in
                channel.post(.writeBackSucceeded(fragmentID))
            }
            return
        }

        // Syntax loop — ux-spec §7.3 §7:
        // Each iteration: park/suspend/spawn/resume (via spawnEditorAndWait),
        // read file, syntax pre-pass. On error: inject comment block and loop.
        // On success: break and dispatch write-back.
        var annotated = false
        var closedUnchanged = 0
        // The text without the block, as it was when the editor opened.
        var openedText = fragment.code
        while true {
            // No editor opened: spawnEditorAndWait has set the transient that says
            // why. Leave the file as it was.
            let openedData = try? Data(contentsOf: editURL)
            guard editStep(editURL) else {
                if annotated, !isStructured {
                    try? Data(openedText.utf8).write(to: editURL, options: .atomic)
                    channel.post(.writeBackSucceeded(sourceID(for: fragment, projectRoot: projectRoot)))
                }
                return
            }

            // Read the edited bytes from the temp file (or the source file).
            let editedText: String
            var blockKept = false
            do {
                var data = try Data(contentsOf: editURL)
                closedUnchanged = data == openedData ? closedUnchanged + 1 : 0
                // The block is MoonSwift's message, not part of the edit. A source
                // file loses it before anything below can end the round trip.
                if annotated, let clean = Self.removingBlock(from: data, opened: Data(openedText.utf8)) {
                    blockKept = true
                    data = clean
                    if !isStructured { try clean.write(to: editURL, options: .atomic) }
                }
                // Cap at structuredFileSizeLimit before the pre-pass.
                if data.count > structuredFileSizeLimit {
                    channel.post(.writeBackFailed(.ioFailure("Edited text exceeds size limit")))
                    return
                }
                // CR-002b: non-UTF-8 bytes must not silently become "" and
                // overwrite the source file with zero content. Surface the
                // encoding failure as .writeBackFailed(.ioFailure) instead.
                guard let text = String(data: data, encoding: .utf8) else {
                    channel.post(.writeBackFailed(.ioFailure("File is not valid UTF-8")))
                    return
                }
                editedText = text
            } catch {
                channel.post(
                    .writeBackFailed(
                        .ioFailure("Cannot read temp file: \(error.localizedDescription)"))
                )
                return
            }

            let blockDeleted = annotated && !blockKept

            // Syntax pre-pass.
            let prePassFrag = LuaSourceFragment(code: editedText, provenance: fragment.provenance)
            let diag = blockDeleted ? nil : lint.syntaxPrePass(prePassFrag)
            // Closed without saving: the user gave up, or the editor does not wait
            // (`code` without `-w`). Once an edit was saved it takes two in a row,
            // because the text of a field is lost with the temporary file.
            let cancelled = diag != nil && closedUnchanged >= (annotated ? 2 : 1)
            if let diag, !cancelled {
                // Error: inject normative comment block (ux-spec §7.3) at the top
                // of the temp file, then loop back to open the editor again.
                let commentBlock = Self.syntaxErrorCommentBlock(diag)
                let newText = Self.matchingLineEnds(of: editedText, in: commentBlock) + editedText
                do {
                    try Data(newText.utf8).write(to: editURL, options: .atomic)
                } catch {
                    channel.post(
                        .writeBackFailed(
                            .ioFailure("Cannot annotate temp file: \(error.localizedDescription)"))
                    )
                    return
                }
                annotated = true
                openedText = editedText
                // Loop: re-open the editor with the annotated file.
                continue
            }

            if cancelled {
                state.transient = TransientMessage(text: "Edit cancelled: the syntax error is still there.")
                tickSource.arm(interval: TickInterval.transientExpiry)
                if isStructured { return }
            }

            // CR-023: use fragment-derived SourceID, not state.selection.
            let fragmentID = sourceID(for: fragment, projectRoot: projectRoot)

            // Whole .lua file: the editor saved the source itself — only the
            // reload is left. It shows whatever is on disk, so a change made by
            // another program is neither hidden nor overwritten.
            guard isStructured else {
                channel.post(.writeBackSucceeded(fragmentID))
                return
            }

            // Syntax clean — dispatch WriteBackCoordinator.write on a background Task.
            // Editors end a file with a newline; a value that had none keeps none, as
            // in the nvim pane (NvimBufferText).
            let capturedText = Self.droppingAddedNewline(from: editedText, loaded: fragment.code)
            let capturedFragment = fragment
            Task { [channel] in
                let result = await WriteBackCoordinator.write(
                    fragment: capturedFragment,
                    editedText: capturedText,
                    projectRoot: projectRoot,
                    lintService: lint,
                    force: false,
                    acceptSyntaxErrors: blockDeleted
                )
                switch result.outcome {
                case .success:
                    channel.post(.writeBackSucceeded(fragmentID))
                case .syntaxPrePassBlocked(let diagnostic):
                    // Should not occur (pre-pass was clean above); surface anyway (CR-006).
                    channel.post(.writeBackBlocked(diagnostic))
                case .conflictDetected:
                    channel.post(
                        .conflictDetected(
                            fileURL: capturedFragment.provenance.file,
                            expectedHash: capturedFragment.provenance.contentHash,
                            editedText: capturedText
                        )
                    )
                case .spliceError(let err):
                    channel.post(.writeBackFailed(.spliceError(err)))
                case .validateReadableRejection(let rejection):
                    channel.post(.writeBackFailed(.validateReadableRejection(rejection)))
                case .ioFailure(let reason):
                    channel.post(.writeBackFailed(.ioFailure(reason)))
                }
            }
            return
        }
    }

    // MARK: Normative comment block

    /// Build the normative comment block injected at the top of a temp file when
    /// the syntax pre-pass fails (ux-spec §7.3, snapshot-tested exact format).
    ///
    /// Format (two lines, terminated by newline):
    /// ```lua
    /// -- SYNTAX ERROR: <message> (line N)
    /// -- Fix the error above, then save to continue. Delete this block to force-accept.
    /// ```
    static func syntaxErrorCommentBlock(_ diag: Diagnostic) -> String {
        // A Lua message quotes source text, which can span lines. The block must
        // stay two lines, or its rest would be read as code.
        let message = diag.message.split(whereSeparator: \.isNewline).joined(separator: " ")
        return blockMarks[0] + "\(message) (line \(diag.line))\n" + blockMarks[1]
            + " Delete this block to force-accept.\n"
    }

    /// `saved` without the injected comment block, or `nil` when both of its lines
    /// are gone. `opened` is the text the block was put on.
    ///
    /// Each line is found by its fixed beginning and cut from there to the end of
    /// the line, so a line the user typed into still counts as the block, and code
    /// in front of it stays. A source may hold such a line of its own: it is left
    /// alone, because `opened` then holds it too. Works on bytes, so that line ends
    /// and invalid UTF-8 pass through.
    static func removingBlock(from saved: Data, opened: Data) -> Data? {
        var text = saved
        var found = false
        for mark in blockMarks.map({ Data($0.utf8) }) {
            guard occurrences(of: mark, in: saved) > occurrences(of: mark, in: opened),
                let start = text.range(of: mark)?.lowerBound
            else { continue }
            found = true
            let lineStart = text[..<start].lastIndex(of: 0x0A).map { $0 + 1 } ?? text.startIndex
            var end = text[start...].firstIndex(of: 0x0A) ?? text.endIndex
            let onlyBlanksBefore = text[lineStart..<start].allSatisfy { $0 == 0x20 || $0 == 0x09 }
            if onlyBlanksBefore {
                if end < text.endIndex { end += 1 }
                text.removeSubrange(lineStart..<end)
            } else {
                if text[end - 1] == 0x0D { end -= 1 }
                text.removeSubrange(start..<end)
            }
        }
        return found ? text : nil
    }

    /// The fixed beginnings of the two lines of the comment block.
    private static let blockMarks = [
        "-- SYNTAX ERROR: ", "-- Fix the error above, then save to continue.",
    ]

    private static func occurrences(of mark: Data, in text: Data) -> Int {
        var count = 0
        var rest = text.startIndex..<text.endIndex
        while let hit = text.range(of: mark, in: rest) {
            count += 1
            rest = hit.upperBound..<text.endIndex
        }
        return count
    }

    /// `text` without its final line end (LF or CRLF) when `loaded` had none.
    static func droppingAddedNewline(from text: String, loaded: String) -> String {
        guard loaded.utf8.last != 0x0A, text.utf8.last == 0x0A else { return text }
        var bytes = text.utf8.dropLast()
        if bytes.last == 0x0D, loaded.utf8.last != 0x0D { bytes = bytes.dropLast() }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// `block` with CRLF line ends when `text` uses them, so that the file does not
    /// end up with both.
    private static func matchingLineEnds(of text: String, in block: String) -> String {
        guard let end = text.utf8.firstIndex(of: 0x0A), end != text.utf8.startIndex,
            text.utf8[text.utf8.index(before: end)] == 0x0D
        else { return block }
        return block.split(separator: "\n").map { $0 + "\r\n" }.joined()
    }

    // MARK: Editor spawn

    /// Execute the full $EDITOR handshake for the given file URL.
    ///
    /// Sequence (ARCHITECTURE.md §5.2, ffi-boundary.md §EDITOR suspend/resume):
    /// 1. Park the pump — blocks until the pump acknowledges (≤ 50 ms).
    ///    No input-class shim call is in flight after this returns.
    /// 2. Suspend the terminal (leave alt screen, restore termios).
    /// 3. Spawn `$EDITOR <path>` — direct exec, no shell interpretation.
    /// 4. Wait for the editor process to exit (any exit code is accepted).
    /// 5. Resume the terminal (raw mode, alt screen).
    /// 6. Unpark the pump.
    ///
    /// CR-011 / ARCHITECTURE.md §7.3: `$EDITOR` is split on whitespace so that
    /// `"code -w"` launches `code` with leading arg `-w`. The first component must
    /// be an absolute path — no PATH lookup, no shell, no injection.
    ///
    /// If `$EDITOR` is not set or fails validation: posts a transient and returns
    /// without touching the pump or the terminal.
    ///
    /// Must be called from the UI thread (render/terminal-class).
    ///
    /// - Returns: `true` when the editor ran and exited; `false` when none was
    ///   opened.
    @discardableResult
    func spawnEditorAndWait(url: URL) -> Bool {
        // Guard: $EDITOR must be set. The exact transient string is normative
        // (ux-spec.md §6.4 — "No $EDITOR" entry).
        guard let editor = ProcessInfo.processInfo.environment["EDITOR"],
            !editor.isEmpty
        else {
            let msg = "$EDITOR is not set. Set it to open the project file."
            state.transient = TransientMessage(text: msg)
            tickSource.arm(interval: TickInterval.transientExpiry)
            return false
        }

        // Split on whitespace; validate the binary component is an absolute path.
        let editorComponents = editor.split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init)
        guard let editorBinary = editorComponents.first else {
            state.transient = TransientMessage(text: "$EDITOR is empty after trimming.")
            tickSource.arm(interval: TickInterval.transientExpiry)
            return false
        }
        guard editorBinary.hasPrefix("/") else {
            state.transient = TransientMessage(text: "$EDITOR must be an absolute path.")
            tickSource.arm(interval: TickInterval.transientExpiry)
            return false
        }
        let editorURL = URL(fileURLWithPath: editorBinary)
        guard FileManager.default.fileExists(atPath: editorURL.path),
            FileManager.default.isExecutableFile(atPath: editorURL.path)
        else {
            state.transient = TransientMessage(
                text: "$EDITOR '\(editorURL.lastPathComponent)' is not executable.")
            tickSource.arm(interval: TickInterval.transientExpiry)
            return false
        }
        // Leading args from the EDITOR value (e.g. ["-w"] for "code -w").
        let editorLeadingArgs = Array(editorComponents.dropFirst())

        // 1. Park the pump.
        pump.parkAndWait()

        // 2. Suspend the terminal (TTY-gated).
        if let suspender {
            do {
                try suspender.suspend()
            } catch {
                pump.unparkAfterResume()
                return false
            }
        }

        // 3 + 4. Spawn the editor: binary + leading args + file path.
        let process = Process()
        process.executableURL = editorURL
        process.arguments = editorLeadingArgs + [url.path]
        var editorRan = false
        do {
            try process.run()
            process.waitUntilExit()
            editorRan = true
        } catch {
            // Editor could not be launched — say so, then resume.
            state.transient = TransientMessage(
                text: "$EDITOR '\(editorURL.lastPathComponent)' could not be started.")
            tickSource.arm(interval: TickInterval.transientExpiry)
        }

        // 5. Resume the terminal (TTY-gated).
        if let suspender {
            do { try suspender.resume() } catch {}
        }

        // 6. Unpark the pump.
        pump.unparkAfterResume()
        return editorRan
    }

    // MARK: Clipboard

    /// Write `text` to the system clipboard by piping it through `pbcopy`.
    ///
    /// macOS-only (`pbcopy` is a standard utility). Failure is silently swallowed
    /// — clipboard is a best-effort feature. Must be called from the UI thread.
    func yankToPasteboard(_ text: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pbcopy")
        let pipe = Pipe()
        process.standardInput = pipe
        do {
            try process.run()
            if let data = text.data(using: .utf8) {
                pipe.fileHandleForWriting.write(data)
            }
            pipe.fileHandleForWriting.closeFile()
            process.waitUntilExit()
        } catch {
            // pbcopy unavailable or failed — silent no-op.
        }
    }
}
