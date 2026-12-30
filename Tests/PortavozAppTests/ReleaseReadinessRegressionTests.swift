import AppKit
import ApplicationKit
import Foundation
import IntelligenceKit
import PortavozCore
import StorageKit
import SwiftUI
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

    func testLegacyStoredKeyIsBoundAtLaunchThenFailsClosedOnAnotherHost() async throws {
        let defaults = makeIsolatedDefaults().defaults
        defaults.set(true, forKey: BYOKSettings.companionEnabledKey)
        defaults.set("https://api.openai.com/v1", forKey: BYOKSettings.endpointKey)
        defaults.set("gpt-5-mini", forKey: BYOKSettings.modelKey)
        let services = try AppServices(arguments: ["portavoz-app", "-use-temp-store"], defaults: defaults)
        try await services.secrets.set("sk-secret-openai", for: .byokAPIKey)

        // The launch pass may already have run; either way the key is bound once.
        await services.migrateBYOKKeyHostIfNeeded()
        let bound = await services.companionBYOKClient()
        XCTAssertNotNil(bound)

        defaults.set("https://api.groq.com/openai/v1", forKey: BYOKSettings.endpointKey)
        let switched = await services.companionBYOKClient()
        XCTAssertNil(switched)
    }

    func testStoredKeyWithoutSavedHostIsNotSentToARemoteEndpoint() async throws {
        let defaults = makeIsolatedDefaults().defaults
        // Already migrated: a key saved beside an invalid endpoint carries no host.
        defaults.set(true, forKey: BYOKSettings.apiKeyHostMigratedKey)
        defaults.set(true, forKey: BYOKSettings.companionEnabledKey)
        defaults.set("https://api.openai.com/v1", forKey: BYOKSettings.endpointKey)
        defaults.set("gpt-5-mini", forKey: BYOKSettings.modelKey)
        let services = try AppServices(arguments: ["portavoz-app", "-use-temp-store"], defaults: defaults)
        try await services.secrets.set("sk-secret-openai", for: .byokAPIKey)

        let client = await services.companionBYOKClient()
        XCTAssertNil(client)
    }

    func testCompanionBYOKReasoningBudgetNoticeShowsOnceAndResets() async throws {
        let defaults = makeIsolatedDefaults().defaults
        defaults.set(true, forKey: BYOKSettings.companionEnabledKey)
        defaults.set("https://api.openai.com/v1", forKey: BYOKSettings.endpointKey)
        defaults.set("o4-mini-notice-regression", forKey: BYOKSettings.modelKey)
        defaults.set("api.openai.com", forKey: BYOKSettings.apiKeyEndpointHostKey)
        let services = try AppServices(arguments: ["portavoz-app", "-use-temp-store"], defaults: defaults)
        try await services.secrets.set("sk-secret-openai", for: .byokAPIKey)
        XCTAssertFalse(services.showBYOKReasoningBudgetNotice)

        let resolvedClient = await services.companionBYOKClient(gateway: AppExhaustedBYOKGateway())
        let client = try XCTUnwrap(resolvedClient)
        let companion = ProviderNeutralProvenanceCompanion(
            detector: AppFixedKnowledgeQuestionDetector(),
            byok: client,
            allowsFoundationModelChallenger: false)
        let request = CompanionGenerationRequest(
            meetingID: MeetingID(),
            sourceTranscriptRevision: 0,
            sourceCorrectionRevision: .accepted,
            workflow: .liveRecording,
            candidate: "What is the difference between var and let?",
            recentTranscript: [],
            ownerName: nil,
            outputLanguage: "en",
            askedAt: 10)

        _ = await companion.generate(request)
        XCTAssertTrue(services.showBYOKReasoningBudgetNotice)

        services.dismissBYOKReasoningBudgetNotice()
        XCTAssertFalse(services.showBYOKReasoningBudgetNotice)

        // Second exhaustion stays dismissed.
        _ = await companion.generate(request)
        XCTAssertFalse(services.showBYOKReasoningBudgetNotice)

        // Resetting (model/endpoint change) allows a new model to warn once again.
        services.resetBYOKReasoningBudgetNotice()
        _ = await companion.generate(request)
        XCTAssertTrue(services.showBYOKReasoningBudgetNotice)
    }

    func testAnAnswerThatOutlivesItsConfigurationWarnsAboutNothing() async throws {
        typealias Change = @MainActor (AppServices, UserDefaults) async throws -> Void
        let changes: [(name: String, apply: Change, warns: Bool)] = [
            ("nothing", { _, _ in }, true),
            ("model", { $1.set("another-model", forKey: BYOKSettings.modelKey) }, false),
            ("switch", { $1.set(false, forKey: BYOKSettings.companionEnabledKey) }, false),
            ("key", { services, _ in try await services.secrets.set("sk-new", for: .byokAPIKey) }, false)
        ]
        for change in changes {
            let defaults = makeIsolatedDefaults().defaults
            defaults.set(true, forKey: BYOKSettings.companionEnabledKey)
            defaults.set("https://api.openai.com/v1", forKey: BYOKSettings.endpointKey)
            defaults.set("late-\(change.name)", forKey: BYOKSettings.modelKey)
            defaults.set("api.openai.com", forKey: BYOKSettings.apiKeyEndpointHostKey)
            let services = try AppServices(arguments: ["portavoz-app", "-use-temp-store"], defaults: defaults)
            try await services.secrets.set("sk-secret-openai", for: .byokAPIKey)
            // The change lands while the larger request is running, after it was allowed.
            let gateway = AppExhaustedBYOKGateway(duringLargerRequest: {
                try await change.apply(services, defaults)
            })
            let resolved = await services.companionBYOKClient(gateway: gateway)
            let companion = ProviderNeutralProvenanceCompanion(
                detector: AppFixedKnowledgeQuestionDetector(),
                byok: try XCTUnwrap(resolved),
                allowsFoundationModelChallenger: false)

            _ = await companion.generate(CompanionGenerationRequest(
                meetingID: MeetingID(),
                sourceTranscriptRevision: 0,
                sourceCorrectionRevision: .accepted,
                workflow: .liveRecording,
                candidate: "What is the difference between var and let?",
                recentTranscript: [],
                ownerName: nil,
                outputLanguage: "en",
                askedAt: 10))

            XCTAssertEqual(services.showBYOKReasoningBudgetNotice, change.warns, change.name)
        }
    }

    func testAppServicesReadsBYOKReasoningBudgetNoticeAfterInstallingUITestDefaults() async throws {
        let isolatedDefaults = makeIsolatedDefaults().defaults
        let original = isolatedDefaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { isolatedDefaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let services = try AppServices(
            arguments: ["portavoz-app", "-use-temp-store"],
            environment: [
                UITestDefaults.environmentKey: #"{"byokReasoningBudgetNotice":"pending"}"#
            ],
            defaults: isolatedDefaults)
        XCTAssertTrue(services.showBYOKReasoningBudgetNotice)
    }

    func testDiskFullDoesNotMisreportAsMicrophoneFailure() async {
        let diskFull = RecordingController(defaults: makeIsolatedDefaults().defaults)
        XCTAssertFalse(diskFull.isDiskFull)
        diskFull.receiveCaptureHealth(.diskFull(channel: .microphone))
        XCTAssertTrue(diskFull.isDiskFull)
        XCTAssertFalse(diskFull.microphoneCaptureFailed)

        let failed = RecordingController(defaults: makeIsolatedDefaults().defaults)
        failed.receiveCaptureHealth(.streamFailed(channel: .microphone))
        XCTAssertFalse(failed.isDiskFull)
        XCTAssertTrue(failed.microphoneCaptureFailed)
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

    // MARK: - A2 & M6: Temp-store audio root and policy store isolation

    func testTempStoreIsolatesRecordingsLocationPerStoreWithoutAudioRootEnv() async {
        let policyA = AppStorageIsolationPolicy(
            arguments: ["portavoz-app", "-use-temp-store"],
            environment: [:])
        let policyB = AppStorageIsolationPolicy(
            arguments: ["portavoz-app", "-use-temp-store"],
            environment: [:])
        let realRoot = MeetingStore.defaultDatabaseURL.deletingLastPathComponent().standardizedFileURL.path

        XCTAssertNotEqual(policyA.recordingsLocation.defaultRoot.standardizedFileURL.path, realRoot)
        XCTAssertNotEqual(
            policyA.recordingsLocation.defaultRoot.standardizedFileURL.path,
            policyB.recordingsLocation.defaultRoot.standardizedFileURL.path)
        XCTAssertEqual(
            policyA.recordingsLocation.markerURL.deletingLastPathComponent(),
            policyA.recordingsLocation.defaultRoot)
    }

    func testPortavozAppNeverReferencesRecordingsLocationSharedOutsideComposition() async throws {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/portavoz-app", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(
            at: appDir,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var violations: [String] = []
        for file in files where file.lastPathComponent != "AppServices+StorageComposition.swift" {
            let content = try String(contentsOf: file, encoding: .utf8)
            if content.contains("RecordingsLocation.shared") {
                violations.append(file.lastPathComponent)
            }
        }
        XCTAssertTrue(violations.isEmpty, "Unexpected RecordingsLocation.shared in: \(violations)")
    }

    func testAudioStoragePolicyStoreIgnoresPersistentHostDefaultsUnderTempStore() async {
        let defaults = makeIsolatedDefaults().defaults
        defaults.set(AudioRetentionSetting.after30Days.rawValue, forKey: AudioRetentionSetting.defaultsKey)
        defaults.set(AudioAutoCompressionSetting.after7Days.rawValue, forKey: AudioAutoCompressionSetting.defaultsKey)

        let tempStore = AppAudioStoragePolicyStore(usesTemporaryStore: true)
        XCTAssertEqual(tempStore.retention(defaults: defaults), .keep)
        XCTAssertEqual(tempStore.autoCompression(defaults: defaults), .manual)

        let prodStore = AppAudioStoragePolicyStore(usesTemporaryStore: false)
        XCTAssertEqual(prodStore.retention(defaults: defaults), .after30Days)
        XCTAssertEqual(prodStore.autoCompression(defaults: defaults), .after7Days)
    }

    // MARK: - M1, M2, M3: Floating panels and external window reopen

    func testCommandPalettePanelSetsSharingTypeNone() async {
        let panel = CommandPalettePanelController.makePanel()
        XCTAssertEqual(panel.sharingType, .none)
    }

    func testRecordingHUDWrapsContentWithLocalizationAppearanceAndTint() async throws {
        let hudURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/portavoz-app/RecordingHUD.swift")
        let source = try String(contentsOf: hudURL, encoding: .utf8)
        XCTAssertTrue(source.contains(".portavozLocalized()"))
        XCTAssertTrue(source.contains(".portavozSurfaceAppearance()"))
        XCTAssertTrue(source.contains(".tint(PVDesign.controlTint)"))
        _ = RecordingHUDController.wrapHUDContent(Text(verbatim: "HUD"))
    }

    func testOpenMainWindowOrActivateInvokesPaletteOpener() async throws {
        let services = try AppServices(
            arguments: ["portavoz-app", "-use-temp-store"],
            defaults: makeIsolatedDefaults().defaults)
        var reopenCount = 0
        services.palette.openMainWindow = { reopenCount += 1 }
        services.openMainWindowOrActivate()
        XCTAssertEqual(reopenCount, 1)
    }

    // MARK: - M7: Catch-up & Next-question Pro taste fairness

    func testCatchUpAndNextQuestionDoNotSpendTasteWhenUnavailableOrEmptyAndPreserveSibling() async {
        var admitCalls = 0
        var siblingDismissed = false

        let unavailableCatchUp = RecordingCatchUpModel(availabilityCheck: { false })
        unavailableCatchUp.request(
            captions: [],
            meetingID: MeetingID(),
            vocabulary: [],
            admit: { admitCalls += 1; return true },
            onWillPresent: { siblingDismissed = true },
            isRecording: { true })
        XCTAssertEqual(admitCalls, 0)
        XCTAssertTrue(siblingDismissed)
        if case .unavailable = unavailableCatchUp.state {} else {
            XCTFail("Expected .unavailable state")
        }

        siblingDismissed = false
        let emptyCaptionsNext = RecordingNextQuestionModel(availabilityCheck: { true })
        emptyCaptionsNext.request(
            captions: [],
            meetingID: MeetingID(),
            pendingObjectives: [],
            vocabulary: [],
            admit: { admitCalls += 1; return true },
            onWillPresent: { siblingDismissed = true },
            isRecording: { true })
        XCTAssertEqual(admitCalls, 0)
        XCTAssertTrue(siblingDismissed)

        // When captions exist and availability passes, refusing Pro must NOT dismiss the sibling card.
        siblingDismissed = false
        let meetingID = MeetingID()
        let captions = [
            TranscriptSegment(
                meetingID: meetingID, channel: .system, text: "We should finalize the release checklist today.",
                language: "en", startTime: 0, endTime: 4, isFinal: true),
            TranscriptSegment(
                meetingID: meetingID, channel: .microphone, text: "Sounds good, I will verify the installer.",
                language: "en", startTime: 5, endTime: 9, isFinal: true),
            TranscriptSegment(
                meetingID: meetingID, channel: .system, text: "Great, let me check the release notes too.",
                language: "en", startTime: 10, endTime: 14, isFinal: true)
        ]
        let refusedCatchUp = RecordingCatchUpModel(availabilityCheck: { true })
        refusedCatchUp.request(
            captions: captions,
            meetingID: meetingID,
            vocabulary: [],
            admit: { admitCalls += 1; return false },
            onWillPresent: { siblingDismissed = true },
            isRecording: { true })
        XCTAssertEqual(admitCalls, 1)
        XCTAssertFalse(siblingDismissed)
        XCTAssertNil(refusedCatchUp.state)
    }

    // MARK: - M9 & B4: Pro paywall offline grace and Settings Polar privacy notice

    func testProPaywallOfflineGraceExpiredHidesPricingAndTasteCopy() async {
        let record = LicenseActivationRecord(
            licenseKey: "PORT-1234-5678-90AB",
            activationID: "act-1",
            instanceLabel: "Test Mac",
            benefitID: "benefit-1",
            organizationID: "org-1",
            activatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastValidatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let offline = ProPaywallPresentation(
            status: .offlineGraceExpired(record),
            feature: .crossMacSync)
        XCTAssertFalse(offline.showsPricingCard)
        XCTAssertFalse(offline.subtitle.contains("5 free"))
        XCTAssertNotNil(offline.verificationNotice)

        let free = ProPaywallPresentation(
            status: .free(tasteUsed: 5, tasteLimit: 5),
            feature: .crossMacSync)
        XCTAssertTrue(free.showsPricingCard)
        XCTAssertTrue(free.subtitle.contains("5 free"))
        XCTAssertNil(free.verificationNotice)
    }

    // MARK: - M12, B1, B2, M15: Cohere labels, singular/plural, a11y label, Clear history

    func testRefineAndImportProgressNameCohereInsteadOfWhisper() async {
        let cohere = "Cohere Transcribe 2.0"
        let downloadRefine = RefineService.localized(
            .preparingWhisper(size: "4.3 GB", percent: 50, isDownloading: true, modelName: cohere))
        XCTAssertTrue(downloadRefine.contains(cohere))
        XCTAssertFalse(downloadRefine.contains("Whisper"))

        let participants = RefineService.localized(.transcribingParticipants(modelName: cohere))
        XCTAssertTrue(participants.contains(cohere))
        XCTAssertFalse(participants.contains("Whisper"))

        let job = ProcessingJob(
            meetingID: MeetingID(),
            kind: .audioImport,
            inputFingerprint: "fp-cohere",
            state: .running,
            createdAt: Date())
        let importDownload = AudioImportQueuePresentation.status(
            job,
            phase: .preparingWhisper(size: "4.3 GB", percent: 25, isDownloading: true, modelName: cohere))
        XCTAssertTrue(importDownload.contains(cohere))
        XCTAssertFalse(importDownload.contains("Whisper"))

        let importLoad = AudioImportQueuePresentation.status(
            job,
            phase: .preparingWhisper(size: "4.3 GB", percent: 100, isDownloading: false, modelName: cohere))
        XCTAssertTrue(importLoad.contains(cohere))
        XCTAssertFalse(importLoad.contains("Whisper"))
    }

    func testAudioStorageSettingsFormatsSingularAndPluralWithoutParentheticalS() async {
        let orphanSingle = AudioStorageSettingsModel.formatOrphanCleanupResult(
            CleanOrphanAudioResult(trashedCount: 0, trashedBytes: 0, skippedCount: 1, failedCount: 1))
        XCTAssertTrue(orphanSingle.contains("1 folder skipped."))
        XCTAssertTrue(orphanSingle.contains("1 folder couldn't be moved"))
        XCTAssertFalse(orphanSingle.contains("(s)"))

        let batchSingle = AudioStorageSettingsModel.formatBatchResult(
            AudioBatchCompressionResult(
                compressedCount: 1,
                skippedCount: 1,
                failedCount: 1,
                totalCandidates: 1,
                bytesFreed: 1_024,
                wasCancelled: true,
                stoppedForRecording: false))
        XCTAssertTrue(batchSingle.contains("meetings compressed: 1 of 1"))
        XCTAssertTrue(batchSingle.contains("1 meeting skipped."))
        XCTAssertTrue(batchSingle.contains("1 meeting couldn't be compressed."))
        XCTAssertFalse(batchSingle.contains("(s)"))
    }

    func testLibraryClearHistoryUsesDistinctSpanishTranslation() async throws {
        let catalogURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Localization/Portavoz/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])
        let localizations = strings["Clear history"]?["localizations"] as? [String: [String: Any]]
        let es = (localizations?["es"]?["stringUnit"] as? [String: Any])?["value"] as? String
        XCTAssertEqual(es, "Borrar historial")
    }

    func testSearchQueryTextFieldExposesItsPlaceholderAsAccessibilityLabel() async throws {
        func searchField(in view: NSView) -> FocusAwareSearchNSTextField? {
            (view as? FocusAwareSearchNSTextField)
                ?? view.subviews.lazy.compactMap { searchField(in: $0) }.first
        }
        func field(placeholder: String) -> SearchQueryTextField {
            SearchQueryTextField(
                placeholder: placeholder,
                text: .constant(""),
                isFocused: .constant(false),
                identifier: "test-search")
        }
        let host = NSHostingView(rootView: field(placeholder: "Search meetings"))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(try XCTUnwrap(searchField(in: host)).accessibilityLabel(), "Search meetings")

        host.rootView = field(placeholder: "Buscar reuniones")
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(try XCTUnwrap(searchField(in: host)).accessibilityLabel(), "Buscar reuniones")
    }
}

/// Every answer stops at the token limit with reasoning only.
private struct AppExhaustedBYOKGateway: DataEgressGateway {
    var duringLargerRequest: @MainActor @Sendable () async throws -> Void = {}

    func perform(_ networkRequest: URLRequest, metadata: DataEgressRequest) async throws -> DataEgressResponse {
        let body = String(bytes: networkRequest.httpBody ?? Data(), encoding: .utf8) ?? ""
        if body.contains("\(CompanionBYOKClient.reasoningAnswerMaxTokens)") { try await duringLargerRequest() }
        return DataEgressResponse(
            data: Data(#"{"choices":[{"message":{"content":"","reasoning":"r"},"finish_reason":"length"}]}"#.utf8),
            statusCode: 200)
    }
}

private struct AppFixedKnowledgeQuestionDetector: LiveQuestionDetecting {
    func detect(
        candidate: String,
        ownerName: String?
    ) async throws -> LiveQuestionDetection {
        LiveQuestionDetection(
            decision: .question,
            question: candidate,
            kind: .knowledge,
            confidence: 0.95,
            providerID: LiveQuestionAdmissionPolicy.providerID,
            modelID: LiveQuestionAdmissionPolicy.modelID)
    }
}
