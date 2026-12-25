// File: Tests/MoonSwiftTUITests/SourceLoadReducerTests.swift
// Location: MoonSwiftTUITests/
// Role: Loading rows in the navigator, from project load to the last result
//       (issue #30, ux-spec §3.2 step 3 and §4.1).
// Upstream: SourceLoadReducer.swift, Reducer.swift, Renderer.swift

import CryptoKit
import Foundation
import MoonSwiftCore
import RatatuiKit
import Testing

@testable import MoonSwiftTUI

@Suite("Source loading rows (issue #30)")
struct SourceLoadReducerTests {

    // MARK: Fixtures

    private let first = SourceID(path: "scripts/first.lua")
    private let wildcard = SourceID(path: "data.json", jsonpath: "$.scripts.*")
    private let last = SourceID(path: "last.lua")
    private let matches = ["a", "b", "c"].map {
        SourceID(path: "data.json", jsonpath: "$.scripts.\($0)")
    }

    private var project: ProjectFile {
        ProjectFile(
            luaVersion: "5.4",
            sources: [
                SourceEntry(path: first.path),
                SourceEntry(path: "data.json", fields: [FieldDesignation(jsonpath: "$.scripts.*")]),
                SourceEntry(path: last.path),
            ])
    }

    private func started() -> (AppState, [Effect]) {
        var state = AppState()
        state.project = .loaded(project, diagnostics: [])
        return reduce(state, .appStarted)
    }

    private func fragment(_ id: SourceID) -> LuaSourceFragment {
        LuaSourceFragment(
            code: "return 1",
            provenance: FragmentProvenance(
                file: URL(fileURLWithPath: "/project/\(id.path)"), jsonpath: id.jsonpath,
                document: 0, byteRange: 0..<8, lineOffset: 0,
                contentHash: SHA256.hash(data: Data())))
    }

    private func load(_ s: AppState, _ id: SourceID) -> (AppState, [Effect]) {
        reduce(s, .sourceLoaded(id: id, fragment: fragment(id)))
    }

    private func resolveWildcard(_ s: AppState) -> AppState {
        reduce(s, .sourcesResolved(expected: [wildcard], actual: matches)).0
    }

    private func isLoading(_ s: AppState, _ id: SourceID) -> Bool {
        if case .loading = s.sources[id] { return true }
        return false
    }

    private func navigatorRows(_ s: AppState) -> [String] {
        for case .navigatorList(_, let items, _, _, _) in render(s, size: TerminalSize(cols: 80, rows: 24)) {
            return items.map(\.text)
        }
        return []
    }

    private func startsTick(_ effects: [Effect]) -> Bool {
        effects.contains { if case .startTick = $0 { true } else { false } }
    }

    private func runsPrePass(_ effects: [Effect]) -> Bool {
        effects.contains { if case .syntaxPrePass = $0 { true } else { false } }
    }

    // MARK: Seeding

    @Test("The first frame lists every project entry as loading, in file order")
    func startListsEntries() {
        let (s, effects) = started()
        #expect(s.navigatorOrder == [first, wildcard, last])
        #expect(s.navigatorOrder.allSatisfy { isLoading(s, $0) })
        #expect(startsTick(effects))
    }

    @Test("Reloading the project lists its entries as loading again")
    func reloadListsEntries() {
        let (loaded, _) = load(started().0, first)
        let (s, effects) = reduce(loaded, .projectLoaded(project, diagnostics: []))
        #expect(s.navigatorOrder == [first, wildcard, last])
        #expect(s.navigatorOrder.allSatisfy { isLoading(s, $0) })
        #expect(startsTick(effects))
    }

    @Test("Rows show the final name at once, and the spinner after the first tick")
    func spinnerIsDelayed() {
        let (s, _) = started()
        #expect(navigatorRows(s).prefix(3) == ["first.lua", "data.json:$.scripts.*", "last.lua"])
        let (ticked, _) = reduce(s, .tick)
        #expect(navigatorRows(ticked)[0].hasSuffix(" first.lua"))
    }

    // MARK: Resolving

    @Test("A wildcard row is replaced in place by its matches")
    func wildcardIsReplaced() {
        let s = resolveWildcard(started().0)
        #expect(s.navigatorOrder == [first] + matches + [last])
        #expect(s.sources[wildcard] == nil)
        #expect(matches.allSatisfy { isLoading(s, $0) })
    }

    @Test("A source already listed is not listed twice")
    func overlapIsNotDuplicated() {
        var s = started().0
        s.navigatorOrder.insert(matches[1], at: 0)
        s.sources[matches[1]] = .loading
        #expect(
            resolveWildcard(s).navigatorOrder == [matches[1], first, matches[0], matches[2], last])
    }

    @Test("Resolving an entry that is not loading leaves the navigator alone")
    func resolvedAfterLoadIsIgnored() {
        let resolved = resolveWildcard(started().0)
        #expect(resolveWildcard(resolved).navigatorOrder == resolved.navigatorOrder)
    }

    @Test("The cursor follows the selected source when rows are inserted above it")
    func cursorFollowsSelection() {
        var s = started().0
        s.navigator.selectedIndex = 2
        s.selection = last
        s = resolveWildcard(s)
        #expect(s.selection == last)
        #expect(s.navigatorOrder[s.navigator.selectedIndex] == last)
    }

    @Test("A selected wildcard row gives way to its first match")
    func selectedWildcardShowsFirstMatch() {
        var s = started().0
        s.navigator.selectedIndex = 1
        s.selection = wildcard
        let (next, effects) = load(resolveWildcard(s), matches[0])
        #expect(next.selection == matches[0])
        #expect(runsPrePass(effects))
    }

    // MARK: Results

    @Test("A source selected while loading gets its syntax check when it arrives")
    func selectedWhileLoadingIsChecked() {
        var s = started().0
        s.selection = first
        #expect(runsPrePass(load(s, first).1))
    }

    @Test("A failed source under the cursor is displayed, not left as Loading…")
    func failureIsDisplayed() {
        let (s, _) = reduce(started().0, .sourceFailed(id: first, state: .missing))
        #expect(s.selection == first)
    }

    @Test("The tick stops once nothing is loading")
    func tickStops() {
        var s = resolveWildcard(started().0)
        for id in s.navigatorOrder { s = load(s, id).0 }
        let (_, effects) = reduce(s, .tick)
        #expect(!startsTick(effects))
    }

    // MARK: Code pane position (issue #41)

    /// A state in which `id` is displayed with `lines` lines, scrolled to line 30.
    private func scrolled(_ state: AppState, _ id: SourceID, lines: Int = 40) -> AppState {
        var s = reduce(state, .sourceLoaded(id: id, fragment: numbered(id, lines: lines))).0
        s.focus = .pane(.codePane)
        for key in ":30".unicodeScalars { s = reduce(s, .key(.char(key), modifiers: [])).0 }
        return reduce(s, .key(.enter, modifiers: [])).0
    }

    private func numbered(_ id: SourceID, lines: Int) -> LuaSourceFragment {
        let code = (1...lines).map { "print(\($0))\n" }.joined()
        return LuaSourceFragment(code: code, provenance: fragment(id).provenance)
    }

    /// The state after `<C-r>` with `lines` lines in the file, in a project or in
    /// quick-file mode. No key follows the reload.
    private func reloaded(quickFile: Bool, lines: Int) -> AppState {
        if quickFile {
            let start = AppState(launch: .quickFile(URL(fileURLWithPath: "/project/\(last.path)")))
            let s = reduce(
                scrolled(reduce(start, .appStarted).0, last), .key(.char("r"), modifiers: .ctrl)
            ).0
            return reduce(s, .sourceLoaded(id: last, fragment: numbered(last, lines: lines))).0
        }
        let s = reduce(scrolled(started().0, first), .projectLoaded(project, diagnostics: [])).0
        return reduce(s, .sourceLoaded(id: first, fragment: numbered(first, lines: lines))).0
    }

    @Test("A reload to a shorter file shows its text", arguments: [false, true], [1, 5, 25, 29])
    func shorterReloadShowsText(quickFile: Bool, lines: Int) {
        let s = reloaded(quickFile: quickFile, lines: lines)
        // `lines` lines of text and the empty one after the last line end.
        #expect(s.codePane.cursorLine == lines)
        #expect(s.codePane.scrollOffset < lines)
    }

    @Test("A reload to a file that still has the line keeps the position", arguments: [false, true], [30, 40])
    func reloadKeepsPosition(quickFile: Bool, lines: Int) {
        let s = reloaded(quickFile: quickFile, lines: lines)
        #expect(s.codePane.cursorLine == 29)
        #expect(s.codePane.scrollOffset == 29)
    }

    @Test("A reload of the same text keeps the pane on the empty last line, where G puts it")
    func reloadKeepsLastLine() {
        let loaded = AppEvent.sourceLoaded(id: first, fragment: numbered(first, lines: 29))
        let shown = scrolled(started().0, first, lines: 29)
        let s = reduce(reduce(shown, .projectLoaded(project, diagnostics: [])).0, loaded).0
        #expect(s.codePane.scrollOffset == 29)
        // A save reloads the source in place.
        #expect(reduce(s, loaded).0.codePane.scrollOffset == 29)
        let shorter = AppEvent.sourceLoaded(id: first, fragment: numbered(first, lines: 28))
        #expect(reduce(s, shorter).0.codePane.scrollOffset < 28)
    }

    @Test("A source that arrives for another row does not move the code pane")
    func otherSourceKeepsPosition() {
        let s = scrolled(started().0, first)
        let next = reduce(s, .sourceLoaded(id: last, fragment: numbered(last, lines: 1))).0
        #expect(next.codePane.scrollOffset == 29)
    }
}
