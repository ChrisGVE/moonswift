// File: Sources/MoonSwiftCore/Sources/SourceID.swift
// Location: MoonSwiftCore/Sources/
// Role: Stable identity for a loaded source fragment, keyed by the project-file
//       path and (for structured files) the normalized JSONPath and document
//       index. Used as the key in AppState.sources and throughout the event
//       system to correlate load results with navigator entries.
// Upstream: ProjectFile (SourceEntry, FieldDesignation)
// Downstream: SourceState, SourceStore, AppState.sources, AppEvent

import Foundation

// MARK: - SourceID

/// A stable, unique identifier for one Lua source fragment.
///
/// For a whole `.lua` file the identity is determined by the project-relative
/// file path alone. For a structured-file field it is further qualified by the
/// normalized JSONPath expression and the document index (YAML multi-document).
///
/// `SourceID` is `Hashable` and `Sendable` so it can serve as a dictionary key
/// in `AppState.sources` and travel across concurrency boundaries in events.
public struct SourceID: Sendable, Hashable, Equatable, CustomStringConvertible {

    // MARK: Fields

    /// Project-relative path to the source file (e.g. `"scripts/init.lua"`).
    public let path: String

    /// Normalized JSONPath selector for structured-file fragments. `nil` for
    /// whole `.lua` files.
    public let jsonpath: String?

    /// YAML multi-document index. Always `0` for JSON, TOML, and `.lua` files.
    public let document: Int

    // MARK: Initialiser

    public init(path: String, jsonpath: String? = nil, document: Int = 0) {
        self.path = path
        self.jsonpath = jsonpath
        self.document = document
    }

    // MARK: Display

    /// The navigator label: `<filename>` for whole files,
    /// `<filename>:<jsonpath>` for structured fields. Same form as
    /// `FragmentProvenance.displayName`, so a row keeps its name once loaded.
    public var displayName: String {
        let filename = (path as NSString).lastPathComponent
        guard let jsonpath else { return filename }
        return "\(filename):\(jsonpath)"
    }

    // MARK: CustomStringConvertible

    /// Human-readable description matching the display-name convention:
    /// `<path>` for whole files, `<path>:<jsonpath>` for structured fields.
    public var description: String {
        if let jsonpath {
            return "\(path):\(jsonpath)"
        }
        return path
    }
}

// MARK: - Expected IDs of a project entry

extension SourceEntry {

    /// The IDs this entry is expected to load, known before any file is read.
    ///
    /// One ID for a whole `.lua` file, one per field designation otherwise. A
    /// wildcard designation has a single ID here, its own expression; loading
    /// replaces it with the fields it matches (`SourceLoadEvent.resolved`).
    public var expectedSourceIDs: [SourceID] {
        guard !fields.isEmpty else { return [SourceID(path: path)] }
        return fields.map { field in
            let expression = try? JSONPathExpression(parsing: field.jsonpath)
            return SourceID(
                path: path,
                jsonpath: expression?.normalized ?? field.jsonpath,
                document: field.document
            )
        }
    }
}
