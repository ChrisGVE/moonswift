// File: Sources/MoonSwiftTUI/App/Reducers/SourceLoadReducer.swift
// Location: MoonSwiftTUI/App/Reducers/
// Role: Pure reducer logic for source loading — seeds one loading row per
//       expected source, swaps those rows when an entry resolves to other
//       sources, and applies each load result. Kept out of Reducer.swift per
//       ARCHITECTURE §4.7.
//
// Upstream: AppState, SourceEntry.expectedSourceIDs (MoonSwiftCore),
//           armTickIfNeeded (App/Reducer.swift)
// Downstream: Reducer.swift (.appStarted, .projectLoaded, .sourcesResolved,
//             .sourceLoaded, .sourceFailed, .designationsSaved)

import MoonSwiftCore

/// Lists every expected source of `entries` in the `.loading` state, in
/// project-file order (ux-spec §3.2 step 3).
func beginSourceLoading(_ s: inout AppState, entries: [SourceEntry]) {
    for id in entries.flatMap(\.expectedSourceIDs) where s.sources[id] == nil {
        s.sources[id] = .loading
        s.navigatorOrder.append(id)
    }
    s.navigator.spinnerPhase = 0
    s.navigator.spinnerDelayed = true
}

/// Lists the sources again after the project's designations changed, dropping
/// the rows of designations that are gone. The selected source stays displayed
/// when the project still has it.
func relistSources(_ s: inout AppState) {
    guard case .loaded(let file, _) = s.project else { return }
    dropSourcesForReload(&s)
    beginSourceLoading(&s, entries: file.sources)

    if let selection = s.selection, let index = s.navigatorOrder.firstIndex(of: selection) {
        s.navigator.selectedIndex = index
    } else {
        s.selection = nil
        s.codePane = CodePaneState()
        s.navigator.selectedIndex = min(
            s.navigator.selectedIndex, max(0, s.navigatorOrder.count - 1))
    }
}

/// Drops every listed source before a reload lists them again. The code pane
/// remembers how long the displayed text was.
func dropSourcesForReload(_ s: inout AppState) {
    if let id = s.selection, case .loaded(let fragment) = s.sources[id] {
        s.codePane.lineCountBeforeReload = fragment.lines.count
    }
    s.sources = [:]
    s.navigatorOrder = []
}

/// Swaps the loading rows of one entry for the sources it really holds.
///
/// Only rows still loading are swapped: reloading one file after a write-back
/// has none, and its results update the existing rows. The cursor stays on the
/// selected source; if that source was a swapped row, the cursor keeps its place
/// and the first source to load there is displayed.
func reduceSourcesResolved(
    _ s: AppState,
    expected: [SourceID],
    actual: [SourceID]
) -> AppState {
    var s = s
    let replaced = Set(
        expected.filter { id in
            if case .loading = s.sources[id] { return true }
            return false
        })
    guard let position = s.navigatorOrder.firstIndex(where: replaced.contains) else { return s }

    let cursorOnSelection =
        s.navigatorOrder.indices.contains(s.navigator.selectedIndex)
        && s.navigatorOrder[s.navigator.selectedIndex] == s.selection

    s.navigatorOrder.removeAll(where: replaced.contains)
    for id in replaced { s.sources[id] = nil }

    var insertion = position
    for id in actual where s.sources[id] == nil {
        s.sources[id] = .loading
        s.navigatorOrder.insert(id, at: insertion)
        insertion += 1
    }

    guard let selection = s.selection else { return s }
    if let index = s.navigatorOrder.firstIndex(of: selection) {
        if cursorOnSelection { s.navigator.selectedIndex = index }
    } else {
        s.selection = nil
        if cursorOnSelection { s.navigator.selectedIndex = position }
    }
    return s
}

/// Applies the result of loading one source.
///
/// A loaded source is highlighted. The entry under the navigator cursor is
/// displayed as soon as its result arrives, without a key press — the startup
/// counterpart of auto-display-on-move (Chris UX).
func reduceSourceResult(
    _ s: AppState,
    id: SourceID,
    result: SourceState
) -> (AppState, [Effect]) {
    var s = s
    var wasLoading = false
    if case .loading = s.sources[id] { wasLoading = true }
    // A save reloads one source in place, without dropping it first.
    if s.selection == id, case .loaded(let old) = s.sources[id] {
        s.codePane.lineCountBeforeReload = old.lines.count
    }

    s.sources[id] = result
    if !s.navigatorOrder.contains(id) {
        s.navigatorOrder.append(id)
    }

    var isNewlyDisplayed = wasLoading && s.selection == id
    if s.selection == nil,
        s.navigatorOrder.indices.contains(s.navigator.selectedIndex),
        s.navigatorOrder[s.navigator.selectedIndex] == id
    {
        s.selection = id
        isNewlyDisplayed = true
    }

    var effects: [Effect] = []
    if case .loaded(let fragment) = result {
        if s.selection == id { moveCodePaneIntoSource(&s, lineCount: fragment.lines.count) }
        effects.append(.highlight(id))
        if isNewlyDisplayed { effects.append(.syntaxPrePass(fragment)) }
    }
    if let tick = armTickIfNeeded(s) { effects.append(tick) }
    return (s, effects)
}

/// Moves the code pane back when the displayed source has got shorter than its
/// position (issue #41). The cursor goes to the last line and the text above it
/// shows, because the last line alone is often empty. A position inside the new
/// text stays, and so does the last line of a text that did not get shorter:
/// `G` puts the pane there.
private func moveCodePaneIntoSource(_ s: inout AppState, lineCount: Int) {
    let lastLine = max(0, lineCount - 1)
    let gotShorter = s.codePane.lineCountBeforeReload.map { lineCount < $0 } ?? false
    s.codePane.lineCountBeforeReload = nil
    s.codePane.cursorLine = min(s.codePane.cursorLine, lastLine)
    if s.codePane.scrollOffset > lastLine || (gotShorter && s.codePane.scrollOffset == lastLine) {
        s.codePane.scrollOffset = max(0, lastLine - halfPageSize)
    }
}
