// File: Sources/MoonSwiftTUI/App/Reducers/LoadedProjectReducer.swift
// Location: MoonSwiftTUI/App/Reducers/
// Role: Keeps the project held in AppState equal to what is saved in
//       moonswift.toml.
//
// Upstream: AppState, ProjectFile (MoonSwiftCore)
// Downstream: Reducer.swift (picker save), SplitRatioReducer.swift,
//             MockFormReducer.swift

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
