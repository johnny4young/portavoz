import Foundation
import ModelStoreKit
import PortavozCore
import TranscriptionKit
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

@MainActor
final class SpeechModelPreferenceTests: XCTestCase {
    // Every instance shares the process argument domain, including `.standard`.
    override func setUp() async throws {
        let original = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        addTeardownBlock { @MainActor in
            UserDefaults.standard.setVolatileDomain(original, forName: UserDefaults.argumentDomain)
        }
    }

    func testExplicitRefineModelChoiceReachesTheProductionDescriptorResolver() async {
        let defaults = makeIsolatedDefaults().defaults
        for compact in [false, true, false] {
            defaults.setVolatileDomain(["whisperCompact": compact], forName: UserDefaults.argumentDomain)
            let selected = AppServices.preferredWhisperDescriptor(defaults: defaults)
            XCTAssertEqual(selected.id, compact ? ModelCatalog.whisperLargeV3_626MB.id : ModelCatalog.whisperLargeV3Turbo.id)
            XCTAssertEqual(defaults.object(forKey: "whisperCompact") as? Bool, compact)
        }
    }

    func testExplicitCohere2ChoiceSelectsCohereAndDifferentiatesRefineFingerprint() async {
        let defaults = makeIsolatedDefaults().defaults
        defaults.setVolatileDomain(
            [AppServices.qualityModelPreferenceKey: ModelCatalog.cohereTranscribe2.id],
            forName: UserDefaults.argumentDomain)
        let selected = AppServices.preferredWhisperDescriptor(defaults: defaults)
        XCTAssertEqual(selected.id, ModelCatalog.cohereTranscribe2.id)
        XCTAssertEqual(
            AppServices.qualityProviderID(for: selected),
            "fluidaudio/cohere-transcribe-2.0")
        XCTAssertEqual(
            AppServices.qualityProviderID(for: ModelCatalog.whisperLargeV3Turbo),
            "whisperkit/coreml")

        let meetingID = MeetingID()
        let evidence = [RefineTranscriptionChannelEvidence(channel: .system, contentFingerprint: "sha256:abc")]
        let whisperFP = RefineTranscriptionOperationFingerprint.compute(
            RefineTranscriptionOperationInput(
                meetingID: meetingID,
                sourceTranscriptRevision: 1,
                providerID: AppServices.qualityProviderID(for: ModelCatalog.whisperLargeV3Turbo),
                modelID: ModelCatalog.whisperLargeV3Turbo.id,
                modelRevision: ModelCatalog.whisperLargeV3Turbo.revision,
                languageHint: nil,
                vocabulary: [],
                channels: evidence))
        let cohereFP = RefineTranscriptionOperationFingerprint.compute(
            RefineTranscriptionOperationInput(
                meetingID: meetingID,
                sourceTranscriptRevision: 1,
                providerID: AppServices.qualityProviderID(for: ModelCatalog.cohereTranscribe2),
                modelID: ModelCatalog.cohereTranscribe2.id,
                modelRevision: ModelCatalog.cohereTranscribe2.revision,
                languageHint: nil,
                vocabulary: [],
                channels: evidence))
        XCTAssertNotNil(whisperFP)
        XCTAssertNotNil(cohereFP)
        XCTAssertNotEqual(whisperFP, cohereFP)
    }

    func testLegacyMissingAndCorruptPreferenceAreNotRewrittenByResolution() async {
        let defaults = makeIsolatedDefaults().defaults
        defaults.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
        XCTAssertEqual(AppServices.preferredWhisperDescriptor(defaults: defaults).id, ModelCatalog.whisperLargeV3Turbo.id)
        XCTAssertNil(defaults.object(forKey: "whisperCompact"))
        for value: Any in ["invalid", -1, ["compact"]] {
            defaults.setVolatileDomain(["whisperCompact": value], forName: UserDefaults.argumentDomain)
            let before = defaults.volatileDomain(forName: UserDefaults.argumentDomain) as NSDictionary
            let legacyChoice = defaults.bool(forKey: "whisperCompact")
            XCTAssertEqual(AppServices.preferredWhisperDescriptor(defaults: defaults).id,
                           legacyChoice ? ModelCatalog.whisperLargeV3_626MB.id : ModelCatalog.whisperLargeV3Turbo.id)
            XCTAssertEqual(defaults.volatileDomain(forName: UserDefaults.argumentDomain) as NSDictionary, before)
        }
        defaults.setVolatileDomain(
            [AppServices.qualityModelPreferenceKey: "unknown-model-id", "whisperCompact": true],
            forName: UserDefaults.argumentDomain)
        let before = defaults.volatileDomain(forName: UserDefaults.argumentDomain) as NSDictionary
        XCTAssertEqual(AppServices.preferredWhisperDescriptor(defaults: defaults).id, ModelCatalog.whisperLargeV3_626MB.id)
        XCTAssertEqual(defaults.volatileDomain(forName: UserDefaults.argumentDomain) as NSDictionary, before)
    }
}
