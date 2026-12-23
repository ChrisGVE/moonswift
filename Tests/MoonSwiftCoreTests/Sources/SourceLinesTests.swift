// File: Tests/MoonSwiftCoreTests/Sources/SourceLinesTests.swift
// Location: MoonSwiftCoreTests/Sources/
// Role: A fragment's lines, for each kind of line end.
// Upstream: FragmentProvenance.swift

import Testing

@testable import MoonSwiftCore

@Suite("Source lines")
struct SourceLinesTests {

    @Test(
        "Lines are split at each line feed",
        arguments: [
            ("", [""]),
            ("a", ["a"]),
            ("a\nb", ["a", "b"]),
            ("a\n", ["a", ""]),
            ("\n\n", ["", "", ""]),
            ("a\r\nb", ["a\r", "b"]),
            ("é\n\u{301}b", ["é", "\u{301}b"]),
        ])
    func split(text: String, expected: [String]) {
        #expect(sourceLines(text).map(String.init) == expected)
    }
}
