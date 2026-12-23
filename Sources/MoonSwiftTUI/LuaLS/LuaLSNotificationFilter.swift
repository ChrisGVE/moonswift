// File: Sources/MoonSwiftTUI/LuaLS/LuaLSNotificationFilter.swift
// Folder: Sources/MoonSwiftTUI/LuaLS/
// Role: Drops the server notifications that the LSP library does not know.
//       lua-language-server sends its own `$/hello` at startup, and
//       JSONRPCServerConnection reports each unknown notification with
//       `print`, which writes over the TUI. LSP lets a client ignore them.
//
// Upstream: LuaLSProcess (feeds the child's stdout)
// Downstream: LuaLSProcess.dataChannel → JSONRPCServerConnection

import Foundation
import LanguageServerProtocol

/// Removes unknown notifications from a stream of `Content-Length` framed
/// JSON-RPC messages; every other byte passes through unchanged.
struct LuaLSNotificationFilter {

    private static let headerEnd = Data("\r\n\r\n".utf8)

    /// Bytes received but not yet returned: at most one incomplete message.
    private var pending = Data()
    /// Set when the framing cannot be read; from then on nothing is filtered.
    private var passesThrough = false

    /// Adds `chunk` and returns the complete messages to deliver.
    mutating func filter(_ chunk: Data) -> Data {
        guard !passesThrough else { return chunk }
        pending.append(chunk)

        var output = Data()
        while let header = pending.range(of: Self.headerEnd) {
            guard let length = Self.contentLength(in: pending[..<header.lowerBound]) else {
                passesThrough = true
                output.append(pending)
                pending = Data()
                return output
            }
            guard pending.endIndex - header.upperBound >= length else { break }
            let end = header.upperBound + length
            if !Self.isUnknownNotification(pending[header.upperBound..<end]) {
                output.append(pending[..<end])
            }
            pending = Data(pending[end...])
        }
        return output
    }

    private static func contentLength(in header: Data) -> Int? {
        for line in String(decoding: header, as: UTF8.self).components(separatedBy: "\r\n") {
            let field = line.split(separator: ":", maxSplits: 1)
            guard field.count == 2, field[0].lowercased() == "content-length" else { continue }
            guard let length = Int(field[1].trimmingCharacters(in: .whitespaces)), length >= 0
            else { return nil }
            return length
        }
        return nil
    }

    private struct Envelope: Decodable {
        let method: String?
        let hasID: Bool

        private enum CodingKeys: String, CodingKey { case method, id }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            method = try values.decodeIfPresent(String.self, forKey: .method)
            hasID = values.contains(.id)
        }
    }

    private static func isUnknownNotification(_ message: Data) -> Bool {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: message),
            let method = envelope.method, !envelope.hasID
        else { return false }
        return ServerNotification.Method(rawValue: method) == nil
    }
}
