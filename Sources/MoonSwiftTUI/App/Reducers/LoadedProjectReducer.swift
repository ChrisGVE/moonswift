// File: Sources/MoonSwiftTUI/App/Reducers/LoadedProjectReducer.swift
// Location: MoonSwiftTUI/App/Reducers/
// Role: Keeps the project held in AppState equal to what is saved in
//       moonswift.toml, and replaces everything derived from it on a reload.
//
// Upstream: AppState, ProjectFile (MoonSwiftCore), SourceLoadReducer.swift
// Downstream: Reducer.swift (.projectLoaded, .projectUnsupportedVersion, picker
//             save), SplitRatioReducer.swift, MockFormReducer.swift

import MoonSwiftCore

/// Applies `change` to the loaded project; does nothing when none is loaded.
///
/// Call this with every effect that saves the project file. Each save rewrites
/// the whole file from this copy, so a change missing here is erased by the next
/// save.
func updateLoadedProject(_ s: inout AppState, _ change: (ProjectFile) -> ProjectFile) {
    guard case .loaded(let file, let diagnostics) = s.project else { return }
    s.project = .loaded(change(file), diagnostics: diagnostics)
}

/// Replaces everything that came from the previous project file with the content
/// of `file`, whose sources are listed again as loading.
func resetForReloadedProject(_ s: inout AppState, file: ProjectFile) {
    s.sources = [:]
    s.navigatorOrder = []
    s.selection = nil
    beginSourceLoading(&s, entries: file.sources)
    // F5.4: the live mock values belong to the previous run; the next run fills
    // them again.
    s.mockStore = file.mocks
    s.mockLiveState = nil
    s.navigator.inMockSection = false
    s.navigator.mockSelectedIndex = 0
    applySplitRatios(&s, settings: file.settings)
    // F7b: clear all three diagnostic sources, so the tab and the gutter show
    // nothing from the previous project.
    s.bottomPane.luacheckDiagnostics = []
    s.bottomPane.lualsDiagnostics = []
    s.bottomPane.prePassDiagnostic = nil
    remergeDiagnostics(&s)
}
