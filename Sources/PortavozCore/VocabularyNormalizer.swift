import Foundation

/// Deterministic 0-shot post-ASR vocabulary normalizer ported from Secreteo's
/// MIT vocabulary normalizer. Fixes casing, split compounds, spoken
/// dot terms, and safe bilingual phonetic near-misses while protecting URLs,
/// emails, paths, handles, explicit learned spans, and real EN/ES words.
public enum VocabularyNormalizer {
    public static let maximumTerms = 100
    private static let minimumCompoundLength = 5
    private static let minimumFuzzyLength = 6
    private static let minimumJoinedPunctuatedLength = 4
    private static let minimumPluralStemLength = 4
    private static let apostrophes: Set<Character> = ["'", "\u{2019}"]
    private static let contractionStems: Set<String> = [
        "it", "he", "she", "that", "what", "who", "there", "here", "let", "where", "when", "why", "how"
    ]
    private static let topLevelDomains = ["com", "org", "net", "io", "dev", "co", "ai", "app", "edu", "gov", "mx"]
    private static let determiners: Set<String> = [
        "the", "a", "an", "el", "la", "los", "las", "un", "una", "unos", "unas",
        "this", "that", "our", "my", "your", "esta", "este", "esa", "ese", "mi", "tu", "su", "nuestra"
    ]

    private struct Entry {
        let spelling: String
        let parts: [String]
        let foldedJoined: String
        let phoneticKey: String
        let hasInternalDot: Bool
        let hasInternalApostrophe: Bool
        let isSpaceFree: Bool
        let camelSplitOffsets: Set<Int>
        var exactOnly = false
    }

    private struct Token {
        let range: Range<String.Index>
        let text: String
        let folded: String
        let precededByApostrophe: Bool
        let followedByApostrophe: Bool
        let followedByPossessiveS: Bool
        let precededByHyphen: Bool
        let followedByHyphen: Bool
    }

    private static let protectedExpression: NSRegularExpression? = {
        let tlds = topLevelDomains.joined(separator: "|")
        let pattern =
            #"(?:https?://|www\.)[^\s]+[^\s.,;:!?)\]]"#
            + #"|[\w.+-]+@[\w-]+(?:\.[\w-]+)+"#
            + #"|(?<![\w@])[@#][\p{L}\p{N}_]+"#
            + #"|(?<![\p{L}\p{N}])(?:[\p{L}\p{N}_-]+\.)+(?:"# + tlds + #")(?![\p{L}\p{N}])"#
            + #"|(?:~|\.\.?|[\p{L}\p{N}_-]+)?(?:/[\p{L}\p{N}_.-]+){2,}"#
            + #"|(?:~|\.\.?)/[\p{L}\p{N}_.-]+"#
            + #"|(?<!\S)/[\p{L}\p{N}_.-]+"#
            + #"|[\p{L}\p{N}_-]+/[\p{L}\p{N}_-]+\.[\p{L}\p{N}_-]+"#
            + #"|[^\s]*\\[^\s]+"#
            + #"|[\p{L}\p{N}]*_[\p{L}\p{N}_]+"#
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    private static let tokenExpression = try? NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#)

    public static func parse(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func applying(
        _ vocabulary: [String],
        to rawText: String,
        claimed: (String) -> Bool = { _ in false },
        exactOnly: Set<String> = [],
        lexicon: VocabularyLexicon = .system
    ) -> String {
        // People never fuzzy-match: NLEmbedding has no names, so "Daniel" would become "Daniela".
        let exactKeys = Set(exactOnly.map(fold))
        let entries = prepareEntries(vocabulary).map { entry in
            var copy = entry
            copy.exactOnly = exactKeys.contains(fold(entry.spelling))
            return copy
        }
        guard !entries.isEmpty, !rawText.isEmpty else { return rawText }
        let text = rawText.precomposedStringWithCanonicalMapping
        let dotEntries = Set(entries.filter(\.hasInternalDot).map { fold($0.spelling) })
        let protected = protectedRanges(in: text, exemptDotTerms: dotEntries)
        let tokens = extractTokens(in: text, excluding: protected)
        guard !tokens.isEmpty else { return rawText }

        let edits = collectEdits(tokens: tokens, in: text, entries: entries, claimed: claimed, lexicon: lexicon)
        guard !edits.isEmpty else { return rawText }
        var output = text
        for (range, replacement) in edits.reversed() {
            output.replaceSubrange(range, with: replacement)
        }
        return output
    }

    private static func collectEdits(
        tokens: [Token], in text: String, entries: [Entry],
        claimed: (String) -> Bool, lexicon: VocabularyLexicon
    ) -> [(Range<String.Index>, String)] {
        let multiWord = entries.filter { $0.parts.count > 1 }
            .sorted { ($0.parts.count, $0.spelling.count) > ($1.parts.count, $1.spelling.count) }
        let singleWord = entries.filter { $0.parts.count == 1 }
        var exactSingle = Dictionary(singleWord.map { ($0.foldedJoined, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in multiWord where entry.isSpaceFree && entry.foldedJoined.count >= minimumJoinedPunctuatedLength {
            exactSingle[entry.foldedJoined] = exactSingle[entry.foldedJoined] ?? entry
        }
        let approximate = singleWord.filter { !$0.exactOnly }
        let compounds = Dictionary(
            approximate.filter { $0.foldedJoined.count >= minimumCompoundLength }.map { ($0.foldedJoined, $0) },
            uniquingKeysWith: { first, _ in first })
        let fuzzyPool = approximate.filter { $0.foldedJoined.count >= minimumFuzzyLength }
        let dotEntries = entries.filter { $0.hasInternalDot && $0.isSpaceFree && $0.parts.count == 2 }
        let structuredPool = entries.filter {
            !$0.exactOnly && $0.isSpaceFree && $0.foldedJoined.count >= minimumFuzzyLength
                && (!$0.camelSplitOffsets.isEmpty || $0.hasInternalDot)
        }

        var edits: [(Range<String.Index>, String)] = []
        var index = 0
        while index < tokens.count {
            if let (endIndex, replacement) = matchMultiWord(
                at: index, tokens: tokens, in: text, entries: multiWord, claimed: claimed, lexicon: lexicon) {
                let span = tokens[index].range.lowerBound..<tokens[endIndex].range.upperBound
                if text[span] != replacement { edits.append((span, replacement)) }
                index = endIndex + 1
                continue
            }
            if let replacement = matchSpokenDotTerm(
                at: index, tokens: tokens, in: text, entries: dotEntries, claimed: claimed) {
                let span = tokens[index].range.lowerBound..<tokens[index + 2].range.upperBound
                if text[span] != replacement { edits.append((span, replacement)) }
                index += 3
                continue
            }
            if let replacement = matchSplitCompound(
                at: index, tokens: tokens, in: text, compounds: compounds, claimed: claimed, lexicon: lexicon) {
                let span = tokens[index].range.lowerBound..<tokens[index + 1].range.upperBound
                if text[span] != replacement { edits.append((span, replacement)) }
                index += 2
                continue
            }
            if let replacement = matchFuzzySplitCompound(
                at: index, tokens: tokens, in: text, pool: structuredPool, claimed: claimed, lexicon: lexicon) {
                let span = tokens[index].range.lowerBound..<tokens[index + 1].range.upperBound
                if text[span] != replacement { edits.append((span, replacement)) }
                index += 2
                continue
            }
            if let replacement = matchSingle(
                token: tokens[index], exactSingle: exactSingle, fuzzyPool: fuzzyPool,
                claimed: claimed, lexicon: lexicon) {
                edits.append((tokens[index].range, replacement))
            }
            index += 1
        }
        return edits
    }

    private static func matchSingle(
        token: Token, exactSingle: [String: Entry], fuzzyPool: [Entry],
        claimed: (String) -> Bool, lexicon: VocabularyLexicon
    ) -> String? {
        guard !token.precededByApostrophe else { return nil }
        guard !token.followedByApostrophe || token.followedByPossessiveS else { return nil }
        guard !claimed(token.text) else { return nil }
        if let entry = exactSingle[token.folded] {
            guard token.text != entry.spelling else { return nil }
            // "go" stays "go" for "Go"; inner capitals like "GitHub" still mark a term.
            if isPlainCapitalization(entry.spelling) || isShortAcronym(entry.spelling),
               !isUnknownToBothDictionaries(token, lexicon: lexicon) {
                return nil
            }
            return entry.spelling
        }
        if let plural = matchPlural(token: token, exactSingle: exactSingle, lexicon: lexicon) {
            return plural
        }
        return matchFuzzy(token: token, pool: fuzzyPool, lexicon: lexicon)?.spelling
    }

    private static func matchPlural(
        token: Token, exactSingle: [String: Entry], lexicon: VocabularyLexicon
    ) -> String? {
        guard token.folded.hasSuffix("s") else { return nil }
        let stem = String(token.folded.dropLast())
        guard stem.count >= minimumPluralStemLength,
              let entry = exactSingle[stem], !entry.exactOnly,
              !entry.foldedJoined.hasSuffix("s"),
              isUnknownToBothDictionaries(token, lexicon: lexicon) else { return nil }
        let pluralSpelling = entry.spelling + "s"
        return token.text != pluralSpelling ? pluralSpelling : nil
    }

    private static func prepareEntries(_ raw: [String]) -> [Entry] {
        var seen = Set<String>()
        var result: [Entry] = []
        for term in raw {
            let trimmed = term.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline) else { continue }
            // Tokens are alphanumeric, so ".NET" or "Inc." would replace only the bare word.
            guard let first = trimmed.unicodeScalars.first, let last = trimmed.unicodeScalars.last,
                  CharacterSet.alphanumerics.contains(first),
                  CharacterSet.alphanumerics.contains(last) || CharacterSet.nonBaseCharacters.contains(last)
            else { continue }
            let parts = splitAlphanumeric(trimmed).map(fold)
            let joined = parts.joined()
            guard joined.count >= 2 else { continue }
            guard trimmed.unicodeScalars.allSatisfy({ scalar in
                CharacterSet.alphanumerics.contains(scalar)
                    || CharacterSet.nonBaseCharacters.contains(scalar)
                    || scalar == " " || scalar == "-" || scalar == "_"
                    || scalar == "." || scalar == "'" || scalar == "\u{2019}"
            }) else { continue }
            guard seen.insert(fold(trimmed)).inserted else { continue }
            let isSpaceFree = !trimmed.contains(" ")
            result.append(Entry(
                spelling: trimmed, parts: parts, foldedJoined: joined,
                phoneticKey: isSpaceFree ? bilingualPhoneticKey(joined) : "",
                hasInternalDot: trimmed.contains("."),
                hasInternalApostrophe: trimmed.contains("'") || trimmed.contains("\u{2019}"),
                isSpaceFree: isSpaceFree,
                camelSplitOffsets: parts.count == 1 ? camelSplitOffsets(for: trimmed) : []))
            if result.count >= maximumTerms { break }
        }
        return result
    }

    private static func camelSplitOffsets(for spelling: String) -> Set<Int> {
        var offsets = Set<Int>()
        var previous: Character?
        var foldedCount = 0
        for character in spelling {
            if let prev = previous, prev.isLowercase || prev.isNumber, character.isUppercase {
                offsets.insert(foldedCount)
            }
            foldedCount += fold(String(character)).count
            previous = character
        }
        return offsets
    }

    private static func matchMultiWord(
        at start: Int, tokens: [Token], in text: String, entries: [Entry],
        claimed: (String) -> Bool, lexicon: VocabularyLexicon
    ) -> (Int, String)? {
        for entry in entries {
            let count = entry.parts.count
            guard start + count <= tokens.count else { continue }
            var matched = true
            for offset in 0..<count {
                if tokens[start + offset].folded != entry.parts[offset] {
                    matched = false
                    break
                }
                if offset > 0 {
                    let prevEnd = tokens[start + offset - 1].range.upperBound
                    let sep = text[prevEnd..<tokens[start + offset].range.lowerBound]
                    if !isAllowedPhraseSeparator(sep, entry: entry) {
                        matched = false
                        break
                    }
                }
            }
            guard matched else { continue }
            // A plain-capitalized phrase of dictionary words ("Don’t") is ordinary prose.
            let words = tokens[start..<(start + count)].filter { $0.folded.count >= 2 }
            if isPlainCapitalization(entry.spelling),
               words.allSatisfy({ !isUnknownToBothDictionaries($0, lexicon: lexicon) }) { continue }
            let span = tokens[start].range.lowerBound..<tokens[start + count - 1].range.upperBound
            guard !claimed(String(text[span])) else { continue }
            return (start + count - 1, entry.spelling)
        }
        return nil
    }

    private static func matchSplitCompound(
        at start: Int, tokens: [Token], in text: String,
        compounds: [String: Entry], claimed: (String) -> Bool, lexicon: VocabularyLexicon
    ) -> String? {
        guard start + 1 < tokens.count else { return nil }
        let first = tokens[start]
        let second = tokens[start + 1]
        guard !first.precededByApostrophe, !first.followedByApostrophe,
              !second.precededByApostrophe, !second.followedByApostrophe,
              !first.precededByHyphen, !second.followedByHyphen else { return nil }
        let sep = text[first.range.upperBound..<second.range.lowerBound]
        guard sep == " " || sep == "-" else { return nil }
        let joined = first.folded + second.folded
        guard let entry = compounds[joined] else { return nil }
        // Space-separated pairs only join at an internal camelCase boundary (Fast|API, mac|OS).
        if sep == " ", !entry.camelSplitOffsets.contains(first.folded.count) { return nil }
        // "linked in" and "one drive" are ordinary prose; join only when one half is not a word.
        if sep == " ", !isUnknownToBothDictionaries(first, lexicon: lexicon),
           !isUnknownToBothDictionaries(second, lexicon: lexicon) { return nil }
        let span = first.range.lowerBound..<second.range.upperBound
        guard !claimed(String(text[span])) else { return nil }
        return entry.spelling
    }

    private static func matchFuzzy(token: Token, pool: [Entry], lexicon: VocabularyLexicon) -> Entry? {
        guard token.folded.count >= minimumFuzzyLength, !pool.isEmpty else { return nil }
        let distanceOne = pool.filter { entry in
            abs(entry.foldedJoined.count - token.folded.count) <= 1
                && token.folded != entry.foldedJoined + "s"
                && entry.foldedJoined != token.folded + "s"
                && initialsCompatible(token.folded, entry.foldedJoined)
                && damerauLevenshteinDistance(token.folded, entry.foldedJoined, limit: 1) == 1
        }
        let winner: Entry?
        if distanceOne.count == 1 {
            winner = distanceOne.first
        } else if distanceOne.isEmpty {
            let tokenHasDiacritics = token.text.lowercased() != token.folded
            let tokenPhonetic = bilingualPhoneticKey(token.folded)
            let phonetic = pool.filter { entry in
                !entry.phoneticKey.isEmpty
                    && entry.foldedJoined.count >= 6
                    && !(tokenHasDiacritics && entry.spelling.lowercased() == entry.foldedJoined)
                    && entry.phoneticKey == tokenPhonetic
                    && abs(entry.foldedJoined.count - token.folded.count) <= 2
                    && token.folded != entry.foldedJoined + "s"
                    && entry.foldedJoined != token.folded + "s"
                    && phoneticInitialsCompatible(
                        token.folded, entry.foldedJoined,
                        tokenKey: tokenPhonetic, entryKey: entry.phoneticKey)
                    && damerauLevenshteinDistance(token.folded, entry.foldedJoined, limit: 2) <= 2
            }
            winner = phonetic.count == 1 ? phonetic.first : nil
        } else {
            winner = nil
        }
        guard let winner, isUnknownToBothDictionaries(token, lexicon: lexicon) else { return nil }
        return winner
    }

    private static func isPlainCapitalization(_ spelling: String) -> Bool {
        !spelling.dropFirst().contains(where: \.isUppercase)
    }

    /// "IT", "US", "AM": short acronyms that collide with everyday words.
    private static func isShortAcronym(_ spelling: String) -> Bool {
        spelling.count <= 3 && spelling.allSatisfy { $0.isLetter && $0.isUppercase }
    }

    private static func isUnknownToBothDictionaries(_ token: Token, lexicon: VocabularyLexicon) -> Bool {
        let lowered = token.text.lowercased()
        guard lexicon.contains(lowered, false) == false,
              lexicon.contains(lowered, true) == false else { return false }
        if token.text != lowered {
            guard lexicon.contains(token.text, false) == false,
                  lexicon.contains(token.text, true) == false else { return false }
        }
        return true
    }

    private static func isAllowedPhraseSeparator(_ separator: Substring, entry: Entry) -> Bool {
        if separator == " " || separator == "-" { return true }
        if entry.hasInternalDot, separator == "." { return true }
        if entry.hasInternalApostrophe, separator == "'" || separator == "\u{2019}" { return true }
        return false
    }

    private static func protectedRanges(
        in text: String, exemptDotTerms: Set<String>
    ) -> [Range<String.Index>] {
        guard let protectedExpression else { return [] }
        return protectedExpression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { match in
                guard let range = Range(match.range, in: text) else { return nil }
                if !exemptDotTerms.isEmpty, exemptDotTerms.contains(fold(String(text[range]))) {
                    return nil
                }
                return range
            }
    }

    private static func extractTokens(in text: String, excluding protected: [Range<String.Index>]) -> [Token] {
        guard let tokenExpression else { return [] }
        return tokenExpression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text),
                  !protected.contains(where: { $0.overlaps(range) }) else { return nil }
            return makeToken(range: range, in: text)
        }
    }

    private static func makeToken(range: Range<String.Index>, in text: String) -> Token {
        let word = String(text[range])
        let folded = fold(word)
        var precededByApostrophe = false
        var precededByHyphen = false
        if range.lowerBound > text.startIndex {
            let before = text.index(before: range.lowerBound)
            precededByHyphen = text[before] == "-"
            if apostrophes.contains(text[before]), before > text.startIndex {
                precededByApostrophe = text[text.index(before: before)].isLetter
            }
        }
        var followedByApostrophe = false
        var followedByPossessiveS = false
        var followedByHyphen = false
        if range.upperBound < text.endIndex {
            let afterChar = text[range.upperBound]
            followedByHyphen = afterChar == "-"
            if apostrophes.contains(afterChar) {
                let cliticStart = text.index(after: range.upperBound)
                if cliticStart < text.endIndex, text[cliticStart].isLetter {
                    followedByApostrophe = true
                    let afterClitic = text.index(after: cliticStart)
                    let isTrailingS = (text[cliticStart] == "s" || text[cliticStart] == "S")
                        && (afterClitic == text.endIndex || !(text[afterClitic].isLetter || text[afterClitic].isNumber))
                    followedByPossessiveS = isTrailingS && !contractionStems.contains(folded)
                }
            }
        }
        return Token(
            range: range, text: word, folded: folded,
            precededByApostrophe: precededByApostrophe,
            followedByApostrophe: followedByApostrophe,
            followedByPossessiveS: followedByPossessiveS,
            precededByHyphen: precededByHyphen,
            followedByHyphen: followedByHyphen)
    }

    static func splitAlphanumeric(_ text: String) -> [String] {
        guard let tokenExpression else { return [] }
        return tokenExpression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

extension VocabularyNormalizer {
    private static func matchSpokenDotTerm(
        at start: Int, tokens: [Token], in text: String, entries: [Entry], claimed: (String) -> Bool
    ) -> String? {
        guard !entries.isEmpty, start + 2 < tokens.count else { return nil }
        let first = tokens[start]
        let middle = tokens[start + 1]
        let third = tokens[start + 2]
        guard middle.folded == "dot" || middle.folded == "punto",
              !first.precededByApostrophe, !first.followedByApostrophe,
              !middle.precededByApostrophe, !middle.followedByApostrophe,
              !third.precededByApostrophe, !third.followedByApostrophe,
              !first.precededByHyphen, !third.followedByHyphen else { return nil }
        let sep1 = text[first.range.upperBound..<middle.range.lowerBound]
        let sep2 = text[middle.range.upperBound..<third.range.lowerBound]
        guard sep1 == " ", sep2 == " " || sep2 == "." else { return nil }
        guard let entry = entries.first(where: { $0.parts[0] == first.folded && $0.parts[1] == third.folded })
        else { return nil }
        let span = first.range.lowerBound..<third.range.upperBound
        return claimed(String(text[span])) ? nil : entry.spelling
    }

    private static func matchFuzzySplitCompound(
        at start: Int, tokens: [Token], in text: String,
        pool: [Entry], claimed: (String) -> Bool, lexicon: VocabularyLexicon
    ) -> String? {
        guard !pool.isEmpty, start + 1 < tokens.count else { return nil }
        let first = tokens[start]
        let second = tokens[start + 1]
        guard !first.precededByApostrophe, !first.followedByApostrophe,
              !second.precededByApostrophe, !second.followedByApostrophe,
              !first.precededByHyphen, !second.followedByHyphen else { return nil }
        let sep = text[first.range.upperBound..<second.range.lowerBound]
        guard sep == " " || sep == "-" else { return nil }
        let joined = first.folded + second.folded
        guard joined.count >= minimumFuzzyLength else { return nil }
        guard let winner = bestStructuredMatch(for: joined, in: pool) else { return nil }
        if start > 0, !winner.foldedJoined.hasPrefix(first.folded),
           determiners.contains(tokens[start - 1].folded),
           text[tokens[start - 1].range.upperBound..<first.range.lowerBound].allSatisfy({ $0 == " " }),
           !isUnknownToBothDictionaries(first, lexicon: lexicon) {
            return nil
        }
        guard passesSplitCompoundLexiconGuard(first: first, second: second, winner: winner, lexicon: lexicon)
        else { return nil }
        let span = first.range.lowerBound..<second.range.upperBound
        return claimed(String(text[span])) ? nil : winner.spelling
    }

    private static func passesSplitCompoundLexiconGuard(
        first: Token, second: Token, winner: Entry, lexicon: VocabularyLexicon
    ) -> Bool {
        if winner.foldedJoined == first.folded + second.folded {
            return isUnknownToBothDictionaries(first, lexicon: lexicon)
                || isUnknownToBothDictionaries(second, lexicon: lexicon)
        }
        let prefixExact = winner.foldedJoined.hasPrefix(first.folded)
        let suffixExact = winner.foldedJoined.hasSuffix(second.folded)
        if suffixExact, !prefixExact {
            if isUnknownToBothDictionaries(first, lexicon: lexicon) { return true }
            let lowered = first.text.lowercased()
            let unknownInEnglish = lexicon.contains(lowered, false) == false
                && (first.text == lowered || lexicon.contains(first.text, false) == false)
            return first.folded.count >= 3
                && first.folded.first == winner.foldedJoined.first
                && unknownInEnglish
                && matchesUppercaseSuffix(second.text, of: winner.spelling)
        }
        if prefixExact, !suffixExact {
            if second.text.count >= 2, second.text == second.text.uppercased(), second.text.allSatisfy(\.isLetter) {
                return false
            }
            guard isUnknownToBothDictionaries(second, lexicon: lexicon) else { return false }
            if second.folded.count <= 3 {
                let joined = first.folded + second.folded
                let phoneticMatch = !winner.phoneticKey.isEmpty
                    && bilingualPhoneticKey(joined) == winner.phoneticKey
                let suffix = String(winner.foldedJoined.dropFirst(first.folded.count))
                return phoneticMatch || isShortPhoneticSwap(second.folded, suffix)
            }
            return true
        }
        return isUnknownToBothDictionaries(first, lexicon: lexicon)
            && isUnknownToBothDictionaries(second, lexicon: lexicon)
    }

    private static func isShortPhoneticSwap(_ lhs: String, _ rhs: String) -> Bool {
        guard lhs.count == rhs.count, lhs.count >= 2,
              let a = lhs.first, let b = rhs.first,
              lhs.dropFirst() == rhs.dropFirst() else { return false }
        return (a == "g" && b == "j") || (a == "j" && b == "g")
    }

    private static func bestStructuredMatch(for joined: String, in pool: [Entry]) -> Entry? {
        let exact = pool.filter { $0.foldedJoined == joined }
        if exact.count == 1 { return exact.first }
        guard exact.isEmpty else { return nil }
        let distanceOne = pool.filter { entry in
            abs(entry.foldedJoined.count - joined.count) <= 1
                && initialsCompatible(joined, entry.foldedJoined)
                && damerauLevenshteinDistance(joined, entry.foldedJoined, limit: 1) == 1
        }
        if distanceOne.count == 1 { return distanceOne.first }
        guard distanceOne.isEmpty else { return nil }
        let joinedPhonetic = bilingualPhoneticKey(joined)
        let phonetic = pool.filter { entry in
            !entry.phoneticKey.isEmpty
                && entry.phoneticKey == joinedPhonetic
                && abs(entry.foldedJoined.count - joined.count) <= 2
                && phoneticInitialsCompatible(
                    joined, entry.foldedJoined, tokenKey: joinedPhonetic, entryKey: entry.phoneticKey)
                && damerauLevenshteinDistance(joined, entry.foldedJoined, limit: 2) <= 2
        }
        return phonetic.count == 1 ? phonetic.first : nil
    }

    private static func matchesUppercaseSuffix(_ second: String, of spelling: String) -> Bool {
        guard second.count >= 2, second == second.uppercased(), second.allSatisfy(\.isLetter) else { return false }
        let suffix = String(spelling.reversed().prefix(while: \.isUppercase).reversed())
        return suffix.count >= 2 && suffix == second
    }
}
