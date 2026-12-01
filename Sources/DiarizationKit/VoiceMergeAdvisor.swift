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
    public static func suggestions(
        voiceprints: [String: [Float]],
        speechSeconds: [String: Double]
    ) -> [Suggestion] {
        let ordered = voiceprints.keys.sorted { first, second in
            let firstSpeech = speechSeconds[first] ?? 0
            let secondSpeech = speechSeconds[second] ?? 0
            return firstSpeech != secondSpeech ? firstSpeech > secondSpeech : first < second
        }
        var kept: [String] = []
        var result: [Suggestion] = []
        for label in ordered {
            guard let embedding = voiceprints[label] else { continue }
            let ranked = kept
                .compactMap { other in
                    voiceprints[other]
                        .flatMap { VoiceMatcher.cosineDistance(embedding, $0) }
                        .map { (label: other, distance: $0) }
                }
                .sorted { $0.distance < $1.distance }
            if let best = ranked.first,
               best.distance <= maxCosineDistance,
               ranked.count < 2 || ranked[1].distance - best.distance >= minimumMargin {
                result.append(Suggestion(
                    voiceLabel: label,
                    intoLabel: best.label,
                    distance: best.distance,
                    runnerUpDistance: ranked.count > 1 ? ranked[1].distance : nil))
            } else {
                kept.append(label)
            }
        }
        return result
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
