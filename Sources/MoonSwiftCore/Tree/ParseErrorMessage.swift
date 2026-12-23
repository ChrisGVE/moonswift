// File: Sources/MoonSwiftCore/Tree/ParseErrorMessage.swift
// Location: MoonSwiftCore/Tree/
// Role: One-line text, with the line number, for the errors of the TOML and YAML
//       parsers. Their `localizedDescription` is only Foundation's "The operation
//       couldn't be completed", which hides the reason.
//
// Upstream: TOMLKit.TOMLParseError, Yams.YamlError
// Downstream: TreeDecoderTOML.swift, TreeDecoderYAML.swift, ProjectStore.swift

import Foundation
import TOMLKit
import Yams

/// The reason and line of a TOML or YAML parse error, as
/// `<reason>, line N` (ux-spec §4.2).
func parseErrorMessage(_ error: any Error) -> String {
    switch error {
    case let error as TOMLParseError:
        return "\(error.description), line \(error.source.begin.line)"
    case let error as YamlError:
        return yamlErrorMessage(error)
    default:
        return error.localizedDescription
    }
}

private func yamlErrorMessage(_ error: YamlError) -> String {
    switch error {
    case .scanner(let context, let problem, let mark, _),
        .parser(let context, let problem, let mark, _),
        .composer(let context, let problem, let mark, _):
        let reason = context.map { "\($0.text): \(problem)" } ?? problem
        return "\(reason), line \(mark.line)"
    case .duplicatedKeysInMapping(let duplicates, _):
        let keys = duplicates.keys.sorted().map { "\"\($0.string ?? "\($0.any)")\"" }
        let line = duplicates.values.joined().compactMap { $0.mark?.line }.min()
        return "duplicate key \(keys.joined(separator: ", "))" + (line.map { ", line \($0)" } ?? "")
    default:
        // The other descriptions put a source excerpt after the first line.
        return error.description.components(separatedBy: "\n")[0]
    }
}
