// File: Tests/MoonSwiftTUITests/Nvim/NvimLiveSessionTests.swift
// Location: Tests/MoonSwiftTUITests/Nvim/
// Role: Integration tests that run a REAL nvim through EditorBridge.spawn and
//       feed the resulting events through the reducer, asserting on what the
//       user sees (the grid) and on what `:w` would save (the buffer).
//
//       Regression cover for issue #26: the pane stayed at "Connecting…"
//       because no "redraw" handler was registered, which no test with a fake
//       server could notice — the fake never sends a redraw.
//
// Gated on a real nvim being installed so CI without nvim skips cleanly.

import Foundation
import RatatuiKit
import Testing

@testable import MoonSwiftCore
@testable import MoonSwiftTUI

/// A live nvim session plus the app state its events have been reduced into.
private final class LiveSession {
    let channel = EventChannel()
    var state = AppState(focus: .nvimSpawning, terminalSize: TerminalSize(cols: 120, rows: 40))
    var session: NvimSession?
    var writeRequests = 0

    /// Reduce queued events until `condition` holds; false on timeout.
    func pump(timeout: Double = 8.0, until condition: (LiveSession) -> Bool) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            for event in channel.drainAll() {
                if case .nvimReady(let ready) = event { session = ready }
                if case .nvimWriteRequested = event { writeRequests += 1 }
                (state, _) = reduce(state, event)
            }
            if condition(self) { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    /// Spawn a real nvim on `fragment` and wait for the session.
    func start(_ fragment: LuaSourceFragment) async throws -> NvimSession {
        await EditorBridge.spawn(fragment: fragment, rect: testRect, channel: channel)
        _ = await pump { $0.session != nil }
        return try #require(session)
    }

    func row(_ index: Int) -> String {
        guard let grid = state.nvimGrid, index < grid.cells.count else { return "" }
        return grid.cells[index].map(\.text).joined()
    }

    func bufferLines() async throws -> [String] {
        let rpc = try #require(session).rpc
        return try await rpc.request(
            method: "nvim_buf_get_lines",
            params: [.int(0), .int(0), .int(-1), .bool(false)]
        ) { value in
            guard case .array(let lines) = value else { return [] }
            return lines.compactMap { if case .string(let line) = $0 { line } else { nil } }
        }
    }

    func stop() {
        guard let session else { return }
        session.supervisor.stdoutPipe?.fileHandleForWriting.closeFile()
        session.rpc.shutdownReader()
        session.supervisor.teardown()
    }
}

@Suite("Nvim live session (integration, issue #26)", .serialized)
struct NvimLiveSessionTests {

    static let nvimAvailable = NvimProcessSupervisor.probe() != nil

    @Test("the file's text reaches the grid after spawn", .enabled(if: nvimAvailable))
    func gridShowsFileText() async throws {
        let live = LiveSession()
        defer { live.stop() }
        _ = try await live.start(makeLuaFragment(at: "/tmp/moonswift-live-grid.lua"))

        let shown = await live.pump { $0.row(0).hasPrefix("return 1") }
        #expect(shown, "row 0 is '\(live.row(0))', grid nil: \(live.state.nvimGrid == nil)")
        #expect(live.state.nvimGrid?.width == Int(testRect.width))
        #expect(live.state.nvimGrid?.height == Int(testRect.height))
    }

    @Test("a whole .lua file is seeded with its content, unmodified", .enabled(if: nvimAvailable))
    func wholeFileSeedsContent() async throws {
        let live = LiveSession()
        defer { live.stop() }
        let session = try await live.start(makeLuaFragment(at: "/tmp/moonswift-live-seed.lua"))

        // An empty buffer here means `:w` would overwrite the file with nothing.
        #expect(try await live.bufferLines() == ["return 1"])
        for (option, expected) in [
            ("modified", MessagePackValue.bool(false)), ("filetype", .string("lua")),
        ] {
            let value = try await session.rpc.request(
                method: "nvim_buf_get_option",
                params: [.int(0), .string(option)]
            ) { $0 }
            #expect(value == expected, "\(option)")
        }
    }

    @Test("a structured fragment is seeded with its content", .enabled(if: nvimAvailable))
    func structuredFragmentSeedsContent() async throws {
        let live = LiveSession()
        defer { live.stop() }
        _ = try await live.start(makeStructuredFragment(code: "local a = 1\nreturn a"))
        #expect(try await live.bufferLines() == ["local a = 1", "return a"])
    }

    @Test("undo right after opening does not empty the buffer", .enabled(if: nvimAvailable))
    func undoKeepsSeed() async throws {
        let live = LiveSession()
        defer { live.stop() }
        let session = try await live.start(makeStructuredFragment(code: "return 7"))
        _ = try await session.rpc.request(method: "nvim_command", params: [.string("silent! undo")]) { _ in }
        #expect(try await live.bufferLines() == ["return 7"])
    }

    @Test("fast typing arrives in order, in the buffer and on the grid", .enabled(if: nvimAvailable))
    func typingKeepsOrder() async throws {
        let live = LiveSession()
        defer { live.stop() }
        let session = try await live.start(makeStructuredFragment(code: ""))

        let typed = (0..<60).map { String($0 % 10) }.joined()
        for key in ["i"] + typed.map(String.init) + ["<Esc>"] {
            session.rpc.enqueueNotify(method: "nvim_input", params: [.string(key)])
        }
        let shown = await live.pump { $0.row(0).hasPrefix(typed) }
        #expect(shown, "row 0 is '\(live.row(0))'")
        #expect(try await live.bufferLines() == [typed])
    }

    @Test(":w asks MoonSwift to write", .enabled(if: nvimAvailable))
    func colonWRequestsWrite() async throws {
        let live = LiveSession()
        defer { live.stop() }
        // The file must exist: nvim refuses `:w` (E13) on a buffer that was only
        // named after an existing file.
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("moonswift-live-\(UUID().uuidString).lua")
        try Data("return 1\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let session = try await live.start(makeLuaFragment(at: file.path))
        session.rpc.enqueueNotify(method: "nvim_input", params: [.string(":w<CR>")])
        let requested = await live.pump { $0.writeRequests == 1 }
        let lastRow = live.row(Int(testRect.height) - 1)
        #expect(requested, "last row: \(lastRow)")
    }

    @Test(":w in a structured fragment asks MoonSwift to write", .enabled(if: nvimAvailable))
    func colonWRequestsWriteStructured() async throws {
        let live = LiveSession()
        defer { live.stop() }
        let session = try await live.start(makeStructuredFragment())
        session.rpc.enqueueNotify(method: "nvim_input", params: [.string(":w<CR>")])
        let requested = await live.pump { $0.writeRequests == 1 }
        let lastRow = live.row(Int(testRect.height) - 1)
        #expect(requested, "last row: \(lastRow)")
    }
}
