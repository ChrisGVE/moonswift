// File: Tests/MoonSwiftCoreTests/VendorBundleTests.swift
// Location: Tests/MoonSwiftCoreTests/
// Role: Tests where MoonSwiftCore looks for its resource bundle. The released
//       program has no build folder to fall back on, and Homebrew starts it
//       through a symlink; both layouts are built here in a temporary folder.

import Foundation
import Testing

@testable import MoonSwiftCore

@Suite("Resource bundle lookup")
struct VendorBundleTests {

    /// Creates `<root>/libexec` holding an executable and the resource bundle,
    /// and `<root>/bin` holding a symlink to the executable.
    private func makeInstalledLayout() throws -> (root: URL, link: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vendor-bundle-\(UUID().uuidString)")
        let libexec = root.appendingPathComponent("libexec")
        let bin = root.appendingPathComponent("bin")
        try fm.createDirectory(
            at: libexec.appendingPathComponent(ResourceBundleLocator.bundleName),
            withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let program = libexec.appendingPathComponent("mswift")
        try Data().write(to: program)
        let link = bin.appendingPathComponent("mswift")
        try fm.createSymbolicLink(at: link, withDestinationURL: program)
        return (root, link)
    }

    @Test("A program started through a symlink finds the bundle beside the real file")
    func findsBundleThroughSymlink() throws {
        let (root, link) = try makeInstalledLayout()
        defer { try? FileManager.default.removeItem(at: root) }

        let found = ResourceBundleLocator.find(
            in: ResourceBundleLocator.directories(
                mainBundle: link.deletingLastPathComponent(), executable: link, codeBundle: nil))

        #expect(
            found?.bundleURL.resolvingSymlinksInPath().path
                == root.appendingPathComponent("libexec")
                .appendingPathComponent(ResourceBundleLocator.bundleName)
                .resolvingSymlinksInPath().path)
    }

    @Test("The modules keep their names when the bundle is reached through a symlink")
    func moduleNamesThroughSymlinkedFolder() throws {
        let fm = FileManager.default
        let direct = try #require(moonSwiftCoreBundle)
        let folder = fm.temporaryDirectory.appendingPathComponent("vendor-bundle-link-\(UUID().uuidString)")
        try fm.createSymbolicLink(
            at: folder, withDestinationURL: direct.bundleURL.deletingLastPathComponent())
        defer { try? fm.removeItem(at: folder) }
        let linked = try #require(ResourceBundleLocator.find(in: [folder]))

        #expect(
            try vendoredLuacheckModules(in: linked).keys.sorted()
                == vendoredLuacheckModules(in: direct).keys.sorted())
    }

    @Test("A missing bundle gives nil, not a crash")
    func missingBundleIsNil() {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("vendor-bundle-none-\(UUID().uuidString)")
        #expect(ResourceBundleLocator.find(in: [empty]) == nil)
    }

    @Test("A missing bundle makes the luacheck loader throw an error that names it")
    func loaderReportsMissingBundle() {
        do {
            _ = try vendoredLuacheckModules(in: nil)
            Issue.record("the loader accepted a missing bundle")
        } catch {
            #expect(error.localizedDescription.contains(ResourceBundleLocator.bundleName))
        }
    }

    @Test("A bundle without the luacheck sources makes the loader throw")
    func loaderReportsEmptyBundle() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vendor-bundle-empty-\(UUID().uuidString)")
        let bundleURL = folder.appendingPathComponent(ResourceBundleLocator.bundleName)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = try #require(ResourceBundleLocator.find(in: [folder]))

        #expect(throws: LuacheckLoaderError.self) {
            _ = try vendoredLuacheckModules(in: bundle)
        }
    }

    @Test("The bundle of this build is found, with the luacheck sources in it")
    func findsBundleOfThisBuild() throws {
        let modules = try vendoredLuacheckModules()
        #expect(modules["luacheck"] != nil)
    }
}
