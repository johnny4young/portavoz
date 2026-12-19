import Foundation
import Observation
import PortavozCore
import TranscriptionKit

/// UserDefaults persistence for opt-in learned vocabulary corrections (`wrong → right`)
/// and typed personal-glossary entries.
enum LearnedVocabularyStore {
    static let defaultsKey = "learnedVocabularyCorrections"
    static let glossaryEntriesKey = "typedGlossaryEntries"
    static let flatVocabularyKey = "customVocabulary"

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

    static func loadGlossaryEntries(defaults: UserDefaults = .standard) -> [GlossaryEntry] {
        GlossaryStore.decode(
            entriesJSON: defaults.string(forKey: glossaryEntriesKey) ?? "",
            fallbackFlat: defaults.string(forKey: flatVocabularyKey) ?? "")
    }

    static func saveGlossaryEntries(
        _ entries: [GlossaryEntry],
        defaults: UserDefaults = .standard
    ) {
        let cleaned = GlossaryStore.sanitized(entries)
        write(GlossaryStore.encode(cleaned), forKey: glossaryEntriesKey, defaults: defaults)
        write(GlossaryStore.plainTerms(cleaned).joined(separator: ", "), forKey: flatVocabularyKey, defaults: defaults)
    }

    static func excludedSpeakerNames(defaults: UserDefaults = .standard) -> Set<String> {
        GlossaryStore.excludedSpeakerNames(from: loadGlossaryEntries(defaults: defaults))
    }

    static func mergedVocabulary(defaults: UserDefaults = .standard) -> [String] {
        VocabularyCorrectionEngine.mergedVocabulary(
            base: GlossaryStore.plainTerms(loadGlossaryEntries(defaults: defaults)),
            corrections: load(defaults: defaults))
    }

    private static func save(_ corrections: [VocabularyCorrection], defaults: UserDefaults) {
        write(VocabularyCorrectionEngine.encode(corrections), forKey: defaultsKey, defaults: defaults)
    }

    private static func write(_ value: String, forKey key: String, defaults: UserDefaults) {
        // A launch-argument value masks persistent writes, so a change made
        // under that override stays in the same volatile domain.
        var launchValues = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if launchValues[key] != nil {
            launchValues[key] = value
            defaults.setVolatileDomain(launchValues, forName: UserDefaults.argumentDomain)
        } else {
            defaults.set(value, forKey: key)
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
