// File: Tests/MoonSwiftTUITests/LuaLSNotificationFilterTests.swift
// Location: MoonSwiftTUITests/
// Role: Only notifications unknown to the LSP library are dropped from the
//       server's output, however the bytes are split into chunks.
// Upstream: LuaLSNotificationFilter.swift

import Foundation
import Testing

@testable import MoonSwiftTUI

@Suite("LuaLS notification filter")
struct LuaLSNotificationFilterTests {

    private let hello = frame(#"{"jsonrpc":"2.0","method":"$/hello","params":["é"]}"#)
    private let diagnostics = frame(
        #"{"jsonrpc":"2.0","method":"textDocument/publishDiagnostics","params":{}}"#)
    private let response = frame(#"{"jsonrpc":"2.0","id":1,"result":null}"#)
    private let customRequest = frame(#"{"jsonrpc":"2.0","id":2,"method":"$/custom"}"#)

    private static func frame(_ json: String) -> Data {
        Data("Content-Length: \(json.utf8.count)\r\n\r\n\(json)".utf8)
    }

    @Test("Unknown notifications are dropped, everything else is kept")
    func dropsUnknown() {
        var filter = LuaLSNotificationFilter()
        #expect(
            filter.filter(hello + response + hello + diagnostics + customRequest)
                == response + diagnostics + customRequest)
    }

    @Test("The result does not depend on the chunks", arguments: [1, 7, 50])
    func anyChunkSize(size: Int) {
        let stream = diagnostics + hello + response
        var filter = LuaLSNotificationFilter()
        var output = Data()
        for start in stride(from: 0, to: stream.count, by: size) {
            output += filter.filter(Data(stream[start..<min(start + size, stream.count)]))
        }
        #expect(output == diagnostics + response)
    }

    @Test("Other headers are kept with their message")
    func otherHeaders() {
        let json = #"{"id":1}"#
        let message = Data(
            "Content-Type: x\r\ncontent-length: \(json.utf8.count)\r\n\r\n\(json)".utf8)
        var filter = LuaLSNotificationFilter()
        #expect(filter.filter(message) == message)
    }

    @Test("Unreadable framing passes through unchanged")
    func unreadableFraming() {
        let broken = Data("Content-Length: x\r\n\r\n{}".utf8)
        var filter = LuaLSNotificationFilter()
        #expect(filter.filter(broken) == broken)
        #expect(filter.filter(hello) == hello)
    }
}
