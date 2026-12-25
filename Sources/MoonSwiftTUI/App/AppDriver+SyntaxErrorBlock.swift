// File: Sources/MoonSwiftTUI/App/AppDriver+SyntaxErrorBlock.swift
// Location: MoonSwiftTUI/App/
// Role: The two-line comment block that the $EDITOR fallback puts on top of a
//       text with a syntax error (ux-spec §7.3 step 7): building it, and taking
//       it out of what the user saved. Pure functions, no driver state.
//
// Upstream: AppDriver+EditorEffects.swift (spawnEditorFallbackAndWait)
// Downstream: Diagnostic (MoonSwiftCore)

import Foundation
import MoonSwiftCore

extension AppDriver {

    /// Build the normative comment block injected at the top of a temp file when
    /// the syntax pre-pass fails (ux-spec §7.3, snapshot-tested exact format).
    ///
    /// Format (two lines, terminated by newline):
    /// ```lua
    /// -- SYNTAX ERROR: <message> (line N)
    /// -- Fix the error above, then save to continue. Delete this block to force-accept.
    /// ```
    static func syntaxErrorCommentBlock(_ diag: Diagnostic) -> String {
        // A Lua message quotes source text, which can span lines. The block must
        // stay two lines, or its rest would be read as code.
        let message = diag.message.split(whereSeparator: \.isNewline).joined(separator: " ")
        return blockMarks[0] + "\(message) (line \(diag.line))\n" + blockMarks[1]
            + " Delete this block to force-accept.\n"
    }

    /// As many empty lines as the comment block has lines.
    static let blockLinesPlaceholder = "\n\n"

    /// `block` with CRLF line ends when `text` uses them, so that the file does not
    /// end up with both.
    static func matchingLineEnds(of text: String, in block: String) -> String {
        guard let end = text.utf8.firstIndex(of: 0x0A), end != text.utf8.startIndex,
            text.utf8[text.utf8.index(before: end)] == 0x0D
        else { return block }
        return block.split(separator: "\n").map { $0 + "\r\n" }.joined()
    }

    /// `saved` without the injected comment `block`, or `nil` when both of its lines
    /// are gone. `opened` is the text the block was put on.
    ///
    /// A line that is still complete is cut exactly, because text behind it may be
    /// code that was joined onto it. A line the user typed into still counts as the
    /// block: it is found by its fixed beginning and cut to the end of the line.
    /// Code in front of a line always stays. A source may hold such lines of its
    /// own: they are left alone, because `opened` then holds them too. Works on
    /// bytes, so that line ends and invalid UTF-8 pass through.
    static func removingBlock(_ block: String, from saved: Data, opened: Data) -> Data? {
        var text = saved
        // Where the line before was cut: the next block line may start right there.
        var cut: Data.Index?
        for (line, mark) in zip(block.split(separator: "\n"), blockMarks) {
            let line = Data(line.utf8)
            let mark = Data(mark.utf8)
            let start: Data.Index
            if occurrences(of: line, in: saved) > occurrences(of: line, in: opened),
                let hit = text.range(of: line)
            {
                start = hit.lowerBound
            } else if let cut, text[cut...].starts(with: mark) {
                // The same line of an older block may have been deleted, so that
                // the count did not rise. This one follows the line just found.
                start = cut
            } else if occurrences(of: mark, in: saved) > occurrences(of: mark, in: opened),
                let hit = text.range(of: mark)
            {
                start = hit.lowerBound
            } else {
                continue
            }
            let isComplete = text[start...].starts(with: line)
            let range = blockLineRange(in: text, from: start, completeLength: isComplete ? line.count : nil)
            text.removeSubrange(range)
            cut = range.lowerBound
        }
        return cut == nil ? nil : text
    }

    /// What to cut for the block line that begins at `start`. The whole line goes,
    /// with its line end, unless code stands in front of the block line or behind a
    /// complete one (`completeLength` bytes long).
    private static func blockLineRange(
        in text: Data, from start: Data.Index, completeLength: Int?
    ) -> Range<Data.Index> {
        let isBlank: (UInt8) -> Bool = { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
        let lineStart = text[..<start].lastIndex(of: 0x0A).map { $0 + 1 } ?? text.startIndex
        let lineEnd = text[start...].firstIndex(of: 0x0A) ?? text.endIndex
        let codeBefore = !text[lineStart..<start].allSatisfy(isBlank)
        if let completeLength, !text[(start + completeLength)..<lineEnd].allSatisfy(isBlank) {
            return (codeBefore ? start : lineStart)..<(start + completeLength)
        }
        if codeBefore {
            return start..<(text[lineEnd - 1] == 0x0D ? lineEnd - 1 : lineEnd)
        }
        return lineStart..<(lineEnd < text.endIndex ? lineEnd + 1 : lineEnd)
    }

    /// The fixed beginnings of the two lines of the comment block.
    private static let blockMarks = [
        "-- SYNTAX ERROR: ", "-- Fix the error above, then save to continue.",
    ]

    private static func occurrences(of mark: Data, in text: Data) -> Int {
        var count = 0
        var rest = text.startIndex..<text.endIndex
        while let hit = text.range(of: mark, in: rest) {
            count += 1
            rest = hit.upperBound..<text.endIndex
        }
        return count
    }
}
