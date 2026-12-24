// File: Tests/MoonSwiftTUITests/LintFailureTests.swift
// Location: Tests/MoonSwiftTUITests/
// Role: A lint pass that fails must say so (ux-spec §4.2 "Lint engine error").
//       An empty result would read as "this file has no problems".

import Foundation
import Testing

@testable import MoonSwiftCore
@testable import MoonSwiftTUI

@Suite("Lint failure")
struct LintFailureTests {

    /// The message of the event the driver posts for `error`, or nil when it
    /// posts another kind of event.
    private func message(for error: any Error) -> String? {
        guard case .lintEngineFailed(let message) = AppDriver.lintFailureEvent(for: error) else {
            return nil
        }
        return message
    }

    @Test("A failed pass is reported with its reason")
    func failureKeepsReason() {
        // Without the "Lint engine error:" prefix, which the renderer adds.
        #expect(message(for: LintServiceError.engineFailed("module not found")) == "module not found")
        #expect(message(for: LintServiceError.engineNotReady)?.contains("not ready") == true)
    }
}
