import ApplicationKit
import Foundation
import os
import StorageKit
import XCTest

/// Per-process read-only cache for repository scans shared across all
/// `ArchitectureDependencyTests` families.
private final class ArchitectureSourceCache: Sendable {
    private struct State {
        var contents: [String: String] = [:]
        var swiftFiles: [String: [String]] = [:]
        var codeOnly: [String: String] = [:]
        var imports: [String: [ArchitectureDependencyTestCase.SourceImport]] = [:]
    }

    static let shared = ArchitectureSourceCache()
    private static let importRegex = try! NSRegularExpression(
        pattern: #"(?m)^\s*(?:@preconcurrency\s+)?import\s+([A-Za-z0-9_]+)"#)

    private let state = OSAllocatedUnfairLock(initialState: State())

    private func cacheKey(repoRoot: URL, relative: String) -> String {
        let normalized = relative.split(separator: "/").joined(separator: "/")
        return repoRoot.standardizedFileURL.path + "\0" + normalized
    }

    func contents(of relativePath: String, under repoRoot: URL) throws -> String {
        let key = cacheKey(repoRoot: repoRoot, relative: relativePath)
        if let cached = state.withLock({ $0.contents[key] }) {
            return cached
        }
        let loaded = try String(
            contentsOf: repoRoot.appendingPathComponent(relativePath),
            encoding: .utf8)
        state.withLock { $0.contents[key] = loaded }
        return loaded
    }

    func swiftFiles(under relativeDirectory: String, repoRoot: URL) throws -> [String] {
        let key = cacheKey(repoRoot: repoRoot, relative: relativeDirectory)
        if let cached = state.withLock({ $0.swiftFiles[key] }) {
            return cached
        }
        let root = repoRoot.appendingPathComponent(relativeDirectory)
        guard let enumerator = FileManager.default.enumerator(atPath: root.path) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let files = enumerator.compactMap { $0 as? String }
            .filter { $0.hasSuffix(".swift") }
            .sorted()
        state.withLock { $0.swiftFiles[key] = files }
        return files
    }

    func codeOnly(of relativePath: String, under repoRoot: URL) throws -> String {
        let key = cacheKey(repoRoot: repoRoot, relative: relativePath)
        if let cached = state.withLock({ $0.codeOnly[key] }) {
            return cached
        }
        let raw = try contents(of: relativePath, under: repoRoot)
        let scanned = SwiftSourceScanner.codeOnly(raw)
        state.withLock { $0.codeOnly[key] = scanned }
        return scanned
    }

    func imports(
        under relativeDirectory: String,
        repoRoot: URL
    ) throws -> [ArchitectureDependencyTestCase.SourceImport] {
        let key = cacheKey(repoRoot: repoRoot, relative: relativeDirectory)
        if let cached = state.withLock({ $0.imports[key] }) {
            return cached
        }
        let files = try swiftFiles(under: relativeDirectory, repoRoot: repoRoot)
        let parsed = try files.flatMap { file -> [ArchitectureDependencyTestCase.SourceImport] in
            let relativePath = relativeDirectory + "/" + file
            let source = try contents(of: relativePath, under: repoRoot)
            let range = NSRange(source.startIndex..., in: source)
            return Self.importRegex.matches(in: source, range: range).compactMap { match in
                guard let moduleRange = Range(match.range(at: 1), in: source) else { return nil }
                return ArchitectureDependencyTestCase.SourceImport(
                    file: file,
                    module: String(source[moduleRange]))
            }
        }
        state.withLock { $0.imports[key] = parsed }
        return parsed
    }
}

/// Shared non-test base holding repository-scan helpers so large architecture
/// families can run as independent XCTestCase classes in parallel workers.
class ArchitectureDependencyTestCase: XCTestCase {
    static let packageTestRoots = [
        "Tests/PortavozKitTests", "Tests/PortavozAppTests", "Tests/PortavozTestSupport",
    ]
    static let appModuleImportPattern = #"(?m)^\s*(@testable\s+)?import\s+portavoz_app\b"#
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // Architecture
        .deletingLastPathComponent()   // PortavozKitTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // repository root
}

/// Root architecture ratchets and lightweight extension families.
final class ArchitectureDependencyTests: ArchitectureDependencyTestCase {

    func testArchitectureDocumentsCurrentStorageSchema() throws {
        let architecture = try Self.contents(of: "docs/ARCHITECTURE.md")
        XCTAssertTrue(architecture.contains("current schema version is \(StorageSchema.version)."))
    }

    func testSwiftSourceScannerHandlesCommentsRawStringsEscapesAndUTF8() {
        let source = """
        let a = "hello \\"world\\" café" // línea con acento
        /* outer /* nested café */ still comment */
        let raw = ##"raw \\##" still raw "# end"##
        let multi = \"\"\"
        triple "quote"
        \"\"\"
        let kept = 42
        """
        let scanned = SwiftSourceScanner.codeOnly(source)
        XCTAssertTrue(scanned.contains("let a ="))
        XCTAssertTrue(scanned.contains("let raw ="))
        XCTAssertTrue(scanned.contains("let multi ="))
        XCTAssertTrue(scanned.contains("let kept = 42"))
        XCTAssertFalse(scanned.contains("world"))
        XCTAssertFalse(scanned.contains("nested"))
        XCTAssertFalse(scanned.contains("triple"))
        XCTAssertEqual(
            scanned.split(separator: "\n", omittingEmptySubsequences: false).count,
            source.split(separator: "\n", omittingEmptySubsequences: false).count)
    }
}

extension ArchitectureDependencyTestCase {
    struct SourceImport {
        let file: String
        let module: String
    }

    struct CharacterCount: ApplicationUseCase {
        func execute(_ request: String) async throws -> Int { request.count }
    }

    static func meetingDetailModelContents() throws -> String {
        try [
            "Sources/portavoz-app/MeetingDetailModel.swift",
            "Sources/portavoz-app/MeetingDetailModel+Actions.swift",
            "Sources/portavoz-app/MeetingDetailModel+AudioEffects.swift",
            "Sources/portavoz-app/MeetingDetailModel+SpeakerNames.swift",
            "Sources/portavoz-app/MeetingDetailSpeakerNames.swift",
            "Sources/portavoz-app/MeetingDetailReviewAccumulator.swift",
            "Sources/portavoz-app/MeetingDetailMetadataSuggestionState.swift",
            "Sources/portavoz-app/MeetingDetailPerformanceTrace.swift",
        ].map(contents(of:)).joined()
    }

    static func recordingControllerContents() throws -> String {
        try [
            "Sources/portavoz-app/RecordingController.swift",
            "Sources/portavoz-app/RecordingController+LiveCapture.swift",
            "Sources/portavoz-app/RecordingController+LiveSummary.swift",
        ].map(contents(of:)).joined()
    }

    static func contents(of relativePath: String) throws -> String {
        try ArchitectureSourceCache.shared.contents(of: relativePath, under: repoRoot)
    }

    static func jsonObject(at relativePath: String) throws -> [String: Any] {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent(relativePath))
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func p95(in object: [String: Any], key: String) throws -> Double {
        let distribution = try XCTUnwrap(object[key] as? [String: Any])
        return try XCTUnwrap(distribution["p95Milliseconds"] as? Double)
    }

    static func p95(
        in object: [String: Any],
        key: String,
        nestedKey: String
    ) throws -> Double {
        let nested = try XCTUnwrap(object[key] as? [String: Any])
        return try p95(in: nested, key: nestedKey)
    }

    static func p95Bytes(in object: [String: Any], key: String) throws -> Int {
        let distribution = try XCTUnwrap(object[key] as? [String: Any])
        return try XCTUnwrap(distribution["p95Bytes"] as? Int)
    }

    static func imports(under relativeDirectory: String) throws -> [SourceImport] {
        try ArchitectureSourceCache.shared.imports(under: relativeDirectory, repoRoot: repoRoot)
    }

    /// - Parameter codeOnly: when true, comments and string literals are blanked
    ///   out before matching, so prose that merely quotes the pattern (a doc
    ///   comment, a regex written as a literal in a test) cannot trip a ratchet.
    static func sourceMatches(
        under relativeDirectory: String,
        pattern: String,
        codeOnly: Bool = false
    ) throws -> [String] {
        let files = try ArchitectureSourceCache.shared.swiftFiles(
            under: relativeDirectory, repoRoot: repoRoot)
        let regex = try NSRegularExpression(pattern: pattern)
        return try files.compactMap { file in
            let relativePath = relativeDirectory + "/" + file
            let source = codeOnly
                ? try ArchitectureSourceCache.shared.codeOnly(of: relativePath, under: repoRoot)
                : try ArchitectureSourceCache.shared.contents(of: relativePath, under: repoRoot)
            let range = NSRange(source.startIndex..., in: source)
            return regex.firstMatch(in: source, range: range) == nil ? nil : file
        }
    }

    static func synchronousMainActorXCTestMethods() throws -> [String] {
        try packageTestRoots.flatMap { relativeRoot -> [String] in
            let files = try ArchitectureSourceCache.shared.swiftFiles(
                under: relativeRoot, repoRoot: repoRoot)
            return try files.flatMap { file -> [String] in
                let source = try ArchitectureSourceCache.shared.contents(
                    of: relativeRoot + "/" + file,
                    under: repoRoot)
                return synchronousMainActorXCTestMethods(
                    in: source,
                    file: file)
            }
        }
    }

    static func synchronousMainActorXCTestMethods(
        in source: String,
        file: String
    ) -> [String] {
        let declarations = source.replacingOccurrences(
            of: #"(?m)^([\t ]*)@MainActor[\t ]+(?=(?:final[\t ]+)?(?:class|func)\b)"#,
            with: "$1@MainActor\n$1",
            options: .regularExpression)
        let lines = declarations.split(
            separator: "\n",
            omittingEmptySubsequences: false).map(String.init)
        var violations: [String] = []
        var lineIndex = 0

        while lineIndex < lines.count {
            guard lines[lineIndex].trimmingCharacters(in: .whitespaces)
                == "@MainActor"
            else {
                lineIndex += 1
                continue
            }

            var classIndex = lineIndex + 1
            while classIndex < lines.count {
                let trimmed = lines[classIndex]
                    .trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("@") {
                    classIndex += 1
                    continue
                }
                break
            }
            if classIndex < lines.count,
               lines[classIndex].trimmingCharacters(in: .whitespaces)
                .hasPrefix("func test") {
                if let name = synchronousXCTestMethodName(
                    at: classIndex, in: lines, before: lines.count) {
                    violations.append("\(file):\(name)")
                }
                lineIndex = classIndex + 1
                continue
            }
            guard classIndex < lines.count,
                  lines[classIndex].contains("class "),
                  lines[classIndex].contains(": XCTestCase"),
                  let classEnd = lines[(classIndex + 1)...].firstIndex(of: "}")
            else {
                lineIndex += 1
                continue
            }

            var methodIndex = classIndex + 1
            while methodIndex < classEnd {
                let line = lines[methodIndex]
                guard line.hasPrefix("    func test"),
                      !line.hasPrefix("        ")
                else {
                    methodIndex += 1
                    continue
                }

                if let name = synchronousXCTestMethodName(
                    at: methodIndex, in: lines, before: classEnd) {
                    violations.append("\(file):\(name)")
                }
                methodIndex += 1
            }
            lineIndex = classEnd + 1
        }
        return violations
    }

    static func synchronousXCTestMethodName(
        at start: Int,
        in lines: [String],
        before end: Int
    ) -> String? {
        var index = start
        var declaration = lines[index].trimmingCharacters(in: .whitespaces)
        while !declaration.contains("{") && index + 1 < end {
            index += 1
            declaration += "\n" + lines[index]
        }
        guard declaration.range(
            of: #"\basync\b"#,
            options: .regularExpression) == nil else { return nil }
        return String(declaration.dropFirst("func ".count).prefix { $0 != "(" })
    }
}

/// Blanks out Swift comments and string literals so an architectural regex
/// matches real code instead of prose. Elided characters become spaces and
/// newlines are preserved, so line-anchored patterns keep working and reported
/// offsets still line up with the original source. Raw strings (`#"…"#`) and
/// multi-line literals are recognized, which is what keeps a regex written as a
/// literal inside this suite from matching itself.
enum SwiftSourceScanner {
    /// UTF-8 byte scan: every Swift comment/string delimiter (`/`, `*`, `"`, `#`, `\`, `\n`)
    /// is single-byte ASCII (< 0x80) and never occurs as a multi-byte UTF-8 continuation byte.
    static func codeOnly(_ source: String) -> String {
        let bytes = Array(source.utf8)
        let count = bytes.count
        var output: [UInt8] = []
        output.reserveCapacity(count)

        let slash: UInt8 = 0x2F     // '/'
        let star: UInt8 = 0x2A      // '*'
        let quote: UInt8 = 0x22     // '"'
        let pound: UInt8 = 0x23     // '#'
        let backslash: UInt8 = 0x5C // '\'
        let newline: UInt8 = 0x0A   // '\n'
        let space: UInt8 = 0x20     // ' '

        @inline(__always)
        func blank(_ from: Int, _ to: Int) {
            var k = from
            while k < to {
                let byte = bytes[k]
                if byte == newline {
                    output.append(newline)
                } else if (byte & 0xC0) != 0x80 {
                    // Emit one space per Unicode scalar value (skip UTF-8 continuation bytes)
                    // so line and scalar offsets stay aligned with the original source.
                    output.append(space)
                }
                k += 1
            }
        }

        var i = 0
        while i < count {
            let b = bytes[i]
            if b == slash, i + 1 < count, bytes[i + 1] == slash {
                var end = i + 2
                while end < count, bytes[end] != newline { end += 1 }
                blank(i, end)
                i = end
            } else if b == slash, i + 1 < count, bytes[i + 1] == star {
                var depth = 1
                var end = i + 2
                while end < count, depth > 0 {
                    if bytes[end] == slash, end + 1 < count, bytes[end + 1] == star {
                        depth += 1
                        end += 2
                    } else if bytes[end] == star, end + 1 < count, bytes[end + 1] == slash {
                        depth -= 1
                        end += 2
                    } else {
                        end += 1
                    }
                }
                blank(i, end)
                i = end
            } else if b == quote || b == pound {
                var p = i
                while p < count, bytes[p] == pound { p += 1 }
                if p < count, bytes[p] == quote {
                    let pounds = p - i
                    let isTriple = p + 2 < count && bytes[p + 1] == quote && bytes[p + 2] == quote
                    let delimLen = isTriple ? 3 : 1
                    var cur = p + delimLen
                    while cur < count {
                        if bytes[cur] == backslash {
                            var matchEscape = true
                            var k = 0
                            while k < pounds {
                                if cur + 1 + k >= count || bytes[cur + 1 + k] != pound {
                                    matchEscape = false
                                    break
                                }
                                k += 1
                            }
                            if matchEscape {
                                cur = min(count, cur + 1 + pounds + 1)
                                continue
                            }
                        }
                        if bytes[cur] == quote {
                            let hasDelim = !isTriple
                                || (cur + 2 < count && bytes[cur + 1] == quote && bytes[cur + 2] == quote)
                            if hasDelim {
                                var matchPounds = true
                                var k = 0
                                while k < pounds {
                                    if cur + delimLen + k >= count || bytes[cur + delimLen + k] != pound {
                                        matchPounds = false
                                        break
                                    }
                                    k += 1
                                }
                                if matchPounds {
                                    cur += delimLen + pounds
                                    break
                                }
                            }
                        }
                        cur += 1
                    }
                    blank(i, cur)
                    i = cur
                } else {
                    output.append(b)
                    i += 1
                }
            } else {
                output.append(b)
                i += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }
}

struct TargetDeclaration {
    let name: String
    let dependencies: Set<String>
}

enum TargetManifestParser {
    static func declarations(in manifest: String) throws -> [String: TargetDeclaration] {
        let regex = try NSRegularExpression(
            pattern: #"\.(?:target|executableTarget|testTarget)\s*\("#)
        let fullRange = NSRange(manifest.startIndex..., in: manifest)
        return try regex.matches(in: manifest, range: fullRange).reduce(into: [:]) {
            result, match in
            guard let markerRange = Range(match.range, in: manifest),
                let open = manifest[markerRange].lastIndex(of: "(")
            else { return }
            let openIndex = manifest.index(markerRange.lowerBound, offsetBy:
                manifest[markerRange].distance(from: manifest[markerRange].startIndex, to: open))
            guard let closeIndex = closingDelimiter(
                in: manifest, from: openIndex, open: "(", close: ")")
            else { throw ParseError.unbalancedTarget }
            let block = String(manifest[markerRange.lowerBound...closeIndex])
            guard let declaration = try declaration(from: block) else { return }
            result[declaration.name] = declaration
        }
    }

    private static func declaration(from block: String) throws -> TargetDeclaration? {
        let nameRegex = try NSRegularExpression(pattern: #"\bname\s*:\s*\"([^\"]+)\""#)
        let fullRange = NSRange(block.startIndex..., in: block)
        guard let match = nameRegex.firstMatch(in: block, range: fullRange),
            let nameRange = Range(match.range(at: 1), in: block)
        else { return nil }
        let name = String(block[nameRange])
        guard let labelRange = block.range(of: "dependencies:") else {
            return TargetDeclaration(name: name, dependencies: [])
        }
        guard let open = block[labelRange.upperBound...].firstIndex(of: "[") else {
            throw ParseError.missingDependencyArray
        }
        guard let close = closingDelimiter(in: block, from: open, open: "[", close: "]") else {
            throw ParseError.unbalancedDependencies
        }
        let dependencySource = String(block[open...close])
        let stringRegex = try NSRegularExpression(pattern: #"\"([^\"]+)\""#)
        let dependencyRange = NSRange(dependencySource.startIndex..., in: dependencySource)
        let dependencies = Set(stringRegex.matches(
            in: dependencySource, range: dependencyRange).compactMap { match -> String? in
                guard let range = Range(match.range(at: 1), in: dependencySource) else { return nil }
                return String(dependencySource[range])
            })
        return TargetDeclaration(name: name, dependencies: dependencies)
    }

    private static func closingDelimiter(
        in source: String,
        from start: String.Index,
        open: Character,
        close: Character
    ) -> String.Index? {
        var depth = 0
        var state = LexicalState.code
        var index = start
        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)
            let nextCharacter = next < source.endIndex ? source[next] : nil
            switch state {
            case .code:
                if character == "/", nextCharacter == "/" { state = .lineComment }
                else if character == "/", nextCharacter == "*" { state = .blockComment }
                else if character == "\"" { state = .string }
                else if character == open { depth += 1 }
                else if character == close {
                    depth -= 1
                    if depth == 0 { return index }
                }
            case .string:
                if character == "\\" { index = next }
                else if character == "\"" { state = .code }
            case .lineComment:
                if character == "\n" { state = .code }
            case .blockComment:
                if character == "*", nextCharacter == "/" {
                    state = .code
                    index = next
                }
            }
            index = source.index(after: index)
        }
        return nil
    }

    private enum LexicalState {
        case code
        case string
        case lineComment
        case blockComment
    }

    private enum ParseError: Error {
        case unbalancedTarget
        case missingDependencyArray
        case unbalancedDependencies
    }
}
