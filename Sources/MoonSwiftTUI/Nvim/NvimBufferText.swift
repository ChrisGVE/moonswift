// File: Sources/MoonSwiftTUI/Nvim/NvimBufferText.swift
// Location: Sources/MoonSwiftTUI/Nvim/
// Role: Converts between fragment text and nvim buffer lines, so that opening
//       and saving without an edit gives back the same text.
//
// Relationships:
//   ← EditorBridge.swift: seeds the buffer with `lines(for:)`
//   ← AppDriver+NvimEffects.swift: rebuilds the text to save with `text(from:for:)`

import Foundation
import MoonSwiftCore

/// Fragment text ↔ nvim buffer lines.
///
/// - A whole `.lua` file follows nvim's own rule: the final newline ends the
///   last line, is not shown as an empty line, and is always written back.
/// - A structured fragment is a string value, so its text is kept exactly: a
///   final newline is an empty last line, and none is added on save.
enum NvimBufferText {

    static func lines(for fragment: LuaSourceFragment) -> [String] {
        var lines = fragment.code.components(separatedBy: "\n")
        if isWholeFile(fragment), lines.count > 1, lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    static func text(from lines: [String], for fragment: LuaSourceFragment) -> String {
        let text = lines.joined(separator: "\n")
        return isWholeFile(fragment) ? text + "\n" : text
    }

    private static func isWholeFile(_ fragment: LuaSourceFragment) -> Bool {
        fragment.provenance.jsonpath == nil
    }
}
