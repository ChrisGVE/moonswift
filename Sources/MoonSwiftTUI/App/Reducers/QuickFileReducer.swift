// File: Sources/MoonSwiftTUI/App/Reducers/QuickFileReducer.swift
// Location: MoonSwiftTUI/App/Reducers/
// Role: Quick-file mode (`mswift <file.lua>`): the file given on the command
//       line is the only source, without a project (docs/user/cli.md).
//
//       `AppState.project` stays `.none` in this mode. A made-up loaded project
//       would show the mock section and let a pane resize write a
//       moonswift.toml beside the user's file.
//
// Upstream: AppState, beginSourceLoading (SourceLoadReducer.swift),
//           remergeDiagnostics
// Downstream: Reducer.swift (.appStarted, <C-r>), AppDriver (source loading)

import Foundation
import MoonSwiftCore

extension AppState {
    /// The sources to load: those of the project file, or the single file of
    /// quick-file mode.
    var sourceEntries: [SourceEntry] {
        if case .quickFile(let url) = launch {
            return [SourceEntry(path: url.lastPathComponent)]
        }
        return project.file?.sources ?? []
    }
}

/// `<C-r>` in quick-file mode: reads the file again.
///
/// There is no project file to reload. The findings of the old text are dropped,
/// as on a project reload; the pane sizes and the selection stay.
func reduceQuickFileReload(_ s: AppState) -> (AppState, [Effect]) {
    var s = s
    s.sources = [:]
    s.navigatorOrder = []
    beginSourceLoading(&s, entries: s.sourceEntries)
    s.bottomPane.luacheckDiagnostics = []
    s.bottomPane.prePassDiagnostic = nil
    remergeDiagnostics(&s)
    return (s, [.loadSources] + [armTickIfNeeded(s)].compactMap { $0 })
}
