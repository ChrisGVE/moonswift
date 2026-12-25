// File: Tests/MoonSwiftTUITests/UnsupportedVersionLoadTests.swift
// Location: MoonSwiftTUITests/
// Role: A project with an unsupported Lua version loads read-only: its sources
//       are listed and loaded, and moonswift.toml can be opened but is never
//       written (issue #33, ux-spec §3.2 step 5 and §3.7).
// Upstream: Reducer.swift, LoadedProjectReducer.swift, AppDriver.swift

import Foundation
import MoonSwiftCore
import RatatuiKit
import Testing
import os

@testable import MoonSwiftTUI

@Suite("Unsupported Lua version loads read-only (issue #33)")
struct UnsupportedVersionLoadTests {

    private let root = URL(fileURLWithPath: "/project")
    private let script = SourceID(path: "main.lua")
    private let field = SourceID(path: "data.json", jsonpath: "$.a")

    private func project(_ version: String) -> ProjectFile {
        ProjectFile(
            luaVersion: version,
            sources: [
                SourceEntry(path: "main.lua"),
                SourceEntry(path: "data.json", fields: [FieldDesignation(jsonpath: "$.a")]),
            ],
            settings: SettingsConfig(navigatorSplit: 0.4, bottomSplit: 0.3))
    }

    private func started(_ state: ProjectState) -> (AppState, [Effect]) {
        reduce(AppState(launch: .project(root), project: state), .appStarted)
    }

    private func isLoading(_ s: AppState, _ id: SourceID) -> Bool {
        if case .loading = s.sources[id] { return true }
        return false
    }

    private func loadsSources(_ effects: [Effect]) -> Bool {
        effects.contains { if case .loadSources = $0 { true } else { false } }
    }

    private func openedFile(_ effects: [Effect]) -> URL? {
        for case .spawnEditor(let url) in effects { return url }
        return nil
    }

    // MARK: Loading

    @Test("At startup the sources are listed and loaded")
    func startupLoadsSources() {
        let (s, effects) = started(.unsupportedVersion(project("5.3")))
        #expect(s.navigatorOrder == [script, field])
        #expect(s.navigatorOrder.allSatisfy { isLoading(s, $0) })
        #expect(loadsSources(effects))
    }

    @Test("At startup the saved pane sizes are applied")
    func startupAppliesLayout() {
        let supported = started(.loaded(project("5.4"), diagnostics: [])).0
        let unsupported = started(.unsupportedVersion(project("5.3"))).0
        #expect(unsupported.paneLayout.navigatorWidth == supported.paneLayout.navigatorWidth)
        #expect(unsupported.paneLayout.bottomPaneHeight == supported.paneLayout.bottomPaneHeight)
    }

    @Test("Reloading into an unsupported version replaces the previous sources")
    func reloadReplacesSources() {
        var (s, _) = started(
            .loaded(
                ProjectFile(luaVersion: "5.4", sources: [SourceEntry(path: "old.lua")]),
                diagnostics: []))
        s.selection = SourceID(path: "old.lua")
        let (next, effects) = reduce(
            s, .projectUnsupportedVersion(project("5.3"), diagnostics: []))
        #expect(next.project == .unsupportedVersion(project("5.3")))
        #expect(next.navigatorOrder == [script, field])
        #expect(next.selection == nil)
        #expect(loadsSources(effects))
    }

    @Test("The driver loads the sources from disk")
    func driverLoadsSources() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("unsupported-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "return 1".write(
            to: dir.appendingPathComponent("main.lua"), atomically: true, encoding: .utf8)
        let file = ProjectFile(luaVersion: "5.3", sources: [SourceEntry(path: "main.lua")])

        let loaded = OSAllocatedUnfairLock<[SourceID]>(initialState: [])
        let store = SourceStore(callback: { event in
            if case .loaded(let id, _) = event { loaded.withLock { $0.append(id) } }
        })
        let channel = EventChannel()
        let pump = EventPump(source: ScriptedEventSource([]), channel: channel)
        let tick = TickSource(channel: channel)
        let driver = AppDriver(
            channel: channel, pump: pump, tickSource: tick,
            seed: AppState(launch: .project(dir), project: .unsupportedVersion(file)),
            sourceStore: store)
        Thread { _ = driver.run() }.start()

        let deadline = Date(timeIntervalSinceNow: 30)
        while loaded.withLock({ $0.isEmpty }), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        channel.post(.key(.char("q"), modifiers: []))
        Thread.sleep(forTimeInterval: 0.2)
        pump.stop()
        tick.stop()
        #expect(loaded.withLock { $0 } == [script])
    }

    // MARK: Project file

    @Test("<C-p> opens the project file")
    func opensProjectFile() {
        let (s, _) = started(.unsupportedVersion(project("5.3")))
        let (_, effects) = reduce(s, .key(.char("p"), modifiers: .ctrl))
        #expect(openedFile(effects) == root.appendingPathComponent("moonswift.toml"))
    }

    @Test("<C-p> opens a malformed project file (ux-spec §4.2)")
    func opensMalformedProjectFile() {
        let (s, _) = started(.malformed(.projectError("bad")))
        let (_, effects) = reduce(s, .key(.char("p"), modifiers: .ctrl))
        #expect(openedFile(effects) == root.appendingPathComponent("moonswift.toml"))
    }

    @Test("<C-p> without a project shows the transient")
    func noProjectFile() {
        let s = AppState(launch: .quickFile(URL(fileURLWithPath: "/a.lua")))
        let (next, effects) = reduce(s, .key(.char("p"), modifiers: .ctrl))
        #expect(openedFile(effects) == nil)
        #expect(next.transient?.text == "No project file to open")
    }

    @Test("The picker is disabled, because its marks could not be saved")
    func pickerIsDisabled() {
        var (s, _) = started(.unsupportedVersion(project("5.3")))
        s.focus = .pane(.navigator)
        s.navigator.selectedIndex = 1
        let (next, _) = reduce(s, .key(.char("m"), modifiers: []))
        #expect(next.pickerState == nil)
        #expect(
            next.transient?.text
                == "Picker disabled: unsupported Lua version. Edit moonswift.toml and press <C-r>.")
    }
}
