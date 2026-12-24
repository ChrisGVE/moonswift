// File: Sources/MoonSwiftCore/Vendor/VendorBundle.swift
// Location: Sources/MoonSwiftCore/Vendor/
// Role: Finds the MoonSwiftCore resource bundle, which holds the vendored
//       luacheck sources, for this target and for its tests.
//
//       SwiftPM's generated `Bundle.module` is not used, for two reasons:
//         • it stops the whole program when the bundle is missing, although
//           only lint needs it;
//         • besides the folder the program was started from, it knows only the
//           absolute path of the build folder. That hides a missing bundle on
//           the machine that built the program, and it does not follow the
//           symlink through which Homebrew starts it (issue 37).
//
// Context: Consumed by LuacheckLoader (F4.2) and the F4.0 spike test.

import Foundation

/// Finds the resource bundle in the folders where a build or an installed
/// program can have it.
enum ResourceBundleLocator {
    /// The name SwiftPM gives to the bundle: `<package>_<target>.bundle`.
    static let bundleName = "MoonSwift_MoonSwiftCore.bundle"

    /// The folders to search, in order.
    ///
    /// - Parameters:
    ///   - mainBundle: the folder the program was started from.
    ///   - executable: the program file. Its symlinks are resolved, because
    ///     Homebrew and `make install` put only a symlink on the PATH.
    ///   - codeBundle: the bundle this code was loaded from. In a test run it
    ///     is the `.xctest` bundle, which lies beside the resource bundle.
    static func directories(mainBundle: URL, executable: URL?, codeBundle: URL?) -> [URL] {
        var result = [mainBundle]
        if let executable {
            result.append(executable.resolvingSymlinksInPath().deletingLastPathComponent())
        }
        if let codeBundle {
            result.append(codeBundle.deletingLastPathComponent())
        }
        return result
    }

    /// The first resource bundle found in `directories`, or nil.
    static func find(in directories: [URL]) -> Bundle? {
        for directory in directories {
            if let bundle = Bundle(url: directory.appendingPathComponent(bundleName)) {
                return bundle
            }
        }
        return nil
    }
}

/// Marks this module's code, so that `Bundle(for:)` can tell where it was loaded from.
private final class CodeLocationToken {}

/// The resource bundle for MoonSwiftCore, or nil when it is not installed with
/// the program.
///
/// Tests must use this too: `Bundle.module` in a test target is the test
/// target's own bundle, which does not hold the luacheck sources.
internal let moonSwiftCoreBundle: Bundle? = ResourceBundleLocator.find(
    in: ResourceBundleLocator.directories(
        mainBundle: Bundle.main.bundleURL,
        executable: Bundle.main.executableURL,
        codeBundle: Bundle(for: CodeLocationToken.self).bundleURL
    )
)
