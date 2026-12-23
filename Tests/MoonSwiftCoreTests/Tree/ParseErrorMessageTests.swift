// File: Tests/MoonSwiftCoreTests/Tree/ParseErrorMessageTests.swift
// Location: MoonSwiftCoreTests/Tree/
// Role: A malformed source says what is wrong and where, on one line.
// Upstream: ParseErrorMessage.swift, TreeDecoderJSON.swift

import Foundation
import Testing

@testable import MoonSwiftCore

@Suite("Parse error messages")
struct ParseErrorMessageTests {

    private func message(_ decode: () throws -> TreeValue) -> String {
        do {
            _ = try decode()
            return "no error"
        } catch {
            return error.localizedDescription
        }
    }

    @Test("TOML")
    func toml() {
        #expect(
            message { try decodeTOML("a = 1\nx = = 1") }
                == "Error while parsing value: could not determine value type, line 2")
    }

    @Test("YAML")
    func yaml() {
        #expect(
            message { try decodeYAML("a: 1\nx: [1,\ny: }") }
                == "while parsing a flow node: did not find expected node content, line 3")
    }

    @Test("Duplicate YAML key")
    func duplicateKey() {
        #expect(message { try decodeYAML("b: 1\na: 1\na: 2") } == "duplicate key \"a\", line 2")
    }

    @Test("JSON")
    func json() {
        #expect(message { try decodeJSON("{\"x\": }") } == "unexpected character '}' at offset 6")
    }

    @Test("A missing YAML document")
    func missingDocument() {
        #expect(
            message { try decodeYAML("a: 1", document: 3) }
                == "document 3 requested but only 1 available")
    }
}
