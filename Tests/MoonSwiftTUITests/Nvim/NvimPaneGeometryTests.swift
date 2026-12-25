// File: Tests/MoonSwiftTUITests/Nvim/NvimPaneGeometryTests.swift
// Location: Tests/MoonSwiftTUITests/Nvim/
// Role: Asserts that nvim is attached and resized to the area it is actually
//       drawn in (the code pane without its border), that highlight 0 and wide
//       characters are drawn correctly, and that the cursor is visible.

import CryptoKit
import Foundation
import RatatuiKit
import Testing

@testable import MoonSwiftCore
@testable import MoonSwiftTUI

@Suite("Nvim pane geometry and drawing (issue #26)")
struct NvimPaneGeometryTests {

    private let size = TerminalSize(cols: 100, rows: 30)

    private func innerRect(_ s: AppState) -> Rect {
        let pane = computeLayout(size: s.terminalSize, paneLayout: s.paneLayout).codePane
        return Rect(x: pane.x + 1, y: pane.y + 1, width: pane.width - 2, height: pane.height - 2)
    }

    @Test("<C-e> attaches nvim at the size of the drawn area")
    func spawnUsesInnerRect() throws {
        let fragment = makeLuaFragment()
        let id = SourceID(path: "test.lua")
        let state = AppState(
            sources: [id: .loaded(fragment)], selection: id, focus: .pane(.codePane),
            terminalSize: size)
        let (next, effects) = reduce(state, .key(.char("e"), modifiers: .ctrl))
        let rect = effects.compactMap { effect -> Rect? in
            if case .spawnNvim(_, let rect) = effect { return rect }
            return nil
        }.first
        #expect(try #require(rect) == innerRect(next))
    }

    @Test("a terminal resize resizes nvim to the drawn area, not the terminal")
    func resizeUsesInnerRect() throws {
        var state = AppState(
            focus: .nvimPane(NvimPaneState(attachedRect: testRect)), terminalSize: size)
        state.nvimPendingResize = size
        state.nvimResizeDeadline = Date(timeIntervalSinceNow: -1)
        let (next, effects) = reduce(state, .tick)
        let sent = effects.compactMap { effect -> TerminalSize? in
            if case .nvimResize(let size) = effect { return size }
            return nil
        }.first
        let inner = innerRect(next)
        #expect(try #require(sent) == TerminalSize(cols: inner.width, rows: inner.height))
    }

    @Test("a resize during spawn waits for the session instead of being lost")
    func resizeDuringSpawnIsKept() {
        var state = AppState(focus: .nvimSpawning, terminalSize: size)
        state.nvimPendingResize = size
        state.nvimResizeDeadline = Date(timeIntervalSinceNow: -1)
        let (next, _) = reduce(state, .tick)
        #expect(next.nvimPendingResize == size)
    }

    @Test("highlight 0 after another highlight is the default, not a carry")
    func highlightZeroIsDefault() {
        var grid = NvimGridState(width: 4, height: 1)
        grid.applyGridLine(
            row: 0, colStart: 0,
            cells: [
                NvimCell(text: "a", hlId: 7, repeatCount: 2),
                NvimCell(text: "b", hlId: 0, repeatCount: 2),
            ])
        #expect(grid.cells[0].map(\.hlId) == [7, 7, 0, 0])
    }

    private func runs(_ grid: NvimGridState) -> [(col: UInt16, text: String, style: CellStyle)] {
        renderNvimGrid(
            grid: grid, rect: Rect(x: 0, y: 0, width: UInt16(grid.width), height: UInt16(grid.height)),
            theme: ThemeEngine.resolve(capability: .truecolor)
        ).compactMap {
            if case .cellRun(let col, _, let text, let style) = $0 { return (col, text, style) }
            return nil
        }
    }

    /// `rffi_write_cells` advances one column per character, so the empty second
    /// half of a wide character must be written as a blank to keep "ab" in place.
    @Test("text after a wide character keeps its column")
    func wideCharacterKeepsAlignment() {
        var grid = NvimGridState(width: 4, height: 1)
        grid.applyGridLine(
            row: 0, colStart: 0,
            cells: ["漢", "", "a", "b"].map { NvimCell(text: $0, hlId: 0, repeatCount: 1) })
        #expect(runs(grid).first?.text == "漢 ab")
    }

    @Test("the cursor cell is marked, alone")
    func cursorIsVisible() throws {
        var grid = NvimGridState(width: 5, height: 1)
        grid.applyGridLine(
            row: 0, colStart: 0,
            cells: "hello".map { NvimCell(text: String($0), hlId: 0, repeatCount: 1) })
        grid.cursorCol = 2
        let marked = runs(grid).filter { $0.style.mods & nvimCursorModifier != 0 }
        #expect(marked.count == 1)
        let cursor = try #require(marked.first)
        #expect(cursor.col == 2)
        #expect(cursor.text == "l")
    }

    @Test("a new spawn does not show the previous session's grid")
    func spawnClearsOldGrid() {
        let id = SourceID(path: "test.lua")
        let state = AppState(
            sources: [id: .loaded(makeLuaFragment())], selection: id, focus: .pane(.codePane),
            nvimGrid: NvimGridState(width: 3, height: 3), terminalSize: size)
        let (next, _) = reduce(state, .key(.char("e"), modifiers: .ctrl))
        #expect(next.nvimGrid == nil)
    }
}
