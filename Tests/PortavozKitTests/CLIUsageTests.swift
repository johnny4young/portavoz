import Foundation
@testable import PortavozCLIKit
import XCTest

/// Every option a product command parses appears in that command's line of
/// the top-level usage, so `--help` cannot drift from the parsers again.
final class CLIUsageTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let parsers: [String: [String]] = [
        "record": ["CLIRecord"],
        "transcribe": ["CLITranscribe"],
        "diarize": ["CLIDiarize"],
        "der": ["CLIDer"],
        "summarize": ["CLISummarize"],
        "meetings": ["CLIMeetings", "CLIRefine"],
        "ask": ["CLIAsk"],
        "export": ["CLIExport"],
        "issues": ["CLIIssues"],
        "voice": ["CLIVoice"],
        "models": ["CLIModels"],
        "mcp": ["CLIMcp"],
        "bench-voice-distances": ["CLIBenchVoiceDistances"],
        "bench-m2": ["CLIBench"],
    ]

    func testUsageListsEveryParsedOption() throws {
        let blocks = Self.usageBlocks(PortavozCLI.usage)
        for (command, files) in Self.parsers {
            let block = try XCTUnwrap(blocks[command], "usage has no line for \(command)")
            for file in files {
                let source = try String(
                    contentsOf: Self.repoRoot.appendingPathComponent("Sources/portavoz-cli/\(file).swift"),
                    encoding: .utf8)
                for option in Self.optionLiterals(in: source) {
                    XCTAssertTrue(block.contains(option), "\(command) usage is missing \(option)")
                }
            }
        }
    }

    func testUsageListsTheProductCommands() {
        let blocks = Self.usageBlocks(PortavozCLI.usage)
        for command in ["ask", "issues", "secrets", "mcp"] {
            XCTAssertNotNil(blocks[command], command)
        }
        XCTAssertTrue(blocks["meetings"]?.contains("meetings refine") == true)
        XCTAssertTrue(blocks["secrets"]?.contains("set-linear-token") == true)
    }

    private static func optionLiterals(in source: String) -> Set<String> {
        let regex = try? NSRegularExpression(pattern: #""(--[a-z0-9][a-z0-9-]*)""#)
        let range = NSRange(source.startIndex..., in: source)
        return Set((regex?.matches(in: source, range: range) ?? []).compactMap {
            Range($0.range(at: 1), in: source).map { String(source[$0]) }
        })
    }

    /// Command name to its usage lines (first line plus indented continuations).
    private static func usageBlocks(_ usage: String) -> [String: String] {
        var blocks: [String: String] = [:]
        var current: String?
        for line in usage.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Options:") { break }
            if trimmed.hasPrefix("portavoz-cli ") {
                current = trimmed.split(separator: " ").dropFirst().first.map(String.init)
            } else if trimmed.isEmpty {
                current = nil
            }
            if let current { blocks[current, default: ""] += trimmed + "\n" }
        }
        return blocks
    }
}
