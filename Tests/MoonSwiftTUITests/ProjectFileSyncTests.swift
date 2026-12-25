// File: Tests/MoonSwiftTUITests/ProjectFileSyncTests.swift
// Location: MoonSwiftTUITests/
// Role: The project held in AppState must include every change saved to
//       moonswift.toml. Each save rewrites the whole file from that copy, so a
//       change missing from it is erased by the next save.
// Upstream: Reducer.swift, SplitRatioReducer.swift, MockFormReducer.swift

import Foundation
import MoonSwiftCore
import RatatuiKit
import Testing

@testable import MoonSwiftTUI

@Suite("Saved changes stay in the loaded project")
struct ProjectFileSyncTests {

    private let mock = MockValueDef(
        namespace: "app", path: "max", type: .number, value: "5", writable: false)

    private func state(fields: [String] = [], mocks: MockStore = .empty) -> AppState {
        var s = AppState()
        s.launch = .project(URL(fileURLWithPath: "/project"))
        s.project = .loaded(
            ProjectFile(
                luaVersion: "5.4",
                sources: [
                    SourceEntry(path: "main.lua"),
                    SourceEntry(
                        path: "data.json", fields: fields.map { FieldDesignation(jsonpath: $0) }),
                ],
                mocks: mocks),
            diagnostics: [])
        return reduce(s, .appStarted).0
    }

    private func project(_ s: AppState) throws -> ProjectFile {
        guard case .loaded(let file, _) = s.project else {
            throw ProjectMissing()
        }
        return file
    }

    private struct ProjectMissing: Error {}

    private func savingDesignations(_ paths: Set<String>, in s: AppState) throws -> AppState {
        var s = s
        let tree = PickerTree(root: try decodeJSON(#"{"a": "return 1", "b": "return 2"}"#))
        s.pickerState = PickerState(
            sourceID: SourceID(path: "data.json"), filePath: "data.json", tree: tree,
            parseError: nil, cursorRow: 0, marks: paths, preExistingMarks: [],
            awaitingDiscardConfirmation: false)
        s.focus = .pickerModal
        return reduce(s, .key(.char("s"), modifiers: [])).0
    }

    @Test("Designations saved from the picker")
    func designations() throws {
        let s = try savingDesignations(["$.a"], in: state(mocks: MockStore(values: [mock], functions: [])))
        let file = try project(s)
        #expect(file.sources[1].fields == [FieldDesignation(jsonpath: "$.a")])
        #expect(file.sources[0] == SourceEntry(path: "main.lua"))
        #expect(file.mocks.values == [mock])
    }

    @Test("The navigator lists the new designations, without the old ones")
    func navigatorFollowsDesignations() throws {
        var s = state(fields: ["$.a"])
        s.selection = SourceID(path: "main.lua")
        s = try savingDesignations(["$.b"], in: s)
        s = reduce(s, .designationsSaved).0
        #expect(
            s.navigatorOrder == [
                SourceID(path: "main.lua"), SourceID(path: "data.json", jsonpath: "$.b"),
            ])
        #expect(s.selection == SourceID(path: "main.lua"))
    }

    @Test("A deleted mock")
    func mocks() throws {
        var s = state(mocks: MockStore(values: [mock], functions: []))
        s.focus = .pane(.navigator)
        s.navigator.inMockSection = true
        s.mockDeletePending = true
        s = reduce(s, .key(.char("y"), modifiers: [])).0
        #expect(s.mockStore.isEmpty)
        #expect(try project(s).mocks.isEmpty)
    }

    @Test("Resized panes")
    func splitRatios() throws {
        var s = state()
        s.focus = .pane(.navigator)
        let before = try project(s).settings
        s = reduce(s, .key(.char(">"), modifiers: [])).0
        #expect(try project(s).settings.navigatorSplit != before.navigatorSplit)
    }
}
