// swift-tools-version: 6.0
// Package.swift — MoonSwift
//
// Role: SPM manifest. Declares all targets, their dependency graph, and the
//       env-switched shim topology (MOONSWIFT_SHIM_SOURCE toggles between the
//       stub-C-target source build and a binaryTarget release artifact).
//
// Bootstrap note: before the first shim release exists, source mode is the
// documented default (ARCHITECTURE.md §5.4 bootstrap rule). The Makefile sets
// MOONSWIFT_SHIM_SOURCE=1. Once F0.5 produces the first XCFramework release,
// the default flips to binaryTarget and this note is updated in the same
// change-set.
//
// LuaSwift pin note: minor-locked to 1.12 via .upToNextMinor (see the
// dependency entry below for the not-strict-semver rationale). The
// precompile(_:)/CompiledChunk API and the v1.11 structured-error surface
// (LuaError.runtimeFailure) are both shipped in 1.12.x. P1 minimum per
// ARCHITECTURE.md §5.3.

import Foundation
import PackageDescription

// MARK: - Env-switched shim mode

// MOONSWIFT_SHIM_SOURCE=1 → source-build mode (stub C target + linker flags).
// Unset or any other value → binaryTarget mode (prebuilt XCFramework).
// Every SPM manifest reset is the caller's responsibility when toggling
// (CONTRIBUTING documents the cache footgun; ARCHITECTURE.md §5.4).
let shimSourceMode = ProcessInfo.processInfo.environment["MOONSWIFT_SHIM_SOURCE"] == "1"

// MARK: - CRatatuiFFI target declaration

// In source mode the target is a C target containing a compile-time stub
// (one .c file with empty bodies matching the shim ABI). The real implementation
// is the Rust static library linked via the unsafeFlags linker settings.
// In binaryTarget mode (steady state after F0.5) the target wraps the
// XCFramework produced by release.yml.
//
// unsafeFlags consequence: makes MoonSwift unconsuable as a library dependency
// of other packages. Harmless for an executable — documented in ARCHITECTURE.md §5.4.
// Context.packageDirectory is the canonical SPM way to obtain the package
// root at manifest-evaluation time (available from swift-tools-version 5.5+).
// #file cannot be used here: SPM evaluates the manifest from an internal
// working directory (verified: produces `.../MoonSwift/main/Package.swift`,
// not the actual package root), so URL(fileURLWithPath: #file).deletingLastPathComponent()
// produces the wrong path and the -L linker flag points nowhere.
let shimPackageRoot = Context.packageDirectory

let cRatatuiFFITarget: Target =
    shimSourceMode
    ? .target(
        name: "CRatatuiFFI",
        path: "Sources/CRatatuiFFI",
        sources: ["shim_stub.c"],
        publicHeadersPath: "include",
        cSettings: [
            .headerSearchPath("include")
        ],
        linkerSettings: [
            // Link the Rust shim as a DYLIB, not a static lib.
            //
            // Background: cargo produces both libratatui_ffi.dylib (cdylib) and
            // libratatui_ffi.a (staticlib).  When the .a is linked into the Swift
            // test binary — which is compiled for arm64e-apple-macos14.0 — the
            // Rust std precompiled object (std-cgu.0.rcgu.o) is merged into the
            // arm64e binary.  That object contains __thread_vars TLS descriptors
            // with tlv_bootstrap function pointers that are not PAC-signed for
            // arm64e.  dyld's arm64e TLS initialiser rejects these unsigned
            // pointers at binary load time → SIGBUS (signal 10).
            //
            // Using the dylib sidesteps the ABI mismatch: dyld loads
            // libratatui_ffi.dylib as a separate arm64 image and initialises
            // its TLS sections in the arm64 context, where the tlv_bootstrap
            // pointers are valid.  The arm64e test binary never owns the Rust
            // TLS descriptors; it only holds an LC_LOAD_DYLIB reference.
            //
            // The rpath entry tells the runtime loader where to find the dylib
            // at test execution time (same absolute path used at link time).
            // (ARCHITECTURE.md §5.4 arm64-TLS dylib strategy)
            .unsafeFlags([
                // Add the Rust release dir to the linker search path.
                "-Xlinker", "-L\(shimPackageRoot)/rust/ratatui-ffi/target/release",
                // Link against the dylib (ld prefers dylib over .a when both exist).
                "-Xlinker", "-lratatui_ffi",
                // Embed rpath so the runtime loader finds the dylib.
                "-Xlinker", "-rpath", "-Xlinker", "\(shimPackageRoot)/rust/ratatui-ffi/target/release",
            ])
        ]
    )
    : .binaryTarget(
        name: "CRatatuiFFI",
        // URL and checksum are updated by release.yml in the same change-set
        // that tags a release (two-phase release ordering protocol,
        // ARCHITECTURE.md §5.4). During bootstrap these fields are placeholders.
        url: "https://github.com/ChrisGVE/moonswift/releases/download/v0.1.0/CRatatuiFFI.xcframework.zip",
        checksum: "0171c8604e550cbf5deefad7b0d3f1efd0a12188d3ae60a2f880f820f39923d4"
    )

// MARK: - Swift settings applied to every Swift target

// Swift 6 language mode and strict concurrency checking are non-negotiable
// (PRD F0.1, ARCHITECTURE.md §1). Applied to every Swift target uniformly.
let swiftTargetSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("StrictConcurrency"),
]

// MARK: - Package

let package = Package(
    name: "MoonSwift",

    // macOS 13 minimum per PRD F0.1 / ARCHITECTURE.md §1.
    platforms: [
        .macOS(.v13)
    ],

    products: [
        .executable(
            name: "mswift",
            targets: ["mswift"]
        )
    ],

    // MARK: Dependencies
    //
    // All dependencies are pinned in Package.resolved (committed).
    // Upgrade policy: deliberate, dedicated tasks only — no floating ranges
    // except where a floor from() is the established idiom for a mature dep.
    dependencies: [

        // LuaSwift: pinned to the 1.12 minor (.upToNextMinor), which ships the
        // precompile/CompiledChunk API plus the v1.11 structured-runtime-error
        // surface (LuaError.runtimeFailure). Minor-locked, NOT .upToNextMajor:
        // LuaSwift does not follow strict semver — v1.12.0 introduced a BREAKING
        // CoroutineResult change in a *minor* bump. .upToNextMinor accepts patch
        // releases inside 1.12.x (audit/hardening fixes flow in automatically)
        // but stops before 1.13.0, where the next minor-level break could land.
        // See ARCHITECTURE.md §5.3 for the consumed surface and P1 gate.
        .package(
            url: "https://github.com/ChrisGVE/LuaSwift.git",
            .upToNextMinor(from: "1.12.0")
        ),

        // swift-collections: OrderedDictionary for TreeValue.map, preserving
        // key insertion order across JSON/YAML/TOML decode (PRD F0.1, F1.2).
        // Apple-maintained, pure Swift, no transitive deps.
        .package(
            url: "https://github.com/apple/swift-collections.git",
            from: "1.5.1"
        ),

        // SwiftTreeSitter: highlighting, picker tree view, span location for
        // provenance and F8 (ARCHITECTURE.md §6). ChimeHQ is the active
        // maintainer; version 0.10.0 is the current release.
        .package(
            url: "https://github.com/ChimeHQ/SwiftTreeSitter.git",
            from: "0.10.0"
        ),

        // LanguageClient: stdio LSP client for the OPTIONAL lua-language-server
        // integration (F7b, PRD §F7b — IMPL-01/SEC-04). BSD-3-Clause. Same
        // ChimeHQ org as SwiftTreeSitter; transitively vendors
        // LanguageServerProtocol + JSONRPC. Linked into MoonSwiftTUI only
        // (ARCH-01 — the client is TUI-side). `.upToNextMinor` matches the
        // project's pinning discipline. Supply-chain set + OSV audit recorded in
        // docs/internals/luals.md.
        .package(
            url: "https://github.com/ChimeHQ/LanguageClient.git",
            .upToNextMinor(from: "0.8.2")
        ),

        // tree-sitter-lua: Lua grammar for highlighting and span location.
        // Azganoth's fork carries a Package.swift; pinned to tagged release.
        .package(
            url: "https://github.com/Azganoth/tree-sitter-lua.git",
            revision: "84fcbca1b4e377010c5d55aa37fec52ce6a295a0"  // tag v2.1.3
        ),

        // tree-sitter-json: JSON grammar. The upstream tree-sitter org repo
        // ships a Package.swift as of v0.24.x; pinned to that release tag.
        .package(
            url: "https://github.com/tree-sitter/tree-sitter-json.git",
            revision: "ee35a6ebefcef0c5c416c0d1ccec7370cfca5a24"  // tag v0.24.8
        ),

        // tree-sitter-toml: TOML grammar is provided as a LOCAL target
        // (Sources/CTreeSitterTOML) rather than an external dependency.
        // Reason: the upstream SPM-supporting branch (mattmassicotte/tree-sitter-toml
        // feature/spm, commit bf4ceeb) omits scanner.c from its Package.swift,
        // producing undefined-symbol link errors. Sources vendored from that commit;
        // see Sources/CTreeSitterTOML/NOTICE for provenance and upgrade path.

        // tree-sitter-yaml: YAML grammar, also a LOCAL target
        // (Sources/CTreeSitterYAML). Reason: the package it came from
        // (mattmassicotte/tree-sitter-yaml) was deleted; see
        // Sources/CTreeSitterYAML/NOTICE for provenance and upgrade path.

        // Yams: YAML decode into TreeValue (ARCHITECTURE.md §6).
        // Lower bound matches LuaSwift's own constraint (from: "5.0.0") so
        // SPM can resolve a single shared version across the dependency graph.
        .package(
            url: "https://github.com/jpsim/Yams.git",
            from: "5.0.0"
        ),

        // TOMLKit: TOML decode and moonswift.toml project-file encode-modify-encode
        // (ARCHITECTURE.md §4.1, §6).
        .package(
            url: "https://github.com/LebJe/TOMLKit.git",
            from: "0.6.0"
        ),
    ],

    targets: [

        // MARK: - CTreeSitterTOML (local; vendored grammar sources)
        //
        // The upstream mattmassicotte/tree-sitter-toml feature/spm Package.swift
        // omits scanner.c, causing undefined-symbol link errors. The grammar
        // sources are vendored locally (parser.c + scanner.c) with provenance
        // documented in Sources/CTreeSitterTOML/NOTICE.

        .target(
            name: "CTreeSitterTOML",
            path: "Sources/CTreeSitterTOML",
            exclude: ["NOTICE", "LICENSE"],
            sources: [
                "src/parser.c",
                "src/scanner.c",
            ],
            resources: [
                .copy("queries")
            ],
            publicHeadersPath: "bindings/swift/TreeSitterTOML",
            cSettings: [.headerSearchPath("src")]
        ),

        // MARK: - CTreeSitterYAML (local; vendored grammar sources)
        //
        // The upstream package repository was deleted. scanner.cc includes
        // schema.generated.cc, which must therefore not be compiled by itself.

        .target(
            name: "CTreeSitterYAML",
            path: "Sources/CTreeSitterYAML",
            exclude: ["NOTICE", "LICENSE", "src/schema.generated.cc"],
            sources: [
                "src/parser.c",
                "src/scanner.cc",
            ],
            publicHeadersPath: "bindings/swift/TreeSitterYAML",
            cSettings: [.headerSearchPath("src")]
        ),

        // MARK: - CRatatuiFFI (env-switched; see declaration above)

        cRatatuiFFITarget,

        // MARK: - RatatuiKit
        //
        // Safe Swift overlay over CRatatuiFFI: status-code → thrown error
        // translation, event decoding, widget/cell-buffer wrappers, terminal
        // lifecycle including suspend/resume for $EDITOR.
        // The only Swift target that contains FFI calls (ARCHITECTURE.md §2).

        .target(
            name: "RatatuiKit",
            dependencies: [
                "CRatatuiFFI"
            ],
            path: "Sources/RatatuiKit",
            swiftSettings: swiftTargetSettings
        ),

        // MARK: - MoonSwiftCore
        //
        // Terminal-free domain logic: project file, source loading with
        // provenance, JSONPath subset, run/lint services, module catalog,
        // diagnostics, logging. Zero terminal I/O — fully unit-testable.
        // Coverage gate: ≥ 85% (PRD §10 / ARCHITECTURE.md §1).

        .target(
            name: "MoonSwiftCore",
            dependencies: [
                .product(name: "LuaSwift", package: "LuaSwift"),
                .product(name: "Collections", package: "swift-collections"),
                .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
                .product(name: "TreeSitterLua", package: "tree-sitter-lua"),
                .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
                "CTreeSitterTOML",
                "CTreeSitterYAML",
                .product(name: "Yams", package: "Yams"),
                .product(name: "TOMLKit", package: "TOMLKit"),
            ],
            path: "Sources/MoonSwiftCore",
            exclude: [
                // Provenance/licence note for the vendored msgpack codec — an
                // extension-less file SPM would otherwise flag as unhandled.
                "Vendor/MessagePackValue/NOTICE"
            ],
            resources: [
                // Vendored luacheck pure-Lua subset (F4.0 spike; F4.2 production).
                // Loaded at runtime by LintService via Bundle.module.
                // See Sources/MoonSwiftCore/Vendor/luacheck/NOTICE for provenance.
                .copy("Vendor/luacheck")
            ],
            swiftSettings: swiftTargetSettings
        ),

        // MARK: - MoonSwiftTUI
        //
        // Elm-style TUI core: AppState, AppEvent, Effect, Reducer, Renderer,
        // AppDriver, EventPump, EventChannel, Highlighter, ThemeEngine.
        // The single-writer state loop; depends on MoonSwiftCore and RatatuiKit.
        // MoonSwiftCore is imported here; RatatuiKit is its FFI bridge.

        .target(
            name: "MoonSwiftTUI",
            dependencies: [
                "MoonSwiftCore",
                "RatatuiKit",
                // Tree-sitter grammars and Swift overlay for the Highlighter component.
                // Lua is loaded eagerly at startup; JSON/YAML/TOML are lazy on first access.
                // (ARCHITECTURE.md §2 Highlighter row, §3a cold-start budget)
                .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
                .product(name: "TreeSitterLua", package: "tree-sitter-lua"),
                .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
                "CTreeSitterTOML",
                "CTreeSitterYAML",
                // Optional lua-language-server stdio LSP client (F7b, ARCH-01).
                .product(name: "LanguageClient", package: "LanguageClient"),
            ],
            path: "Sources/MoonSwiftTUI",
            swiftSettings: swiftTargetSettings
        ),

        // MARK: - mswift (executable)
        //
        // Entry point: arg parsing, signal handlers, terminal init,
        // AppDriver bootstrap, exit codes. Contains no domain or UI logic.

        .executableTarget(
            name: "mswift",
            dependencies: [
                "MoonSwiftTUI"
            ],
            path: "Sources/mswift",
            swiftSettings: swiftTargetSettings
        ),

        // MARK: - Test targets

        // MoonSwiftCore unit tests.
        // Uses Swift Testing (@Test / #expect). Coverage gate: ≥ 85%.
        // FFI is never linked in this target (ARCHITECTURE.md §5.1).
        .testTarget(
            name: "MoonSwiftCoreTests",
            dependencies: [
                "MoonSwiftCore"
            ],
            path: "Tests/MoonSwiftCoreTests",
            resources: [
                // Fixture TOML files for ProjectStore / ProjectFileCodec tests.
                .copy("Fixtures")
            ],
            swiftSettings: swiftTargetSettings
        ),

        // MoonSwiftTUI unit tests.
        // EventSource protocol lets tests drive the loop with scripted events;
        // no FFI link in this target (ARCHITECTURE.md §5.1).
        .testTarget(
            name: "MoonSwiftTUITests",
            dependencies: [
                "MoonSwiftTUI"
            ],
            path: "Tests/MoonSwiftTUITests",
            resources: [
                // Lua fixtures for HighlighterTests.
                .copy("Fixtures")
            ],
            swiftSettings: swiftTargetSettings
        ),

        // MoonSwiftPerfTests: performance benchmarks.
        // Six measurements (render pipeline, cancellation, pre-pass, luacheck,
        // source load, cold-start proxy) with 2× PRD thresholds to absorb CI
        // runner variance. NOT wired into ci.yml — see Tests/MoonSwiftPerfTests/
        // PerfTests.swift file header for rationale and local run instructions.
        .testTarget(
            name: "MoonSwiftPerfTests",
            dependencies: [
                "MoonSwiftTUI"
            ],
            path: "Tests/MoonSwiftPerfTests",
            swiftSettings: swiftTargetSettings
        ),

        // RatatuiKit unit tests.
        .testTarget(
            name: "RatatuiKitTests",
            dependencies: [
                "RatatuiKit"
            ],
            path: "Tests/RatatuiKitTests",
            swiftSettings: swiftTargetSettings
        ),
    ]
)
