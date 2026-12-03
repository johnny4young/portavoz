import Foundation
import PortavozCore
import Testing
@testable import portavoz_app
@testable import PortavozTestSupport

@Suite(.exclusiveArgumentDomain, .isolatedUserDefaults)
@MainActor
struct LearnedVocabularyStoreTests {
    @Test func rememberingNeverEditsTheUserGlossaryAndRemoveUndoesEverything() {
        let defaults = IsolatedUserDefaults.forCurrentTest().defaults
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

    @Test func aLaunchOverrideKeepsChangesVolatileAndVisible() {
        let isolated = IsolatedUserDefaults.forCurrentTest()
        let defaults = isolated.defaults
        let key = LearnedVocabularyStore.defaultsKey
        defaults.setVolatileDomain([key: ""], forName: UserDefaults.argumentDomain)
        let rule = VocabularyCorrection(wrong: "porta voz", right: "Portavoz")

        LearnedVocabularyStore.remember(rule, defaults: defaults)

        #expect(LearnedVocabularyStore.load(defaults: defaults) == [rule])
        #expect(defaults.persistentDomain(forName: isolated.suiteName)?[key] == nil)
    }

    @Test func libraryPublishesEveryRememberAndRemove() {
        let defaults = IsolatedUserDefaults.forCurrentTest().defaults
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
