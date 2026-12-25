// File: Tests/MoonSwiftTUITests/TickSourceTests.swift
// Location: MoonSwiftTUITests/
// Role: Tests for TickSource — arm/disarm lifecycle, interval replacement, and
//       flood guard via the AppDriver. No FFI linked.
// Upstream: TickSource.swift, EventChannel.swift
// Downstream: (test target)

import Foundation
import Testing

@testable import MoonSwiftTUI

// MARK: - TickSource tests

@Suite("TickSource")
struct TickSourceTests {

    @Test("armed TickSource posts tick events at the given interval")
    func armedTickPosts() {
        let channel = EventChannel()
        let tick = TickSource(channel: channel)

        // Arm at a short interval for testing.
        tick.arm(interval: .milliseconds(50))

        #expect(waitForTicks(2, on: channel), "Armed TickSource must keep posting ticks")
        tick.stop()
    }

    @Test("disarmed TickSource stops posting ticks")
    func disarmedTickStops() {
        let channel = EventChannel()
        let tick = TickSource(channel: channel)

        // Arm briefly, then disarm.
        tick.arm(interval: .milliseconds(40))
        Thread.sleep(forTimeInterval: 0.05)
        tick.disarm()

        // Drain any events accumulated before disarm (non-blocking — there may
        // be none if no tick fired in the brief armed window).
        _ = channel.drainAll()

        // Wait another window — no new ticks should arrive.
        Thread.sleep(forTimeInterval: 0.1)
        tick.stop()

        // The channel should be empty (or have only ticks from the very brief
        // race window around disarm — we accept up to 1).
        // We post a sentinel then drain: if only the sentinel appears, the tick
        // was cleanly stopped.
        channel.post(.appStarted)
        let events = channel.waitAndDrainAll()
        let ticksAfterDisarm = events.filter {
            if case .tick = $0 { return true }
            return false
        }.count
        #expect(ticksAfterDisarm <= 1, "Disarmed TickSource must not post ticks (at most 1 race tick accepted)")
    }

    @Test("startTick always replaces the current interval")
    func startTickReplacesInterval() {
        let channel = EventChannel()
        let tick = TickSource(channel: channel)

        // The first interval outlasts the wait below, so ticks can only come
        // from the second one, however slow the machine is.
        tick.arm(interval: .seconds(60))
        Thread.sleep(forTimeInterval: 0.01)
        tick.arm(interval: .milliseconds(50))

        #expect(
            waitForTicks(2, on: channel),
            "Re-arming at 50ms must replace the 60s interval already being waited for")
        tick.stop()
    }

    @Test("stop terminates the background thread cleanly")
    func stopTerminatesCleanly() {
        let channel = EventChannel()
        let tick = TickSource(channel: channel)
        tick.arm(interval: .milliseconds(50))
        Thread.sleep(forTimeInterval: 0.06)

        // stop() should return promptly — it signals the condition variable.
        // The 1s bound is generous for CI-runner scheduling jitter; the test
        // distinguishes "returns promptly" from "hangs", not exact latency.
        let before = Date()
        tick.stop()
        let elapsed = Date().timeIntervalSince(before)
        #expect(elapsed < 1.0, "stop() must signal the background thread promptly (1s bound)")
    }

    /// Waits until `count` ticks have arrived; false if they have not within
    /// 10 s. Returns as soon as they do, so the limit costs nothing on success.
    private func waitForTicks(_ count: Int, on channel: EventChannel) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 10)
        var seen = 0
        while seen < count, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
            seen +=
                channel.drainAll().filter {
                    if case .tick = $0 { return true }
                    return false
                }.count
        }
        return seen >= count
    }
}
