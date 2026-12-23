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
/// single-line context note for summary prompts (sent to a BYOK provider when one is selected).
public struct GlossaryEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let canonical: String
    public let kind: GlossaryEntityKind
    public let aliases: [String]
    public let roleOrNote: String?
    /// False for terms migrated from the flat list: they match exactly until the user picks a kind.
    /// Never encoded; presence in the typed JSON is what marks an entry typed.
    public private(set) var isTyped = true

    private enum CodingKeys: String, CodingKey {
        case canonical, kind, aliases, roleOrNote
    }

    public var id: String { canonical.lowercased() }

    /// A plain vocabulary term with nothing the flat list cannot carry.
    public var isBareTerm: Bool { kind == .term && aliases.isEmpty && roleOrNote == nil }

    public init(
        canonical: String,
        kind: GlossaryEntityKind = .term,
        aliases: [String] = [],
        roleOrNote: String? = nil,
        isTyped: Bool = true
    ) {
        self.isTyped = isTyped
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
    public static let maxAliasesPerEntry = 8
    public static let maxNoteLength = 80

    /// Decodes typed JSON entries and losslessly appends any plain comma/newline
    /// `customVocabulary` terms not already represented (defaulting to `.term`).
    /// Storage keeps every term; consumers bound what they prompt or normalize.
    public static func decode(entriesJSON: String, fallbackFlat: String) -> [GlossaryEntry] {
        var typedEntries: [GlossaryEntry] = []
        if !entriesJSON.isEmpty,
           let data = entriesJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([LossyGlossaryEntry].self, from: data) {
            typedEntries = decoded.compactMap(\.value)
        }
        var typedByID: [String: GlossaryEntry] = [:]
        for entry in typedEntries where !entry.canonical.isEmpty && typedByID[entry.id] == nil {
            typedByID[entry.id] = entry
        }
        var consumedIDs = Set<String>()
        var merged: [GlossaryEntry] = []
        for raw in VocabularyNormalizer.parse(fallbackFlat) {
            let fallback = GlossaryEntry(canonical: raw, isTyped: false)
            if let typed = typedByID[fallback.id] {
                if consumedIDs.insert(typed.id).inserted {
                    merged.append(typed)
                }
            } else {
                merged.append(fallback)
            }
        }
        for entry in typedEntries where !entry.canonical.isEmpty && !consumedIDs.contains(entry.id) {
            merged.append(entry)
        }
        return sanitized(merged)
    }

    /// Adds each comma- or newline-separated term the user typed, skipping ones already listed.
    public static func adding(_ typed: String, to entries: [GlossaryEntry]) -> [GlossaryEntry] {
        sanitized(entries + VocabularyNormalizer.parse(typed).map { GlossaryEntry(canonical: $0) })
    }

    /// Validates JSON shape without rejecting unknown future `kind` strings.
    public static func isValidEncoding(_ json: String) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)),
              let array = object as? [Any]
        else { return false }
        return array.allSatisfy(isValidRawEntry)
    }

    private static func isValidRawEntry(_ raw: Any) -> Bool {
        guard let dict = raw as? [String: Any],
              let canonical = dict["canonical"] as? String,
              !sanitizeTerm(canonical).isEmpty
        else { return false }
        if let kind = dict["kind"], !(kind is String) { return false }
        if let aliases = dict["aliases"], !(aliases is [String]) { return false }
        if let note = dict["roleOrNote"], !(note is NSNull), !(note is String) { return false }
        return true
    }

    /// Imported entries join by canonical name; one only replaces a bare `.term`
    /// so a typed entry on this Mac is never downgraded.
    public static func merged(_ current: [GlossaryEntry], with incoming: [GlossaryEntry]) -> [GlossaryEntry] {
        var result = current
        for entry in incoming {
            guard let index = result.firstIndex(where: { $0.id == entry.id }) else {
                result.append(entry)
                continue
            }
            if result[index].isBareTerm {
                result[index] = entry
            }
        }
        return sanitized(result)
    }

    /// Writes typed entries only; untyped terms stay in the flat list alone.
    public static func encode(_ entries: [GlossaryEntry]) -> String {
        let cleaned = sanitized(entries).filter(\.isTyped)
        // Sorted keys keep the text stable, so equal glossaries compare equal.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard !cleaned.isEmpty,
              let data = try? encoder.encode(cleaned),
              let string = String(data: data, encoding: .utf8)
        else { return "" }
        return string
    }

    public static func sanitized(_ entries: [GlossaryEntry]) -> [GlossaryEntry] {
        var result: [GlossaryEntry] = []
        var seen = Set<String>()
        for entry in entries {
            guard !entry.canonical.isEmpty,
                  seen.insert(entry.canonical.lowercased()).inserted
            else { continue }
            result.append(GlossaryEntry(
                canonical: entry.canonical,
                kind: entry.kind,
                aliases: Array(entry.aliases.prefix(maxAliasesPerEntry)),
                roleOrNote: entry.roleOrNote,
                isTyped: entry.isTyped))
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

    /// Aliases that could never become a rule for `canonical` (too short or long,
    /// the canonical itself, or a word inside it), so the editor can refuse them.
    public static func rejectedAliases(_ aliases: [String], canonical: String) -> [String] {
        let canonicalKey = VocabularyNormalizer.fold(sanitizeTerm(canonical))
        return aliases.map(sanitizeTerm).filter { alias in
            VocabularyNormalizer.fold(alias) == canonicalKey
                || !VocabularyCorrectionEngine.isStructurallyValid(VocabularyCorrection(wrong: alias, right: canonical))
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
