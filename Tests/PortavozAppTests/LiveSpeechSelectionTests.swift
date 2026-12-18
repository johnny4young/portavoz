import Foundation
import TranscriptionKit
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

@MainActor
final class LiveSpeechSelectionTests: XCTestCase {
    func testAbsentCorruptOrRetiredPreferencesDefaultMeetingsToParakeet() async throws {
        let defaults = makeIsolatedDefaults().defaults
        XCTAssertEqual(LiveSpeechSelection.meeting(defaults: defaults), .parakeet)
        defaults.set("unknown-engine", forKey: LiveSpeechSelection.meetingKey)
        XCTAssertEqual(LiveSpeechSelection.meeting(defaults: defaults), .parakeet)
        defaults.set("parakeetUltra", forKey: LiveSpeechSelection.meetingKey)
        XCTAssertEqual(LiveSpeechSelection.meeting(defaults: defaults), .parakeet,
                       "1.x's dictation-only Ultra never reaches a meeting")
        defaults.set(LiveSpeechSelection.appleSpeech.rawValue, forKey: LiveSpeechSelection.meetingKey)
        XCTAssertEqual(LiveSpeechSelection.meeting(defaults: defaults), .appleSpeech)
    }

    func testAppleSpeechChosenOnTahoeFallsBackToParakeetBelowMacOS26() async throws {
        let defaults = makeIsolatedDefaults().defaults
        defaults.set(LiveSpeechSelection.appleSpeech.rawValue, forKey: LiveSpeechSelection.meetingKey)
        let sequoia = ["portavoz-app", FoundationModelsCapability.simulatedSequoiaArgument]
        XCTAssertEqual(LiveSpeechSelection.meeting(defaults: defaults, arguments: sequoia), .parakeet)
        XCTAssertEqual(defaults.string(forKey: LiveSpeechSelection.meetingKey),
                       LiveSpeechSelection.appleSpeech.rawValue,
                       "the Tahoe choice survives for a later upgrade")
    }

    func testSelectedAppleWithAutomaticLanguageNeverStartsAModelLoad() async throws {
        let defaults = makeIsolatedDefaults().defaults
        defaults.set(LiveSpeechSelection.appleSpeech.rawValue,
                     forKey: LiveSpeechSelection.meetingKey)
        defaults.set("auto", forKey: MeetingLanguagePreferences.transcriptKey)
        let services = try AppServices(
            arguments: ["portavoz-app", "-use-temp-store"], defaults: defaults)

        XCTAssertNil(try services.acquireResidentLiveTranscriptionRuntime())
        do {
            _ = try await services.acquireLiveTranscriptionRuntime()
            XCTFail("Automatic language must not silently launch a fixed-locale engine")
        } catch SpeechAnalyzerLiveReadiness.languageRequired {
            // Rejected before consulting the Speech daemon.
        } catch {
            XCTFail("Expected languageRequired, got \(type(of: error))")
        }
        XCTAssertNil(services.liveSpeechRuntimeLoad)
        XCTAssertNil(services.transcriber)
    }
}
