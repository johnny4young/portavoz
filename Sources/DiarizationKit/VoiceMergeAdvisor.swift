import Foundation

/// Finds voices in one meeting that are likely the same person split by
/// clustering (short replies embed differently from long turns). A
/// suggestion is never applied here; the person confirms or dismisses it.
public enum VoiceMergeAdvisor {
    /// Measured: one person's short replies vs. their long turns 0.13; two
    /// distinct AMI speakers 0.53; distinct field voices 0.86–1.0.
    public static let maxCosineDistance: Float = 0.40
    /// The next closest voice must be clearly farther, or the pick is a guess.
    public static let minimumMargin: Float = 0.08
    /// Stricter cosine ceiling for acoustic-only 1:1 collapse without calendar confirmation.
    public static let acousticOneOnOneMaxDistance: Float = 0.35
    /// Minimum remote speech share held by the primary voice for acoustic-only 1:1 collapse.
    public static let acousticOneOnOneMinPrimaryShare: Double = 0.85

    public struct OneOnOneCollapsePlan: Equatable, Sendable {
        public let intoLabel: String
        public let mergeLabels: [String]

        public init(intoLabel: String, mergeLabels: [String]) {
            self.intoLabel = intoLabel
            self.mergeLabels = mergeLabels
        }
    }

    /// The distance every pair of voices must stay within to read as one person,
    /// or nil when neither a single calendar invitee nor one voice holding at least
    /// `acousticOneOnOneMinPrimaryShare` of the speech supports a 1:1. Needs no
    /// audio, so callers check it before extracting voiceprints.
    public static func oneOnOneMaxDistance(
        labels: [String],
        speechSeconds: [String: Double],
        calendarExpectsSingleRemote: Bool
    ) -> Float? {
        let voices = Set(labels)
        let speech = voices.map { speechSeconds[$0] ?? 0 }
        guard voices.count >= 2,
              !voices.contains(PyannoteDiarizer.enrolledLabel),
              speech.allSatisfy({ $0.isFinite && $0 >= 0 })
        else { return nil }
        if calendarExpectsSingleRemote { return maxCosineDistance }
        let total = speech.reduce(0, +)
        guard total > 0, (speech.max() ?? 0) / total >= acousticOneOnOneMinPrimaryShare else { return nil }
        return acousticOneOnOneMaxDistance
    }

    /// Folds every voice into the one that spoke most, only when each pair is
    /// within `oneOnOneMaxDistance`. A missing voiceprint fails closed.
    public static func oneOnOneCollapsePlan(
        labels: [String],
        voiceprints: [String: [Float]],
        speechSeconds: [String: Double],
        calendarExpectsSingleRemote: Bool
    ) -> OneOnOneCollapsePlan? {
        guard let maxDistance = oneOnOneMaxDistance(
            labels: labels,
            speechSeconds: speechSeconds,
            calendarExpectsSingleRemote: calendarExpectsSingleRemote)
        else { return nil }
        let ordered = Set(labels).sorted { first, second in
            let firstSpeech = speechSeconds[first] ?? 0
            let secondSpeech = speechSeconds[second] ?? 0
            return firstSpeech != secondSpeech ? firstSpeech > secondSpeech : first < second
        }
        for (index, first) in ordered.enumerated() {
            for second in ordered.dropFirst(index + 1) {
                guard let firstPrint = voiceprints[first], let secondPrint = voiceprints[second],
                      let distance = VoiceMatcher.cosineDistance(firstPrint, secondPrint),
                      distance.isFinite, distance <= maxDistance
                else { return nil }
            }
        }
        return OneOnOneCollapsePlan(intoLabel: ordered[0], mergeLabels: Array(ordered.dropFirst()))
    }

    public struct Suggestion: Equatable, Sendable {
        /// The voice with less speech, offered to fold into `intoLabel`.
        public let voiceLabel: String
        public let intoLabel: String
        public let distance: Float
        public let runnerUpDistance: Float?

        public init(voiceLabel: String, intoLabel: String, distance: Float, runnerUpDistance: Float?) {
            self.voiceLabel = voiceLabel
            self.intoLabel = intoLabel
            self.distance = distance
            self.runnerUpDistance = runnerUpDistance
        }
    }

    /// Voices are visited from most to least speech; each one either folds
    /// into an earlier kept voice or is kept itself, so suggestions never chain.
    /// Tentative suggestions are re-checked against the final kept set so a
    /// lower-speech distinct voice still enforces `minimumMargin`.
    public static func suggestions(
        voiceprints: [String: [Float]],
        speechSeconds: [String: Double],
        canMerge: (_ voiceLabel: String, _ intoLabel: String) -> Bool = { _, _ in true }
    ) -> [Suggestion] {
        let ordered = voiceprints.keys.sorted { first, second in
            let firstSpeech = speechSeconds[first] ?? 0
            let secondSpeech = speechSeconds[second] ?? 0
            return firstSpeech != secondSpeech ? firstSpeech > secondSpeech : first < second
        }
        let rankByLabel = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element, $0.offset) })
        var kept: [String] = []
        var tentative: [String] = []
        for label in ordered {
            let candidate = match(
                label, against: kept, voiceprints: voiceprints,
                rankByLabel: rankByLabel, canMerge: canMerge)
            if candidate != nil {
                tentative.append(label)
            } else {
                kept.append(label)
            }
        }
        while true {
            var remaining: [String] = []
            var promoted = false
            for label in tentative {
                let candidate = match(
                    label, against: kept, voiceprints: voiceprints,
                    rankByLabel: rankByLabel, canMerge: canMerge)
                if candidate != nil {
                    remaining.append(label)
                } else {
                    kept.append(label)
                    promoted = true
                }
            }
            tentative = remaining
            if !promoted { break }
        }
        return tentative.compactMap {
            match($0, against: kept, voiceprints: voiceprints, rankByLabel: rankByLabel, canMerge: canMerge)
        }
    }

    private static func match(
        _ label: String,
        against kept: [String],
        voiceprints: [String: [Float]],
        rankByLabel: [String: Int],
        canMerge: (_ voiceLabel: String, _ intoLabel: String) -> Bool
    ) -> Suggestion? {
        guard let embedding = voiceprints[label] else { return nil }
        let ranked = kept
            .compactMap { other -> (label: String, distance: Float)? in
                guard other != label,
                      let otherEmbedding = voiceprints[other],
                      let distance = VoiceMatcher.cosineDistance(embedding, otherEmbedding),
                      distance.isFinite
                else { return nil }
                return (label: other, distance: distance)
            }
            .sorted { $0.distance < $1.distance }
        guard let best = ranked.first,
              best.distance <= maxCosineDistance,
              (rankByLabel[best.label] ?? .max) < (rankByLabel[label] ?? .min),
              canMerge(label, best.label),
              ranked.count < 2 || ranked[1].distance - best.distance >= minimumMargin
        else { return nil }
        return Suggestion(
            voiceLabel: label,
            intoLabel: best.label,
            distance: best.distance,
            runnerUpDistance: ranked.count > 1 ? ranked[1].distance : nil)
    }

    /// Every pairwise distance, closest first, for calibration output.
    public static func distances(voiceprints: [String: [Float]]) -> [(String, String, Float)] {
        let labels = voiceprints.keys.sorted()
        var pairs: [(String, String, Float)] = []
        for (index, first) in labels.enumerated() {
            for second in labels.dropFirst(index + 1) {
                guard let lhs = voiceprints[first], let rhs = voiceprints[second],
                      let distance = VoiceMatcher.cosineDistance(lhs, rhs)
                else { continue }
                pairs.append((first, second, distance))
            }
        }
        return pairs.sorted { $0.2 < $1.2 }
    }
}
