import Foundation
import IntelligenceKit
import PortavozCore
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

@MainActor
final class ReleaseReadinessRegressionTests: XCTestCase {
    func testCompanionBYOKClientRefusesStoredKeyAfterEndpointHostChange() async throws {
        let isolated = makeIsolatedDefaults()
        let defaults = isolated.defaults
        let services = try AppServices(arguments: ["portavoz-app", "-use-temp-store"], defaults: defaults)
        try await services.secrets.set("sk-secret-openai", for: .byokAPIKey)
        defaults.set(true, forKey: BYOKSettings.companionEnabledKey)
        defaults.set("https://api.openai.com/v1", forKey: BYOKSettings.endpointKey)
        defaults.set("gpt-5-mini", forKey: BYOKSettings.modelKey)
        defaults.set("api.openai.com", forKey: BYOKSettings.apiKeyEndpointHostKey)

        let originalClient = await services.companionBYOKClient()
        XCTAssertNotNil(originalClient)

        // Switching to another remote host without saving a new key must fail closed.
        defaults.set("https://api.groq.com/openai/v1", forKey: BYOKSettings.endpointKey)
        let switchedClient = await services.companionBYOKClient()
        XCTAssertNil(switchedClient)
    }

    func testDiskFullDoesNotMisreportAsMicrophoneFailure() async {
        let isolated = makeIsolatedDefaults()
        let controller = RecordingController(defaults: isolated.defaults)
        XCTAssertFalse(controller.isDiskFull)
        XCTAssertFalse(controller.microphoneCaptureFailed)

        controller.applyCaptureHealthForTesting(microphone: .diskFull, system: .healthy)
        XCTAssertTrue(controller.isDiskFull)
        XCTAssertFalse(controller.microphoneCaptureFailed)

        controller.applyCaptureHealthForTesting(microphone: .failed, system: .healthy)
        XCTAssertFalse(controller.isDiskFull)
        XCTAssertTrue(controller.microphoneCaptureFailed)
    }

    func testRemoteIssueBadgesAvoidVerbAndPluralCollisionsInSpanish() async {
        let catalogURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Localization/Portavoz/Localizable.xcstrings")
        let data = try? Data(contentsOf: catalogURL)
        let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let strings = json?["strings"] as? [String: [String: Any]]

        func spanishValue(for key: String) -> String? {
            let localizations = strings?[key]?["localizations"] as? [String: [String: Any]]
            let unit = localizations?["es"]?["stringUnit"] as? [String: Any]
            return unit?["value"] as? String
        }

        XCTAssertEqual(spanishValue(for: "%@ %@ · Open"), "%@ %@ · Abierto")
        XCTAssertEqual(spanishValue(for: "%@ %@ · Completed"), "%@ %@ · Completado")
        XCTAssertEqual(
            CommitmentRadarView.formatRemoteIssueBadge(
                providerName: "GitHub",
                shortRef: "#42",
                state: .open),
            "GitHub #42 · Open")
    }
}
