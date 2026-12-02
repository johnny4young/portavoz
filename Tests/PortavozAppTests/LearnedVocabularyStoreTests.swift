import Foundation
import PortavozCore
import Testing
@testable import portavoz_app

@Suite(.exclusiveArgumentDomain)
@MainActor
struct LearnedVocabularyStoreTests {
    private let suite = "learned-vocabulary-\(UUID().uuidString)"

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func rememberingNeverEditsTheUserGlossaryAndRemoveUndoesEverything() throws {
        try withDefaults { defaults in
            defaults.set("QVTL", forKey: "customVocabulary")
            let rule = VocabularyCorrection(wrong: "porta voz", right: "Portavoz", language: "es")

            LearnedVocabularyStore.remember(rule, defaults: defaults)
            #expect(LearnedVocabularyStore.load(defaults: defaults) == [rule])
            #expect(defaults.string(forKey: "customVocabulary") == "QVTL")
            #expect(LearnedVocabularyStore.mergedVocabulary(defaults: defaults) == ["QVTL", "Portavoz"])

            LearnedVocabularyStore.remove(id: rule.id, defaults: defaults)
            #expect(LearnedVocabularyStore.load(defaults: defaults).isEmpty)
            #expect(defaults.string(forKey: "customVocabulary") == "QVTL")
            #expect(LearnedVocabularyStore.mergedVocabulary(defaults: defaults) == ["QVTL"])
        }
    }

    @Test func aLaunchOverrideKeepsChangesVolatileAndVisible() throws {
        try withDefaults { defaults in
            let key = LearnedVocabularyStore.defaultsKey
            defaults.setVolatileDomain([key: ""], forName: UserDefaults.argumentDomain)
            let rule = VocabularyCorrection(wrong: "porta voz", right: "Portavoz")

            LearnedVocabularyStore.remember(rule, defaults: defaults)

            #expect(LearnedVocabularyStore.load(defaults: defaults) == [rule])
            #expect(defaults.persistentDomain(forName: suite)?[key] == nil)
        }
    }

    @Test func libraryPublishesEveryRememberAndRemove() throws {
        try withDefaults { defaults in
            let library = LearnedVocabularyLibrary(defaults: defaults)
            let first = VocabularyCorrection(wrong: "para kit", right: "Parakeet")
            let reverse = VocabularyCorrection(wrong: "Parakeet", right: "para kit")

            library.remember(first)
            #expect(library.corrections == [first])
            library.remember(reverse)
            #expect(library.corrections == [reverse])
            library.remove(id: reverse.id)
            #expect(library.corrections.isEmpty)
        }
    }
}
