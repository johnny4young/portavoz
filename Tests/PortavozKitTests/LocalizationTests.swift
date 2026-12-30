import Foundation
import XCTest

final class LocalizationTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // file -> PortavozKitTests
        .deletingLastPathComponent()  // -> Tests
        .deletingLastPathComponent()  // -> repo root

    private static let catalogPaths = [
        "Resources/Localization/Portavoz/Localizable.xcstrings",
        "Resources/Localization/Portavoz/InfoPlist.xcstrings"
    ]

    func testCatalogKeysAreUniqueOnDisk() throws {
        for path in Self.catalogPaths {
            let raw = try String(
                contentsOf: Self.repoRoot.appendingPathComponent(path),
                encoding: .utf8)
            let keyLines = raw.split(separator: "\n").filter {
                $0.hasPrefix("    \"") && $0.hasSuffix("\": {")
            }
            let duplicates = Dictionary(grouping: keyLines, by: String.init)
                .filter { $0.value.count > 1 }
                .keys
                .sorted()
            XCTAssertTrue(
                duplicates.isEmpty,
                "\(path) has duplicate keys: \(duplicates.joined(separator: ", "))")
        }
    }

    func testEveryCatalogKeyHasSpanishTranslation() throws {
        for catalog in try Self.loadCatalogs() {
            XCTAssertFalse(catalog.strings.isEmpty, "\(catalog.path) must not be empty")
            for (key, value) in catalog.strings {
                let units = Self.esUnits(value)
                XCTAssertFalse(units.isEmpty, "\(catalog.path): '\(key)' has no es value")
                for unit in units {
                    XCTAssertEqual(
                        unit.state, "translated",
                        "\(catalog.path): '\(key)' is missing a translated es value")
                    XCTAssertFalse(
                        unit.value.isEmpty,
                        "\(catalog.path): '\(key)' has an empty es value")
                }
            }
        }
    }

    func testFormatPlaceholdersMatchSpanishTranslations() throws {
        for catalog in try Self.loadCatalogs() {
            for (key, value) in catalog.strings {
                for unit in Self.esUnits(value) {
                    XCTAssertEqual(
                        Self.placeholders(in: key),
                        Self.placeholders(in: unit.value),
                        "\(catalog.path): placeholder mismatch in '\(key)' -> '\(unit.value)'")
                }
            }
        }
    }

    func testSpanishMatchesEnglishOnlyForUntranslatableTerms() throws {
        let sameInBothLanguages: Set = [
            "%@ min", "%d h %d min", "%d min", "%d%%", "1:1", "Agenda", "App", "Apuntador", "Audio",
            "Brief", "Control", "Email", "English",
            "Español", "Feedback", "General", "GitHub", "HUD", "Literal", "Markdown", "OK", "h", "min",
            "Ollama (local)", "Original", "Portavoz", "Portavoz Pro", "Portavoz:", "Postmortem", "Pro", "Radar", "Slack", "Standup", "Web",
            "https://example.com/article"
        ]
        for catalog in try Self.loadCatalogs() {
            for (key, value) in catalog.strings {
                for unit in Self.esUnits(value) where unit.value == key {
                    XCTAssertTrue(
                        sameInBothLanguages.contains(key),
                        "\(catalog.path): '\(key)' is identical in Spanish; translate it or allow it here")
                }
            }
        }
    }

    func testCatalogsHaveNoStaleKeys() throws {
        for catalog in try Self.loadCatalogs() {
            let stale = catalog.strings.filter { $0.value["extractionState"] as? String == "stale" }.keys
            XCTAssertTrue(stale.isEmpty, "\(catalog.path) has stale keys: \(stale.sorted().joined(separator: ", "))")
        }
    }

    /// A key no source renders still costs a translation in every language.
    func testCatalogKeysAreReferencedBySource() throws {
        let keys = try Self.catalog(at: "Resources/Localization/Portavoz/Localizable.xcstrings").strings.keys
        let source = try Self.joinedSwiftSources()
        // Both sides of every quote, so an odd quote in a comment cannot hide a literal.
        let quoted = Set(source.utf8.split(separator: UInt8(ascii: "\"")).map { String(Substring($0)) })
        let corpus = Array(source.utf8)

        let unused = keys.filter { key in
            guard !quoted.contains(key) else { return false }
            let fragments = Self.literalFragments(of: key)
            return !fragments.isEmpty && !fragments.allSatisfy { Self.contains($0, in: corpus) }
        }
        XCTAssertTrue(
            unused.isEmpty,
            "Localizable.xcstrings keys no Swift source uses: \(unused.sorted().joined(separator: " | "))")
    }

    func testAppProseLiteralsAreCataloged() throws {
        let localizable = try Self.catalog(at: "Resources/Localization/Portavoz/Localizable.xcstrings")
        let keys = Set(localizable.strings.keys)
        let appDir = Self.repoRoot.appendingPathComponent("Sources/portavoz-app")
        let files = try FileManager.default.subpathsOfDirectory(atPath: appDir.path)
            .filter { $0.hasSuffix(".swift") }

        let regexes = try [
            #"(?:Text|Label|Button|Toggle|Menu|Section|Picker|TextField|SecureField|LabeledContent|ContentUnavailableView)\(\s*\"([^\"\\]+)\""#,
            #"\.(?:navigationTitle|alert|confirmationDialog|help)\(\s*\"([^\"\\]+)\""#,
            #"L10n\.(?:text|format)\(\s*\"([^\"\\]+)\""#
        ].map { try NSRegularExpression(pattern: $0) }
        // Wrapped prose, inline in `Text` or returned by a `LocalizedStringKey` property.
        let multilineProseRegex = try NSRegularExpression(
            pattern: #"(?:Text\(|return)\s*\"\"\"\n([\s\S]*?)\n[ \t]*\"\"\""#)
        // A `??` fallback makes the argument a `String`, which SwiftUI shows verbatim.
        let verbatimFallbackRegex = try NSRegularExpression(
            pattern: #"(?:Text|Label|Button)\([^()\"\n]*\?\?\s*\"[A-Z][a-z][^\"]*\""#)
        // Example values and glyphs read the same in every language.
        let untranslatable = Set(["https://api.openai.com/v1", "owner/name"])

        for file in files {
            let source = try String(contentsOf: appDir.appendingPathComponent(file), encoding: .utf8)
            for regex in regexes {
                let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
                for match in matches {
                    guard let range = Range(match.range(at: 1), in: source) else { continue }
                    let literal = String(source[range])
                    guard !literal.contains(#"\("#) else { continue }
                    guard literal.contains(where: \.isLetter), !untranslatable.contains(literal) else { continue }
                    XCTAssertTrue(keys.contains(literal), "Sources/portavoz-app/\(file): '\(literal)' is not in Localizable.xcstrings")
                }
            }
            XCTAssertNil(
                verbatimFallbackRegex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
                "Sources/portavoz-app/\(file): wrap the `??` fallback in L10n.text")
            for match in multilineProseRegex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let range = Range(match.range(at: 1), in: source) else { continue }
                let raw = String(source[range])
                guard !raw.contains(#"\("#) else { continue }
                let unfolded = raw
                    .replacingOccurrences(of: #"\\\n[ \t]*"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // A real line break means a Markdown fixture, not wrapped prose.
                guard !unfolded.contains("\n"), unfolded.contains(where: \.isLetter) else { continue }
                XCTAssertTrue(keys.contains(unfolded), "Sources/portavoz-app/\(file): '\(unfolded)' is not in Localizable.xcstrings")
            }
        }
    }

    /// `Text("Starts in \(minutes) min")` looks up "Starts in %lld min": the
    /// literal scan above cannot see it, so match its shape against the keys.
    func testInterpolatedAppProseHasACatalogKey() throws {
        let keys = try Self.catalog(at: "Resources/Localization/Portavoz/Localizable.xcstrings").strings.keys
        let appDir = Self.repoRoot.appendingPathComponent("Sources/portavoz-app")
        let interpolation = #"\\\((?:[^()"]|\((?:[^()"]|\([^()"]*\))*\))*\)"#
        let literal = #""((?:[^"\\\n]|\\[^(\n]|\#(interpolation))+)""#
        let localizedCallSites = try [
            #"(?:Text|Label|Button|Toggle|Menu|Section|Picker|TextField|SecureField|LabeledContent|ContentUnavailableView)\(\s*"#,
            #"\.(?:navigationTitle|alert|confirmationDialog|help)\(\s*"#
        ].map { try NSRegularExpression(pattern: $0 + literal) }
        // L10n interpolates before the lookup, so no catalog key can ever match.
        let l10nCallSite = try NSRegularExpression(pattern: #"L10n\.(?:text|format)\(\s*"# + literal)

        var missing: [String] = []
        for file in try FileManager.default.subpathsOfDirectory(atPath: appDir.path) where file.hasSuffix(".swift") {
            let source = try String(contentsOf: appDir.appendingPathComponent(file), encoding: .utf8)
            let whole = NSRange(source.startIndex..., in: source)
            for match in l10nCallSite.matches(in: source, range: whole) {
                guard let range = Range(match.range(at: 1), in: source) else { continue }
                let text = String(source[range])
                if text.contains(#"\("#) {
                    missing.append("Sources/portavoz-app/\(file): '\(text)' interpolates before L10n looks it up")
                }
            }
            for regex in localizedCallSites {
                for match in regex.matches(in: source, range: whole) {
                    guard let range = Range(match.range(at: 1), in: source) else { continue }
                    let text = String(source[range])
                    guard text.contains(#"\("#) else { continue }
                    let pieces = Self.split(text, at: interpolation)
                    let fixed = pieces.fixed.map(Self.unescaped)
                    guard fixed.joined().contains(where: \.isLetter) else { continue }
                    var shape = "^" + NSRegularExpression.escapedPattern(for: fixed[0])
                    for (value, tail) in zip(pieces.values, fixed.dropFirst()) {
                        shape += Self.placeholderPattern(for: value) + NSRegularExpression.escapedPattern(for: tail)
                    }
                    shape += "$"
                    if !keys.contains(where: { $0.range(of: shape, options: .regularExpression) != nil }) {
                        missing.append("Sources/portavoz-app/\(file): '\(text)'")
                    }
                }
            }
        }
        XCTAssertTrue(missing.isEmpty, "No catalog key for:\n" + missing.joined(separator: "\n"))
    }

    /// The literal text around each `\(…)`, and the interpolated expressions.
    private static func split(_ text: String, at interpolation: String) -> (fixed: [String], values: [String]) {
        let regex = try? NSRegularExpression(pattern: interpolation)
        var fixed: [String] = []
        var values: [String] = []
        var cursor = text.startIndex
        for match in regex?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
            guard let range = Range(match.range, in: text) else { continue }
            fixed.append(String(text[cursor..<range.lowerBound]))
            values.append(String(text[range]))
            cursor = range.upperBound
        }
        fixed.append(String(text[cursor...]))
        return (fixed, values)
    }

    /// The catalog stores the literal's characters, not its Swift escapes.
    private static func unescaped(_ literal: String) -> String {
        let escapes: [Character: String] = ["n": "\n", "t": "\t", "\"": "\"", "'": "'", "\\": "\\"]
        var result = ""
        var pendingBackslash = false
        for character in literal {
            if pendingBackslash {
                result += escapes[character] ?? "\\\(character)"
                pendingBackslash = false
            } else if character == "\\" {
                pendingBackslash = true
            } else {
                result.append(character)
            }
        }
        return result
    }

    /// SwiftUI picks the placeholder from the value's type: a count looks up an
    /// integer placeholder and formatted text `%@`, so a key of the wrong kind misses.
    private static func placeholderPattern(for value: String) -> String {
        let position = #"%(?:\d+\$)?"#
        if value.range(of: #"(?:\.count|Count)\)$"#, options: .regularExpression) != nil {
            return position + "(?:lld|ld|d|llu|lu|u)"
        }
        if value.range(of: #"\.formatted\(|, format:|^\\\((?:String|L10n\.)"#, options: .regularExpression) != nil {
            return position + "@"
        }
        return position + #"(?:\.\d+)?(?:lld|ld|llu|lu|lf|[@dDfFsScCuUxXo])"#
    }

    func testAppKitPanelChromeUsesExplicitLocalization() throws {
        let appDir = Self.repoRoot.appendingPathComponent("Sources/portavoz-app")
        let files = try FileManager.default.subpathsOfDirectory(atPath: appDir.path)
            .filter { $0.hasSuffix(".swift") }
        let regex = try NSRegularExpression(
            pattern: #"\.(?:prompt|message|title|nameFieldLabel)\s*=\s*\"([^\"\\]+)\""#)
        var failures: [String] = []
        for file in files {
            let source = try String(contentsOf: appDir.appendingPathComponent(file), encoding: .utf8)
            let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
            for match in matches {
                guard let range = Range(match.range(at: 1), in: source) else { continue }
                let literal = String(source[range])
                failures.append("Sources/portavoz-app/\(file): AppKit panel chrome '\(literal)' must use L10n.text/format")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testExporterProducesRuntimeStrings() throws {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-l10n-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let process = Process()
        process.currentDirectoryURL = Self.repoRoot
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", "scripts/export-localizations.mjs", destination.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        for locale in ["en", "es"] {
            XCTAssertTrue(
                FileManager.default.fileExists(
                    atPath: destination.appendingPathComponent("\(locale).lproj/Localizable.strings").path))
            XCTAssertTrue(
                FileManager.default.fileExists(
                    atPath: destination.appendingPathComponent("\(locale).lproj/InfoPlist.strings").path))
        }

        let englishInfo = try Self.stringsTable(
            at: destination.appendingPathComponent("en.lproj/InfoPlist.strings"))
        let spanishInfo = try Self.stringsTable(
            at: destination.appendingPathComponent("es.lproj/InfoPlist.strings"))
        XCTAssertEqual(
            englishInfo["NSMicrophoneUsageDescription"],
            "Portavoz records your microphone to transcribe your side of the meeting. Audio never leaves your Mac.")
        XCTAssertEqual(
            spanishInfo["NSMicrophoneUsageDescription"],
            "Portavoz graba tu micrófono para transcribir tus intervenciones en la reunión. El audio nunca sale de tu Mac.")
        XCTAssertEqual(
            englishInfo["NSRemindersFullAccessUsageDescription"],
            "Portavoz creates a reminder only after you preview and confirm it. It is saved to the Reminders list you choose, which may sync through that account.")
        XCTAssertEqual(
            spanishInfo["NSRemindersFullAccessUsageDescription"],
            "Portavoz crea un recordatorio solo después de que lo revises y confirmes. Se guarda en la lista de Recordatorios que elijas, que puede sincronizarse mediante esa cuenta.")
        XCTAssertEqual(spanishInfo["CFBundleDisplayName"], "Portavoz")
        XCTAssertNil(
            spanishInfo["Portavoz records your microphone to transcribe your side of the meeting. Audio never leaves your Mac."],
            "InfoPlist.strings must be keyed by Info.plist keys, not source values")
    }

    private struct Catalog {
        let path: String
        let strings: [String: [String: Any]]
    }

    private static func loadCatalogs() throws -> [Catalog] {
        try catalogPaths.map { try catalog(at: $0) }
    }

    private static func catalog(at path: String) throws -> Catalog {
        let url = repoRoot.appendingPathComponent(path)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = (object?["strings"] as? [String: [String: Any]]) ?? [:]
        return Catalog(path: path, strings: strings)
    }

    /// Every Swift source as one string, with `"a" + "b"` and `\`-continued
    /// literals joined and `\"` unescaped so a key reads as it does in the catalog.
    private static func joinedSwiftSources() throws -> String {
        let sources = repoRoot.appendingPathComponent("Sources")
        var joined = try FileManager.default.subpathsOfDirectory(atPath: sources.path)
            .filter { $0.hasSuffix(".swift") }
            .map { try String(contentsOf: sources.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
        for (pattern, replacement) in [(#""\s*\+\s*""#, ""), (#"\\\n\s*"#, ""), (#"\\""#, "\"")] {
            joined = joined.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return joined
    }

    /// The text between format placeholders: what an interpolated literal
    /// still shares with its catalog key. Short fragments prove nothing.
    private static func literalFragments(of key: String) -> [String] {
        key.replacingOccurrences(
            of: #"%(?:\d+\$)?(?:\.\d+)?(?:lld|ld|llu|lu|lf|[@dDfFsScCuUxXo])"#,
            with: "\u{0}", options: .regularExpression
        )
        .split(separator: "\u{0}")
        .map { String($0).replacingOccurrences(of: "%%", with: "%") }
        .filter { $0.trimmingCharacters(in: .whitespaces).count >= 4 }
    }

    private static func contains(_ needle: String, in corpus: [UInt8]) -> Bool {
        let bytes = Array(needle.utf8)
        return corpus.withUnsafeBytes { haystack in
            memmem(haystack.baseAddress, haystack.count, bytes, bytes.count) != nil
        }
    }

    private static func stringsTable(at url: URL) throws -> [String: String] {
        let table = NSDictionary(contentsOf: url) as? [String: String]
        return try XCTUnwrap(table, "Could not parse \(url.path)")
    }

    private static func esUnits(_ value: [String: Any]) -> [(state: String?, value: String)] {
        guard let es = (value["localizations"] as? [String: Any])?["es"] as? [String: Any] else {
            return []
        }
        if let unit = es["stringUnit"] as? [String: Any] {
            return [(unit["state"] as? String, unit["value"] as? String ?? "")]
        }
        return []
    }

    private static func placeholders(in text: String) -> [String] {
        let pattern = #"(?:%%|%(?:\d+\$)?(?:\.\d+)?(?:lld|ld|llu|lu|lf|[@dDfFsScCuUxXo]))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
            .filter { $0 != "%%" }
            .sorted()
    }
}
