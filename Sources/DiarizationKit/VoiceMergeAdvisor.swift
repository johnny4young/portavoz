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

    /// Dual-gated 1:1 collapse decision over calibrated `extractVoiceprints` embeddings:
    /// - Path A (calendar 1:1): single eligible remote invitee and every pairwise distance <= `maxCosineDistance` (0.40).
    /// - Path B (acoustic-only): primary >= 85% remote speech and every pairwise distance <= `acousticOneOnOneMaxDistance` (0.35).
    /// Fails closed whenever any active label is `"Me"`, has non-finite/negative speech,
    /// or lacks a valid finite pairwise voiceprint distance.
    public static func oneOnOneCollapsePlan(
        labels: [String],
        voiceprints: [String: [Float]],
        speechSeconds: [String: Double],
        calendarExpectsSingleRemote: Bool
    ) -> OneOnOneCollapsePlan? {
        var seen: Set<String> = []
        let unique = labels.filter { seen.insert($0).inserted }
        guard unique.count >= 2,
              !unique.contains(PyannoteDiarizer.enrolledLabel)
        else { return nil }
        for label in unique {
            if let duration = speechSeconds[label], !(duration.isFinite && duration >= 0) {
                return nil
            }
        }
        let ordered = unique.sorted { first, second in
            let firstSpeech = speechSeconds[first] ?? 0
            let secondSpeech = speechSeconds[second] ?? 0
            return firstSpeech != secondSpeech ? firstSpeech > secondSpeech : first < second
        }
        let primary = ordered[0]
        let secondaries = Array(ordered.dropFirst())

        var maxDistance: Float = 0
        for firstIndex in 0..<ordered.count {
            guard let firstEmbedding = voiceprints[ordered[firstIndex]] else { return nil }
            for secondIndex in (firstIndex + 1)..<ordered.count {
                guard let secondEmbedding = voiceprints[ordered[secondIndex]],
                      let distance = VoiceMatcher.cosineDistance(firstEmbedding, secondEmbedding),
                      distance.isFinite
                else { return nil }
                maxDistance = max(maxDistance, distance)
            }
        }

        if calendarExpectsSingleRemote, maxDistance <= maxCosineDistance {
            return OneOnOneCollapsePlan(intoLabel: primary, mergeLabels: secondaries)
        }
        let totalSpeech = ordered.reduce(0.0) { $0 + (speechSeconds[$1] ?? 0) }
        let primarySpeech = speechSeconds[primary] ?? 0
        if totalSpeech.isFinite,
           totalSpeech > 0,
           primarySpeech / totalSpeech >= acousticOneOnOneMinPrimaryShare,
           maxDistance <= acousticOneOnOneMaxDistance {
            return OneOnOneCollapsePlan(intoLabel: primary, mergeLabels: secondaries)
        }
        return nil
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
