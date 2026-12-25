// File: Sources/MoonSwiftTUI/Nvim/NvimRPCClient+Ordering.swift
// Location: Sources/MoonSwiftTUI/Nvim/
// Role: Keeps NvimRPCClient traffic in order, in both directions.
//
//       Starting one unstructured Task per message gives no ordering guarantee:
//       the tasks may enter the actor in any order. That corrupts the grid
//       (redraw events must be applied in sequence) and scrambles typed text.
//       Each direction therefore has one AsyncStream, filled synchronously by
//       its producer and emptied by a single consumer task.
//
// Relationships:
//   ← NvimRPCClient.swift: stores both streams; attachPipes starts the consumers
//   ← NvimRPCClient+Reader.swift: yields decoded messages, finishes on EOF
//   ← AppDriver+NvimEffects.swift: enqueueNotify for keys, paste, resize, detach

import Foundation
import MoonSwiftCore

/// One queued outbound notification.
struct NvimOutboundNotification: Sendable {
    let method: String
    let params: [MessagePackValue]
    /// Called once the frame has been written, or dropped on a closed pipe.
    let completion: (@Sendable () -> Void)?
}

extension NvimRPCClient {

    /// Queue a notification without waiting. Calls made one after the other
    /// from the same thread are sent in that order.
    ///
    /// After the connection has closed the notification is dropped, and
    /// `completion` still runs.
    nonisolated func enqueueNotify(
        method: String,
        params: [MessagePackValue],
        completion: (@Sendable () -> Void)? = nil
    ) {
        let item = NvimOutboundNotification(method: method, params: params, completion: completion)
        if case .terminated = outbound.continuation.yield(item) {
            completion?()
        }
    }

    /// Start the two consumer tasks. Called once, from `attachPipes`.
    ///
    /// Both end when the reader observes EOF: it finishes `inbound`, whose
    /// consumer then closes the connection and finishes `outbound`.
    func startConsumers() {
        Task {
            for await message in inbound.stream { deliver(message) }
            readerDidObserveEOF()
            outbound.continuation.finish()
        }
        Task {
            for await item in outbound.stream {
                await notify(method: item.method, params: item.params)
                item.completion?()
            }
        }
    }
}
