import Foundation

/// Entity role assigned to a glossary entry so speaker naming and summaries
/// never conflate organizations or products with human participants.
public enum GlossaryEntityKind: String, Codable, CaseIterable, Sendable {
    case term
    case person
    case organization
    case product

    public var isHumanEligible: Bool {
        self == .term || self == .person
    }
}

/// A typed personal-vocabulary entry with optional aliases and a short,
/// single-line context note for local summary prompts.
public struct GlossaryEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let canonical: String
    public let kind: GlossaryEntityKind
    public let aliases: [String]
    public let roleOrNote: String?

    public var id: String { canonical.lowercased() }

    public init(
        canonical: String,
        kind: GlossaryEntityKind = .term,
        aliases: [String] = [],
        roleOrNote: String? = nil
    ) {
        let normalizedCanonical = GlossaryStore.sanitizeTerm(canonical)
        self.canonical = normalizedCanonical
        self.kind = kind
        let canonicalKey = VocabularyNormalizer.fold(normalizedCanonical)
        var seen = Set<String>([canonicalKey])
        self.aliases = aliases.compactMap { raw in
            let cleaned = GlossaryStore.sanitizeTerm(raw)
            guard cleaned.count >= 2, seen.insert(VocabularyNormalizer.fold(cleaned)).inserted else {
                return nil
            }
            return cleaned
        }
        self.roleOrNote = GlossaryStore.sanitizeNote(roleOrNote)
    }

    public func with(
        kind: GlossaryEntityKind? = nil,
        aliases: [String]? = nil,
        roleOrNote: String?? = nil
    ) -> GlossaryEntry {
        GlossaryEntry(
            canonical: canonical,
            kind: kind ?? self.kind,
            aliases: aliases ?? self.aliases,
            roleOrNote: roleOrNote ?? self.roleOrNote)
    }
}

/// Lossless migration, persistence, and projection helpers for typed glossary entries.
public enum GlossaryStore {
    public static let maxEntries = 100
    public static let maxAliasesPerEntry = 8
    public static let maxNoteLength = 80
    public static let maxTermLength = 64

    /// Decodes typed JSON entries and losslessly appends any plain comma/newline
    /// `customVocabulary` terms not already represented (defaulting to `.term`).
    public static func decode(entriesJSON: String, fallbackFlat: String) -> [GlossaryEntry] {
        var result: [GlossaryEntry] = []
        var seen = Set<String>()

        func append(_ entry: GlossaryEntry) {
            guard !entry.canonical.isEmpty,
                  result.count < maxEntries,
                  seen.insert(entry.canonical.lowercased()).inserted
            else { return }
            let boundedAliases = Array(entry.aliases.prefix(maxAliasesPerEntry))
            result.append(GlossaryEntry(
                canonical: entry.canonical,
                kind: entry.kind,
                aliases: boundedAliases,
                roleOrNote: entry.roleOrNote))
        }

        if !entriesJSON.isEmpty,
           let data = entriesJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([LossyGlossaryEntry].self, from: data) {
            for entry in decoded.compactMap(\.value) {
                append(entry)
            }
        }
        for term in VocabularyNormalizer.parse(fallbackFlat) {
            append(GlossaryEntry(canonical: term, kind: .term))
        }
        return result
    }

    public static func encode(_ entries: [GlossaryEntry]) -> String {
        let cleaned = sanitized(entries)
        guard !cleaned.isEmpty,
              let data = try? JSONEncoder().encode(cleaned),
              let string = String(data: data, encoding: .utf8)
        else { return "" }
        return string
    }

    public static func sanitized(_ entries: [GlossaryEntry]) -> [GlossaryEntry] {
        var result: [GlossaryEntry] = []
        var seen = Set<String>()
        for entry in entries {
            guard !entry.canonical.isEmpty,
                  result.count < maxEntries,
                  seen.insert(entry.canonical.lowercased()).inserted
            else { continue }
            result.append(GlossaryEntry(
                canonical: entry.canonical,
                kind: entry.kind,
                aliases: Array(entry.aliases.prefix(maxAliasesPerEntry)),
                roleOrNote: entry.roleOrNote))
        }
        return result
    }

    public static func plainTerms(_ entries: [GlossaryEntry]) -> [String] {
        var seen = Set<String>()
        return sanitized(entries).compactMap { entry in
            guard seen.insert(entry.canonical.lowercased()).inserted else { return nil }
            return entry.canonical
        }
    }

    /// Converts explicit entry aliases into deterministic exact-match rules.
    public static func aliasCorrections(from entries: [GlossaryEntry]) -> [VocabularyCorrection] {
        var rules: [VocabularyCorrection] = []
        for entry in sanitized(entries) {
            for alias in entry.aliases {
                rules.append(VocabularyCorrection(wrong: alias, right: entry.canonical))
            }
        }
        return rules
    }

    /// Normalized keys for `.organization` and `.product` names and aliases,
    /// excluded from speaker-name proposals and action-item ownership.
    public static func excludedSpeakerNames(from entries: [GlossaryEntry]) -> Set<String> {
        var keys = Set<String>()
        for entry in entries where !entry.kind.isHumanEligible {
            if let key = PersonAliasNormalizer.normalize(entry.canonical) {
                keys.insert(key)
            }
            for alias in entry.aliases {
                if let key = PersonAliasNormalizer.normalize(alias) {
                    keys.insert(key)
                }
            }
        }
        return keys
    }

    /// Deterministic fingerprint payload fragment distinguishing kinds, aliases, and notes.
    public static func fingerprintPayload(
        entries: [GlossaryEntry],
        flatTerms: [String]
    ) -> String {
        let cleaned = sanitized(entries)
        guard !cleaned.isEmpty else {
            return flatTerms.joined(separator: ",")
        }
        let encodedEntries = cleaned.map { entry in
            let aliases = entry.aliases.joined(separator: ";")
            let note = entry.roleOrNote ?? ""
            return "\(entry.canonical)|\(entry.kind.rawValue)|\(aliases)|\(note)"
        }
        var seen = Set(cleaned.map { $0.canonical.lowercased() })
        let extraFlat = flatTerms.filter {
            let trimmed = sanitizeTerm($0)
            return !trimmed.isEmpty && seen.insert(trimmed.lowercased()).inserted
        }
        return (encodedEntries + extraFlat).joined(separator: ",")
    }

    public static func sanitizeTerm(_ raw: String) -> String {
        let collapsed = raw.precomposedStringWithCanonicalMapping
            .unicodeScalars
            .map { scalar -> Character in
                if scalar.properties.generalCategory == .control || scalar == "\u{1F}" {
                    return " "
                }
                return Character(scalar)
            }
        return String(collapsed)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .prefix(maxTermLength)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Keeps notes single-line, bounded, and free of control characters or
    /// prompt-delimiter characters.
    public static func sanitizeNote(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.precomposedStringWithCanonicalMapping
            .unicodeScalars
            .map { scalar -> Character in
                if scalar.properties.generalCategory == .control
                    || scalar == "\u{1F}" || scalar == "`"
                    || scalar == "<" || scalar == ">" || scalar == "[" || scalar == "]" {
                    return " "
                }
                return Character(scalar)
            }
        let collapsed = String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(maxNoteLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct LossyGlossaryEntry: Decodable {
        let value: GlossaryEntry?

        init(from decoder: any Decoder) throws {
            value = try? GlossaryEntry(from: decoder)
        }
    }
}
