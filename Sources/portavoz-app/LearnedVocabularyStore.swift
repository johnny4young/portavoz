import Foundation
import PortavozCore
import TranscriptionKit

/// UserDefaults persistence for opt-in learned vocabulary corrections (`wrong → right`).
enum LearnedVocabularyStore {
    static let defaultsKey = "learnedVocabularyCorrections"

    static func load(defaults: UserDefaults = .standard) -> [VocabularyCorrection] {
        VocabularyCorrectionEngine.decode(defaults.string(forKey: defaultsKey) ?? "")
    }

    static func remember(
        _ correction: VocabularyCorrection,
        defaults: UserDefaults = .standard
    ) {
        let updated = VocabularyCorrectionEngine.adding(correction, to: load(defaults: defaults))
        defaults.set(VocabularyCorrectionEngine.encode(updated), forKey: defaultsKey)

        // Also promote the preferred spelling into customVocabulary so Whisper
        // conditioning and summaries benefit immediately.
        var terms = VocabularyPrompt.parse(defaults.string(forKey: "customVocabulary") ?? "")
        if !terms.contains(where: { $0.caseInsensitiveCompare(correction.right) == .orderedSame }) {
            terms.append(correction.right)
            defaults.set(terms.joined(separator: ", "), forKey: "customVocabulary")
        }
    }

    static func remove(
        id: String,
        defaults: UserDefaults = .standard
    ) {
        let updated = VocabularyCorrectionEngine.removing(id: id, from: load(defaults: defaults))
        defaults.set(VocabularyCorrectionEngine.encode(updated), forKey: defaultsKey)
    }

    static func mergedVocabulary(defaults: UserDefaults = .standard) -> [String] {
        VocabularyCorrectionEngine.mergedVocabulary(
            base: VocabularyPrompt.parse(defaults.string(forKey: "customVocabulary") ?? ""),
            corrections: load(defaults: defaults))
    }
}
