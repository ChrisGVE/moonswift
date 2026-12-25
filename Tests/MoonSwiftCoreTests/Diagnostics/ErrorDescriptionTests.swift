// File: Tests/MoonSwiftCoreTests/Diagnostics/ErrorDescriptionTests.swift
// Location: MoonSwiftCoreTests/Diagnostics/
// Role: The errors shown to the user through `localizedDescription` give their
//       reason, not Foundation's "The operation couldn't be completed".
// Upstream: SpanLocator.swift, JSONPathError.swift, ProjectFileCodec.swift,
//           ProjectStore.swift, SessionEngineProtocol.swift, LuacheckLoader.swift

import Foundation
import Testing

@testable import MoonSwiftCore

@Suite("Error descriptions")
struct ErrorDescriptionTests {

    private static let file = URL(fileURLWithPath: "/project/moonswift.toml")

    @Test(
        "each error gives its reason",
        arguments: [
            (SpanLocatorError.parseFailed, "the file cannot be parsed"),
            (SpanLocatorError.nodeNotFound, "the field was not found in the file"),
            (
                SpanLocatorError.yamlAliasAtDesignatedPath,
                "the field is a YAML alias — designate the anchor"
            ),
            (
                JSONPathError.missingRoot(offset: 0),
                "JSONPath expression must start with $ (the root identifier)."
            ),
            (CodecError.missingRequiredKey("lua_version"), "the key \"lua_version\" is missing"),
            (
                StoreError.codecFailure(.missingRequiredKey("lua_version")),
                "the key \"lua_version\" is missing"
            ),
            (StoreError.fileAlreadyExists(url: file), "moonswift.toml already exists"),
            (
                StoreError.saveFailure(url: file, underlying: SpanLocatorError.parseFailed),
                "moonswift.toml cannot be written: the file cannot be parsed"
            ),
            (
                SessionEngineError.engineCreationFailed("boom"),
                "Failed to create session engine: boom"
            ),
            (
                LuacheckLoaderError.bundleResourceMissing("luacheck"),
                "Bundle resource missing: luacheck"
            ),
        ] as [(any Error, String)])
    func reason(error: any Error, expected: String) {
        #expect(error.localizedDescription == expected)
    }
}
