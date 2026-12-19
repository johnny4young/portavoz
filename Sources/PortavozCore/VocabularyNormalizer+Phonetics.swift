import Foundation

extension VocabularyNormalizer {
    /// Bilingual Spanish/English phonetic key for accented mishearings
    /// (e.g. "cubernetis" -> Kubernetes, "kognosus" -> Cognosos).
    static func bilingualPhoneticKey(_ folded: String) -> String {
        let chars = Array(folded)
        var result: [Character] = []
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
            let third: Character? = index + 2 < chars.count ? chars[index + 2] : nil
            if ch == "s", next == "c", third == "h" {
                if result.last != "s" { result.append("s") }
                result.append("k")
                index += 3
                continue
            }
            let mapped: Character?
            if ch == "p", next == "h" {
                mapped = "f"; index += 2
            } else if ch == "q", next == "u" {
                mapped = "k"; index += 2
            } else if ch == "c", next == "k" {
                mapped = "k"; index += 2
            } else if ch == "g", next == "u", third == "e" || third == "i" || third == "y" {
                mapped = "j"; index += 2
            } else if ch == "l", next == "l" {
                mapped = "i"; index += 2
            } else if next == "h", ch == "c" || ch == "s" {
                mapped = "x"; index += 2
            } else {
                mapped = mapPhoneticChar(ch, next: next)
                index += 1
            }
            if let mapped, result.last != mapped { result.append(mapped) }
        }
        return String(result)
    }

    private static func mapPhoneticChar(_ ch: Character, next: Character?) -> Character? {
        switch ch {
        case "h": return nil
        case "c": return (next == "e" || next == "i" || next == "y") ? "s" : "k"
        case "q": return "k"
        case "g": return (next == "e" || next == "i" || next == "y") ? "j" : "g"
        case "v": return "b"
        case "z": return "s"
        case "w": return "u"
        case "e", "i", "y": return "i"
        case "o", "u": return "u"
        default: return ch
        }
    }

    static func phoneticInitialsCompatible(
        _ lhs: String, _ rhs: String, tokenKey: String, entryKey: String
    ) -> Bool {
        if initialsCompatible(lhs, rhs) { return true }
        guard let a = lhs.first, let b = rhs.first,
              let keyA = tokenKey.first, keyA == entryKey.first else { return false }
        if a == "h" || b == "h" { return true }
        let vowelGroups: [Set<Character>] = [["w", "u", "o"], ["e", "i", "y"]]
        return vowelGroups.contains { $0.contains(a) && $0.contains(b) }
    }

    static func initialsCompatible(_ lhs: String, _ rhs: String) -> Bool {
        guard let a = lhs.first, let b = rhs.first else { return false }
        if a == b { return true }
        let groups: [Set<Character>] = [["c", "k", "q"], ["f", "p"], ["g", "j"], ["s", "z", "c"], ["b", "v"]]
        return groups.contains { $0.contains(a) && $0.contains(b) }
    }

    /// Optimal string alignment distance capped at `limit`.
    static func damerauLevenshteinDistance(_ lhs: String, _ rhs: String, limit: Int) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if abs(a.count - b.count) > limit { return limit + 1 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var matrix = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { matrix[i][0] = i }
        for j in 0...b.count { matrix[0][j] = j }
        for i in 1...a.count {
            var rowMin = limit + 1
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(matrix[i - 1][j] + 1, matrix[i][j - 1] + 1, matrix[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    best = min(best, matrix[i - 2][j - 2] + 1)
                }
                matrix[i][j] = best
                if best < rowMin { rowMin = best }
            }
            if rowMin > limit { return limit + 1 }
        }
        return matrix[a.count][b.count]
    }
}
