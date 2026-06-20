// File: Tests/MoonSwiftTUITests/Nvim/NvimRealSpawnTests.swift
// Location: Tests/MoonSwiftTUITests/Nvim/
// Role: Integration tests that exercise the REAL nvim spawn + RPC round-trip
//       (no SessionOverride / FakeNvimServer). All other nvim tests inject a
//       fake pipe pair and never fork a real nvim, so the production
//       probe → spawn → attachPipes → request path was previously untested.
//       These reproduce the "Connecting…" stall observed in a real terminal.
//
// Gated on a real nvim being installed (probe() != nil) so CI without nvim
// skips cleanly.

import Foundation
import RatatuiKit
import Testing

@testable import MoonSwiftCore
@testable import MoonSwiftTUI

@Suite("Nvim real-spawn RPC round-trip (integration)")
struct NvimRealSpawnTests {

    static let nvimAvailable = NvimProcessSupervisor.probe() != nil

    /// The lowest-level repro: fork real nvim, attach the real pipes, and send
    /// one `nvim_ui_attach` request. If the response is never delivered the
    /// request suspends forever — the timeout task wins and `didReturn` is false.
    @Test(
        "real nvim responds to nvim_ui_attach within 8s",
        .enabled(if: nvimAvailable)
    )
    func realUiAttachRoundTrip() async throws {
        let probe = try #require(NvimProcessSupervisor.probe())
        let supervisor = NvimProcessSupervisor()
        try supervisor.spawn(path: probe.path) { _ in }
        let stdinPipe = try #require(supervisor.stdinPipe)
        let stdoutPipe = try #require(supervisor.stdoutPipe)

        let rpc = NvimRPCClient()
        await rpc.attachPipes(stdin: stdinPipe, stdout: stdoutPipe)

        let didReturn = await withThrowingTaskGroup(of: Bool.self) { group -> Bool in
            group.addTask {
                try await rpc.request(
                    method: "nvim_ui_attach",
                    params: [
                        .int(80), .int(24),
                        .map([.string("ext_linegrid"): .bool(true)]),
                    ],
                    responseDecoder: { _ in true }
                )
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 8_000_000_000)
                return false
            }
            let first = (try? await group.next()) ?? false
            group.cancelAll()
            return first ?? false
        }

        // Teardown: EOF the reader, join it, kill nvim.
        stdoutPipe.fileHandleForWriting.closeFile()
        rpc.shutdownReader()
        supervisor.teardown()

        #expect(didReturn, "nvim_ui_attach must return within 8s (stall otherwise)")
    }

    /// The full production path: EditorBridge.spawn with NO override against real
    /// nvim. Reproduces the exact sequence the app runs on `<C-e>` and asserts
    /// `.nvimReady` is posted (rather than stalling at "Connecting…").
    @Test(
        "real EditorBridge.spawn posts nvimReady within 8s",
        .enabled(if: nvimAvailable)
    )
    func realEditorBridgeSpawnPostsReady() async throws {
        let path = "/tmp/moonswift_realspawn_\(UUID().uuidString).lua"
        try "return 1\n".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let channel = EventChannel()
        let fragment = makeLuaFragment(at: path)

        let spawnTask = Task {
            await EditorBridge.spawn(fragment: fragment, rect: testRect, channel: channel)
        }

        var outcome = "TIMEOUT"
        let deadline = Date().addingTimeInterval(8.0)
        poll: while Date() < deadline {
            for ev in channel.drainAll() {
                switch ev {
                case .nvimReady:
                    outcome = "READY"
                    break poll
                case .nvimUnavailable(let reason):
                    outcome = "UNAVAILABLE: \(reason)"
                    break poll
                default:
                    break
                }
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        spawnTask.cancel()
        _ = await spawnTask.value

        #expect(outcome == "READY", "expected nvimReady, got \(outcome)")
    }
}
