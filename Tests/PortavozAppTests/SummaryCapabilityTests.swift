import ApplicationKit
import Foundation
import IntelligenceKit
import ModelStoreKit
import PortavozCore
@testable import portavoz_app
import XCTest
@testable import PortavozTestSupport

final class SummaryCapabilityTests: XCTestCase {
    func testNoAppleIntelligenceFixtureReportsDisabledAppleIntelligence() throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("Apple Intelligence availability applies on macOS 26+")
        }
        XCTAssertEqual(
            FoundationModelsCapability.current(
                arguments: ["portavoz-app", "-simulate-no-apple-intelligence"]),
            .unavailable(FoundationModelsAvailabilityReasons.appleIntelligenceDisabledReason))
    }

    func testSequoiaFixtureRequiresMacOS26AndDefaultsToMLX() {
        let capability = FoundationModelsCapability.current(
            arguments: ["portavoz-app", FoundationModelsCapability.simulatedSequoiaArgument])
        XCTAssertEqual(capability, .requiresMacOS26)
        XCTAssertFalse(capability.isAvailable)
        XCTAssertEqual(capability.defaultSummaryEngine, .mlx)
        XCTAssertTrue(SummarySetupIssue.appleRequiresMacOS26.message.contains("macOS 26"))
    }

    func testTheSimulationReachesEveryDirectProviderCheck() throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("FoundationModelSummaryProvider requires macOS 26+")
        }
        // Catch-up, suggestions, Ask and briefs ask the provider, not the capability.
        XCTAssertEqual(
            FoundationModelSummaryProvider.unavailabilityReason(
                arguments: ["portavoz-app", FoundationModelsAvailabilityReasons.simulatedUnavailabilityArgument]),
            FoundationModelsAvailabilityReasons.appleIntelligenceDisabledReason)
    }

    func testKnownReasonsAreLocalizedAndUnknownOnesPassThrough() {
        for reason in [
            FoundationModelsAvailabilityReasons.deviceNotEligibleReason,
            FoundationModelsAvailabilityReasons.appleIntelligenceDisabledReason,
            FoundationModelsAvailabilityReasons.modelNotReadyReason
        ] {
            XCTAssertEqual(FoundationModelsCapability.localized(reason), L10n.text(reason))
        }
        XCTAssertEqual(FoundationModelsCapability.localized("an unlisted reason"), "an unlisted reason")
    }

    func testSelectedAppleOnSequoiaReportsRequiresMacOS26() async {
        let resolver = AppSummaryRegenerationProviderResolver(
            defaultEngine: .appleOnDevice,
            ollamaModel: "unused",
            mlxModel: { nil },
            mlxProvider: { _, _ in SummaryCapabilityProviderStub() },
            foundationModelsCapability: .requiresMacOS26,
            gateway: TestDataEgressGateway())

        switch await resolver.resolve(override: nil) {
        case .unavailable(.requiresMacOS26):
            break
        default:
            XCTFail("Apple summaries on macOS 15 must report requiresMacOS26")
        }

        switch await resolver.resolveAsk(mlxProvider: { _, _ in RAGCapabilityProviderStub() }) {
        case .unavailable(.requiresMacOS26):
            break
        default:
            XCTFail("Apple Ask on macOS 15 must report requiresMacOS26")
        }
    }

    func testSelectedOllamaWithoutModelDoesNotFallThroughToApple() async {
        let resolver = AppSummaryRegenerationProviderResolver(
            defaultEngine: .ollama,
            ollamaModel: nil,
            mlxModel: { nil },
            mlxProvider: { _, _ in SummaryCapabilityProviderStub() },
            foundationModelsCapability: .available,
            gateway: TestDataEgressGateway())

        switch await resolver.resolve(override: nil) {
        case .unavailable(.ollamaModelNotSelected):
            break
        default:
            XCTFail("a selected but unconfigured Ollama engine must remain explicit")
        }
    }

    func testSelectedMLXWithoutDownloadDoesNotFallThroughToApple() async {
        let resolver = AppSummaryRegenerationProviderResolver(
            defaultEngine: .mlx,
            ollamaModel: nil,
            mlxModel: { nil },
            mlxProvider: { _, _ in SummaryCapabilityProviderStub() },
            foundationModelsCapability: .available,
            gateway: TestDataEgressGateway())

        switch await resolver.resolve(override: nil) {
        case .unavailable(.mlxModelNotDownloaded):
            break
        default:
            XCTFail("a selected but unprepared MLX engine must remain explicit")
        }
    }

    func testSelectedMLXAcceptsVerifiedDirectoryEvidence() async {
        let directory = URL(fileURLWithPath: "/verified/model", isDirectory: true)
        let resolver = AppSummaryRegenerationProviderResolver(
            defaultEngine: .mlx,
            ollamaModel: nil,
            mlxModel: { AppMLXSummaryModel(descriptor: ModelCatalog.mlxQwen35, directory: directory) },
            mlxProvider: { _, _ in SummaryCapabilityProviderStub() },
            foundationModelsCapability: .unavailable("unused"),
            gateway: TestDataEgressGateway())

        guard case .available = await resolver.resolve(override: nil) else {
            return XCTFail("verified MLX installation evidence should resolve the provider")
        }
    }

    func testManualAskKeepsAppleUnavailableWithoutAppleIntelligence() async {
        let resolver = AppSummaryRegenerationProviderResolver(
            defaultEngine: .appleOnDevice,
            ollamaModel: "unused",
            mlxModel: { nil },
            mlxProvider: { _, _ in SummaryCapabilityProviderStub() },
            foundationModelsCapability: .unavailable("Apple Intelligence is turned off"),
            gateway: TestDataEgressGateway())

        switch await resolver.resolveAsk(
            mlxProvider: { _, _ in RAGCapabilityProviderStub() }) {
        case .unavailable(.appleOnDevice(reason: "Apple Intelligence is turned off")):
            break
        default:
            XCTFail("Apple Foundation Models must remain explicitly unavailable without Apple Intelligence")
        }
    }

    func testManualAskResolvesConfiguredOllamaWithoutAppleIntelligence() async throws {
        let gateway = CapturingDataEgressGateway()
        let resolver = AppSummaryRegenerationProviderResolver(
            defaultEngine: .ollama,
            ollamaModel: "qwen-local",
            mlxModel: { nil },
            mlxProvider: { _, _ in SummaryCapabilityProviderStub() },
            foundationModelsCapability: .unavailable("Apple Intelligence is turned off"),
            gateway: gateway)

        guard case .available(let provider) = await resolver.resolveAsk(
            mlxProvider: { _, _ in RAGCapabilityProviderStub() })
        else { return XCTFail("configured Ollama should answer manual Ask without Apple Intelligence") }

        _ = try await provider.answer(
            question: "What changed?",
            passages: [RAGPassage(
                meetingID: MeetingID(),
                meetingTitle: "Planning",
                timestamp: 0,
                text: "Friday")])
        let operation = await gateway.snapshot()?.metadata.operation
        XCTAssertEqual(operation, .askAnswerGeneration)
    }

    func testAskAnswersWithTheCaptureModelWhileRecording() async {
        func model(_ name: String) -> AppMLXSummaryModel {
            AppMLXSummaryModel(descriptor: ModelCatalog.mlxQwen35, directory: URL(fileURLWithPath: "/\(name)"))
        }
        for (capture, expected) in [("compact", "/compact"), (nil, "/selected")] as [(String?, String)] {
            let live = capture.map(model)
            let selected = model("selected")
            let resolver = AppSummaryRegenerationProviderResolver(
                defaultEngine: .mlx,
                ollamaModel: nil,
                mlxModel: { selected },
                captureMLXModel: { live },
                mlxProvider: { _, _ in SummaryCapabilityProviderStub() },
                foundationModelsCapability: .unavailable("unused"),
                gateway: TestDataEgressGateway())
            guard case .available = await resolver.resolveAsk(mlxProvider: { directory, _ in
                XCTAssertEqual(directory.path, expected)
                return RAGCapabilityProviderStub()
            }) else { return XCTFail("an installed model answers") }
            let imported = AppSummaryRegenerationProviderResolver(
                defaultEngine: .mlx,
                ollamaModel: nil,
                mlxModel: { selected },
                captureMLXModel: { live },
                mlxProvider: { model, _ in
                    XCTAssertEqual(model.directory.path, expected, "an import cannot wait for the recording")
                    return SummaryCapabilityProviderStub()
                },
                foundationModelsCapability: .unavailable("unused"),
                gateway: TestDataEgressGateway())
            guard case .available = await imported.yieldingToCapture.resolve(override: nil) else {
                return XCTFail("an installed model summarizes")
            }
        }
    }

    func testManualAskResolvesVerifiedMLXWithoutAppleIntelligenceOrFallback() async throws {
        let directory = URL(fileURLWithPath: "/verified/model", isDirectory: true)
        let provider = RAGCapabilityProviderStub()
        let resolver = AppSummaryRegenerationProviderResolver(
            defaultEngine: .mlx,
            ollamaModel: "unused",
            mlxModel: { AppMLXSummaryModel(descriptor: ModelCatalog.mlxQwen35, directory: directory) },
            mlxProvider: { _, _ in SummaryCapabilityProviderStub() },
            foundationModelsCapability: .unavailable("Apple Intelligence is turned off"),
            gateway: TestDataEgressGateway())

        guard case .available(let resolved) = await resolver.resolveAsk(
            mlxProvider: { resolvedDirectory, _ in
                XCTAssertEqual(resolvedDirectory, directory)
                return provider
            })
        else { return XCTFail("verified MLX should answer manual Ask without Apple Intelligence") }

        let answer = try await resolved.answer(question: "Q", passages: [])
        XCTAssertEqual(answer, "mlx")
    }
}

private struct SummaryCapabilityProviderStub: SummaryProvider {
    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        throw CancellationError()
    }
}

private struct RAGCapabilityProviderStub: RAGTextAnswering {
    func answer(
        question _: String,
        passages _: [RAGPassage]
    ) async throws -> String {
        "mlx"
    }
}
