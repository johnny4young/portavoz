import Foundation
import Observation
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
        save(
            VocabularyCorrectionEngine.adding(correction, to: load(defaults: defaults)),
            defaults: defaults)
    }

    static func remove(
        id: String,
        defaults: UserDefaults = .standard
    ) {
        save(
            VocabularyCorrectionEngine.removing(id: id, from: load(defaults: defaults)),
            defaults: defaults)
    }

    static func mergedVocabulary(defaults: UserDefaults = .standard) -> [String] {
        VocabularyCorrectionEngine.mergedVocabulary(
            base: VocabularyPrompt.parse(defaults.string(forKey: "customVocabulary") ?? ""),
            corrections: load(defaults: defaults))
    }

    private static func save(_ corrections: [VocabularyCorrection], defaults: UserDefaults) {
        let encoded = VocabularyCorrectionEngine.encode(corrections)
        // A launch-argument value masks persistent writes, so a change made
        // under that override stays in the same volatile domain.
        var launchValues = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if launchValues[defaultsKey] != nil {
            launchValues[defaultsKey] = encoded
            defaults.setVolatileDomain(launchValues, forName: UserDefaults.argumentDomain)
        } else {
            defaults.set(encoded, forKey: defaultsKey)
        }
    }
}

/// Observable list for Settings, refreshed by every remember and remove.
@MainActor
@Observable
final class LearnedVocabularyLibrary {
    static let shared = LearnedVocabularyLibrary()

    private(set) var corrections: [VocabularyCorrection]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        corrections = LearnedVocabularyStore.load(defaults: defaults)
    }

    func remember(_ correction: VocabularyCorrection) {
        LearnedVocabularyStore.remember(correction, defaults: defaults)
        corrections = LearnedVocabularyStore.load(defaults: defaults)
    }

    func remove(id: String) {
        LearnedVocabularyStore.remove(id: id, defaults: defaults)
        corrections = LearnedVocabularyStore.load(defaults: defaults)
    }
}
