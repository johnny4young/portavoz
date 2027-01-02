import CryptoKit
import FluidAudio
import Foundation
import PortavozCore
import XCTest

@testable import ModelStoreKit
@testable import TranscriptionKit

// MARK: - Catalog

final class ModelCatalogTests: XCTestCase {
    func testParakeetDescriptorIsWellFormed() {
        let model = ModelCatalog.parakeetTdtV3
        XCTAssertEqual(model.artifacts.count, 21)
        // Preserve the installed layout; the serving loader now reads only
        // this exact verified directory without a vendor download fallback.
        XCTAssertEqual(model.folderName, "parakeet-tdt-0.6b-v3")
        XCTAssertTrue(model.tasks.contains(.liveTranscription))
        XCTAssertTrue(model.tasks.contains(.finalTranscription))

        for artifact in model.artifacts {
            XCTAssertEqual(artifact.sha256.count, 64, "sha256 must be 64 hex chars: \(artifact.path)")
            XCTAssertTrue(
                artifact.sha256.allSatisfy { $0.isHexDigit && (!$0.isLetter || $0.isLowercase) },
                "sha256 must be lowercase hex: \(artifact.path)")
            XCTAssertGreaterThan(artifact.sizeBytes, 0)
            XCTAssertFalse(artifact.path.hasPrefix("/"), "artifact paths are relative")
        }

        // The exact file set FluidAudio's v3 int8 loader requires.
        let bundles = Set(model.artifacts.map { $0.path.components(separatedBy: "/").first! })
        XCTAssertEqual(
            bundles,
            [
                "Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc",
                "JointDecisionv3.mlmodelc", "parakeet_vocab.json",
            ])

        // int8 subset only: ~483 MB, not the full 3 GB repo.
        XCTAssertGreaterThan(model.totalSizeBytes, 450_000_000)
        XCTAssertLessThan(model.totalSizeBytes, 550_000_000)
    }

    func testDownloadURLsArePinnedToARevision() {
        let model = ModelCatalog.parakeetTdtV3
        XCTAssertFalse(model.revision.isEmpty)
        XCTAssertFalse(model.resolveBase.absoluteString.contains("/main"))
        XCTAssertTrue(model.resolveBase.absoluteString.contains(model.revision))

        let url = model.downloadURL(for: model.artifacts[0]).absoluteString
        XCTAssertTrue(url.hasPrefix(model.resolveBase.absoluteString))
        XCTAssertTrue(url.hasSuffix(model.artifacts[0].path))
    }

    func testRecommendedRouting() {
        XCTAssertEqual(ModelCatalog.recommended(for: .liveTranscription)?.id, "parakeet-tdt-0.6b-v3-coreml")
        // D7: the final pass routes to Whisper, never one global model.
        XCTAssertEqual(ModelCatalog.recommended(for: .finalTranscription)?.id, "whisper-large-v3-turbo")
        XCTAssertNil(
            ModelCatalog.recommended(for: .voiceActivity),
            "non-serving Silero is loaded explicitly, never selected by recommendation")
        XCTAssertNil(ModelCatalog.recommended(for: .summarization))
    }

    func testSileroDescriptorPinsOnlyTheUnifiedStreamingModel() {
        let model = ModelCatalog.sileroVAD
        XCTAssertEqual(model.license, "MIT")
        XCTAssertEqual(model.artifacts.count, 5)
        XCTAssertTrue(model.tasks.contains(.voiceActivity))
        XCTAssertTrue(model.resolveBase.absoluteString.contains(model.revision))
        XCTAssertFalse(model.resolveBase.absoluteString.contains("/main"))
        XCTAssertEqual(
            Set(model.artifacts.map(\.path)),
            Set([
                "silero-vad-unified-256ms-v6.2.1.mlmodelc/analytics/coremldata.bin",
                "silero-vad-unified-256ms-v6.2.1.mlmodelc/coremldata.bin",
                "silero-vad-unified-256ms-v6.2.1.mlmodelc/metadata.json",
                "silero-vad-unified-256ms-v6.2.1.mlmodelc/model.mil",
                "silero-vad-unified-256ms-v6.2.1.mlmodelc/weights/weight.bin",
            ]))
        XCTAssertTrue(
            model.artifacts.allSatisfy { $0.path.hasPrefix(ModelCatalog.sileroVADBundleDirectory + "/") },
            "the loader opens the same bundle directory the catalog verifies")
        XCTAssertLessThan(model.totalSizeBytes, 1_100_000)
        XCTAssertTrue(model.artifacts.allSatisfy { $0.sha256.count == 64 })
    }

    func testWhisperWindowRangeClampsAndAudibleSignalSkipsDigitalSilence() {
        XCTAssertEqual(
            WhisperEngine.windowSampleRange(for: -1.0..<2.5, sampleRate: 16_000, sampleCount: 32_000),
            0..<32_000)
        XCTAssertEqual(
            WhisperEngine.windowSampleRange(for: 1.0..<2.0, sampleRate: 16_000, sampleCount: 48_000),
            16_000..<32_000)
        XCTAssertFalse(WhisperEngine.hasAudibleSignal(in: [Float](repeating: 0, count: 1_000)))
        XCTAssertFalse(WhisperEngine.hasAudibleSignal(in: [0.001, -0.002, 0.005]))
        XCTAssertTrue(WhisperEngine.hasAudibleSignal(in: [0, 0.05, 0]))
    }

    func testMLXLiveSummaryChallengersArePinnedAndNonServing() {
        let challengers = [
            ModelCatalog.mlxQwen35Point8BChallenger,
            ModelCatalog.mlxQwen35TwoBChallenger,
        ]
        XCTAssertNil(ModelCatalog.recommended(for: .summarization))
        XCTAssertLessThan(challengers[0].totalSizeBytes, 700_000_000)
        XCTAssertGreaterThan(challengers[1].totalSizeBytes, 1_700_000_000)
        XCTAssertLessThan(challengers[1].totalSizeBytes, 1_800_000_000)

        for model in challengers {
            XCTAssertEqual(model.license, "Apache-2.0")
            XCTAssertEqual(model.artifacts.count, 10)
            XCTAssertTrue(model.id.hasSuffix("-challenger"))
            XCTAssertTrue(model.resolveBase.absoluteString.contains(model.revision))
            for artifact in model.artifacts {
                XCTAssertEqual(artifact.sha256.count, 64)
                XCTAssertTrue(artifact.sha256.allSatisfy {
                    $0.isHexDigit && (!$0.isLetter || $0.isLowercase)
                })
                XCTAssertGreaterThan(artifact.sizeBytes, 0)
            }
        }
    }

    func testMLXSummaryProfilesArePinnedApacheAndRecommendedByRAM() {
        let profiles = ModelCatalog.mlxSummaryProfiles
        XCTAssertEqual(profiles.count, 4)
        XCTAssertEqual(profiles.map(\.minimumRAMGB), [8, 16, 48, 64])
        XCTAssertEqual(Set(profiles.map(\.id)).count, profiles.count)

        for profile in profiles {
            let model = profile.descriptor
            XCTAssertEqual(model.license, "Apache-2.0")
            XCTAssertTrue(model.tasks.contains(.summarization))
            XCTAssertTrue(model.resolveBase.absoluteString.contains(model.revision))
            XCTAssertFalse(model.artifacts.isEmpty)
            for artifact in model.artifacts {
                XCTAssertEqual(artifact.sha256.count, 64)
                XCTAssertTrue(artifact.sha256.allSatisfy {
                    $0.isHexDigit && (!$0.isLetter || $0.isLowercase)
                })
                XCTAssertGreaterThan(artifact.sizeBytes, 0)
            }
        }

        XCTAssertEqual(
            ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: 8).id,
            ModelCatalog.mlxQwen35.id)
        XCTAssertEqual(
            ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: 16).id,
            ModelCatalog.mlxQwen35NineB.id)
        XCTAssertEqual(
            ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: 24).id,
            ModelCatalog.mlxQwen35NineB.id)
        XCTAssertEqual(
            ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: 32).id,
            ModelCatalog.mlxQwen35NineB.id)
        XCTAssertEqual(
            ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: 36).id,
            ModelCatalog.mlxQwen35NineB.id)
        XCTAssertEqual(
            ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: 48).id,
            ModelCatalog.mlxGemma4TwentySixB.id)
        XCTAssertEqual(
            ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: 64).id,
            ModelCatalog.mlxQwen35ThirtyFiveB.id)
        XCTAssertNil(ModelCatalog.mlxSummaryProfile(id: "unknown-id"))
        XCTAssertNil(ModelCatalog.mlxSummaryProfile(id: nil))
        for profile in profiles {
            XCTAssertEqual(ModelCatalog.mlxSummaryProfile(id: profile.id), profile)
            // Every tier names the memory it is recommended for.
            XCTAssertTrue(profile.titleKey.hasSuffix("(\(profile.minimumRAMGB) GB+)"), profile.titleKey)
        }
    }

    func testWhisperDescriptorsAreWellFormed() {
        let model = ModelCatalog.whisperLargeV3Turbo
        XCTAssertEqual(model.artifacts.count, 24)
        XCTAssertTrue(model.resolveBase.absoluteString.contains(model.revision))
        XCTAssertGreaterThan(model.totalSizeBytes, 1_500_000_000)
        let bundles = Set(model.artifacts.map { $0.path.components(separatedBy: "/").first! })
        XCTAssertEqual(
            bundles,
            [
                "AudioEncoder.mlmodelc", "MelSpectrogram.mlmodelc", "TextDecoder.mlmodelc",
                "TextDecoderContextPrefill.mlmodelc", "config.json", "generation_config.json",
            ])

        let tokenizer = ModelCatalog.whisperTokenizer
        // WhisperKit's loader looks for tokenizer.json at the folder top
        // level — that file missing means silent network fallback.
        XCTAssertTrue(tokenizer.artifacts.contains { $0.path == "tokenizer.json" })
        XCTAssertEqual(tokenizer.artifacts.count, 3)
        for artifact in model.artifacts + tokenizer.artifacts {
            XCTAssertEqual(artifact.sha256.count, 64)
        }
    }

    func testWhisper626DescriptorIsWellFormed() {
        let model = ModelCatalog.whisperLargeV3_626MB
        XCTAssertEqual(model.artifacts.count, 17)
        XCTAssertTrue(model.resolveBase.absoluteString.contains(model.revision))
        XCTAssertGreaterThan(model.totalSizeBytes, 600_000_000)
        XCTAssertLessThan(model.totalSizeBytes, 700_000_000, "the compact variant is ~626 MB")
        for artifact in model.artifacts { XCTAssertEqual(artifact.sha256.count, 64) }
        let bundles = Set(model.artifacts.map { $0.path.components(separatedBy: "/").first! })
        XCTAssertEqual(
            bundles,
            [
                "AudioEncoder.mlmodelc", "MelSpectrogram.mlmodelc", "TextDecoder.mlmodelc",
                "config.json", "generation_config.json",
            ])
        // The default routing stays turbo; the compact one is opt-in (M12).
        XCTAssertEqual(ModelCatalog.recommended(for: .finalTranscription)?.id, "whisper-large-v3-turbo")
    }

    /// Downloads + sha256-verifies the 626 MB model and transcribes a real
    /// file. Needs PORTAVOZ_MODEL_TESTS=1 + PORTAVOZ_TEST_WAV.
    func testWhisper626DownloadsVerifiesAndTranscribes() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["PORTAVOZ_MODEL_TESTS"] == "1",
            "set PORTAVOZ_MODEL_TESTS=1 to run")
        guard let wav = ProcessInfo.processInfo.environment["PORTAVOZ_TEST_WAV"] else {
            throw XCTSkip("set PORTAVOZ_TEST_WAV to a speech file")
        }
        let engine = try await WhisperEngine.loadRecommended(
            store: ModelStore.gatedTests(), descriptor: ModelCatalog.whisperLargeV3_626MB)
        let result = try await engine.transcribeFile(at: URL(fileURLWithPath: wav))
        XCTAssertFalse(
            result.text.trimmingCharacters(in: .whitespaces).isEmpty,
            "the 626 MB model must produce a transcript")
    }

    func testWhisperSegmentTextCleaning() {
        XCTAssertEqual(
            WhisperEngine.cleanSegmentText("<|0.00|> Hola a todos.<|4.20|>"),
            "Hola a todos.")
        XCTAssertEqual(WhisperEngine.cleanSegmentText("  sin tokens  "), "sin tokens")
        XCTAssertEqual(WhisperEngine.cleanSegmentText("<|es|><|transcribe|>"), "")
    }

    func testWhisperAutomaticModeExplicitlyEnablesLanguageDetection() {
        XCTAssertTrue(WhisperEngine.shouldDetectLanguage(for: TranscriptionHints()))
        XCTAssertFalse(WhisperEngine.shouldDetectLanguage(
            for: TranscriptionHints(language: "es")))
    }

    func testAFigureRepeatedOnSilenceIsRemoved() {
        let meeting = MeetingID()
        let segments = [0.0, 30, 60].map { start in
            TranscriptSegment(
                meetingID: meeting, channel: .microphone, text: "20.",
                startTime: start, endTime: start + 1, isFinal: true)
        }
        XCTAssertTrue(WhisperEngine.postprocessSegments(segments).isEmpty)
        XCTAssertEqual(WhisperEngine.postprocessSegments(Array(segments.prefix(2))).count, 2)
    }

    func testWhisperPostprocessDropsRepeatedMicrophoneThankYouHallucinations() {
        let meeting = MeetingID()
        let segments = [
            segment("Thank you.", channel: .microphone, meeting: meeting, start: 15, end: 16),
            segment("Thank you.", channel: .microphone, meeting: meeting, start: 45, end: 46),
            segment("Thank you.", channel: .microphone, meeting: meeting, start: 75, end: 76),
            segment("The manufacturer will ship the device.", channel: .system, meeting: meeting, start: 80, end: 84),
        ]

        let cleaned = WhisperEngine.postprocessSegments(segments)

        XCTAssertEqual(cleaned.map(\.text), ["The manufacturer will ship the device."])
    }

    func testWhisperPostprocessKeepsSingleMicrophoneThankYou() {
        let meeting = MeetingID()
        let segments = [
            segment("Thank you.", channel: .microphone, meeting: meeting, start: 15, end: 16),
            segment("I have one follow-up question.", channel: .microphone, meeting: meeting, start: 18, end: 21),
        ]

        let cleaned = WhisperEngine.postprocessSegments(segments)

        XCTAssertEqual(cleaned.map(\.text), ["Thank you.", "I have one follow-up question."])
    }
}

// MARK: - Store

final class ModelStoreTests: XCTestCase {
    private var workspace: URL!

    override func setUpWithError() throws {
        workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-store-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workspace)
    }

    func testLegacyRootSurvivesApplicationBundleReplacement() {
        let suffix = ["Library", "Application Support", "Portavoz", "Models"]
        XCTAssertEqual(
            Array(ModelStore.legacyRootDirectory.standardizedFileURL.pathComponents.suffix(4)),
            suffix,
            "production models must remain in stable user data, never inside the app bundle")
        XCTAssertFalse(
            ModelStore.legacyRootDirectory.standardizedFileURL.path
                .hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/"),
            "replacing Portavoz.app must not remove downloaded models")
    }

    func testSharedRootSurvivesApplicationBundleReplacement() async throws {
        let store = ModelStore.userLibrary(consumer: .tests)
        let directory = try await store.directory(for: ModelCatalog.parakeetTdtV3).standardizedFileURL
        let root = URL.applicationSupportDirectory.standardizedFileURL
            .appendingPathComponent("com.johnny4young.local-models").path + "/"

        XCTAssertTrue(directory.path.hasPrefix(root), "models live where every app expects them, not in a cache")
        XCTAssertFalse(
            directory.path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/"),
            "replacing Portavoz.app must not remove downloaded models")
    }

    /// End-to-end offline: "downloads" from file:// URLs, verifies, installs.
    func testEnsureAvailableDownloadsAndVerifies() async throws {
        let (descriptor, _) = try makeFixtureModel()
        let store = ModelStore(rootDirectory: workspace.appendingPathComponent("store"), consumer: .tests)

        let directory = try await store.ensureAvailable(descriptor)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("bundle.mlmodelc/weights/weight.bin").path))

        let report = await store.verify(descriptor)
        XCTAssertTrue(report.isComplete)
        let installation = await store.verifiedInstallation(descriptor)
        XCTAssertEqual(installation?.directory, directory)
        XCTAssertEqual(installation?.descriptorRevision, descriptor.revision)
        XCTAssertEqual(installation?.artifactBytes, Int64(descriptor.totalSizeBytes))
    }

    func testVerifyDetectsMissingAndCorrupted() async throws {
        let (descriptor, _) = try makeFixtureModel()
        let store = ModelStore(rootDirectory: workspace.appendingPathComponent("store"), consumer: .tests)
        let directory = try await store.ensureAvailable(descriptor)

        // Corrupt one file, delete another.
        try tamper(with: directory.appendingPathComponent("bundle.mlmodelc/weights/weight.bin"))
        try FileManager.default.removeItem(at: directory.appendingPathComponent("vocab.json"))

        let report = await store.verify(descriptor)
        XCTAssertEqual(report.corrupted, ["bundle.mlmodelc/weights/weight.bin"])
        XCTAssertEqual(report.missing, ["vocab.json"])
        XCTAssertFalse(report.isComplete)
        let corruptedInstallation = await store.verifiedInstallation(descriptor)
        XCTAssertNil(corruptedInstallation)

        // A second ensureAvailable heals both.
        _ = try await store.ensureAvailable(descriptor)
        let healed = await store.verify(descriptor)
        XCTAssertTrue(healed.isComplete)
        let healedInstallation = await store.verifiedInstallation(descriptor)
        XCTAssertNotNil(healedInstallation)
        let staging = workspace.appendingPathComponent("store/v1.noindex/staging")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: staging.path)
        XCTAssertTrue(leftovers.isEmpty, "atomic repair must remove its staging work")
    }

    func testVerifiedLifecycleCachesOnlySuccessAndSupportsExplicitReverification() async throws {
        let (descriptor, _) = try makeFixtureModel()
        let store = ModelStore(rootDirectory: workspace.appendingPathComponent("store"), consumer: .tests)
        let lifecycle = VerifiedModelLifecycle(store: store)

        let missing = await lifecycle.installation(for: descriptor)
        XCTAssertNil(missing)
        let installed = try await lifecycle.install(descriptor)
        XCTAssertEqual(installed.descriptorRevision, descriptor.revision)

        try tamper(with: installed.directory.appendingPathComponent("bundle.mlmodelc/weights/weight.bin"))
        let cached = await lifecycle.installation(for: descriptor)
        XCTAssertEqual(
            cached,
            installed,
            "successful process evidence should avoid re-hashing on every consumer")
        let corrupted = await lifecycle.installation(
            for: descriptor,
            forceVerification: true)
        XCTAssertNil(corrupted)

        let healed = try await lifecycle.install(descriptor)
        XCTAssertEqual(healed.directory, installed.directory)
        try await lifecycle.remove(descriptor)
        let removed = await lifecycle.installation(for: descriptor)
        XCTAssertNil(removed)
    }

    /// Read-only files do not stop the same user, so this is what verification is for.
    private func tamper(with file: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try Data("tampered".utf8).write(to: file)
    }

    func testVerifiedLifecycleDiscardsEvidenceSupersededByInvalidation() async throws {
        let (descriptor, _) = try makeFixtureModel()
        let firstVerificationStarted = Gate()
        let releaseFirstVerification = Gate()
        let calls = CallCounter()
        let evidence = ModelStore.VerifiedInstallation(
            descriptorID: descriptor.id,
            descriptorRevision: descriptor.revision,
            directory: workspace.appendingPathComponent("verified"),
            artifactBytes: Int64(descriptor.totalSizeBytes))
        let lifecycle = VerifiedModelLifecycle(
            verifyInstallation: { _ in
                let call = await calls.next()
                if call == 1 {
                    await firstVerificationStarted.open()
                    await releaseFirstVerification.wait()
                    return evidence
                }
                return nil
            },
            installModel: { _, _ in evidence },
            removeModel: { _ in })

        let request = Task {
            await lifecycle.installation(
                for: descriptor,
                forceVerification: true)
        }
        await firstVerificationStarted.wait()
        await lifecycle.invalidate(descriptor)
        await releaseFirstVerification.open()

        let current = await request.value
        XCTAssertNil(current, "a waiter must not receive superseded installation evidence")
        let callCount = await calls.value
        XCTAssertEqual(callCount, 2, "the waiter must re-check current state after invalidation")
    }

    func testVerifiedLifecycleVerifiesAMissingModelOnceForConcurrentCallers() async throws {
        let (descriptor, _) = try makeFixtureModel()
        let releaseVerification = Gate()
        let calls = CallCounter()
        let lifecycle = VerifiedModelLifecycle(
            verifyInstallation: { _ in
                _ = await calls.next()
                await releaseVerification.wait()
                return nil
            },
            installModel: { _, _ in throw CancellationError() },
            removeModel: { _ in })

        let callers = await lifecycle.waitingCallers(3, for: descriptor)
        await releaseVerification.open()
        for caller in callers {
            let installation = await caller.value
            XCTAssertNil(installation)
        }

        let callCount = await calls.value
        XCTAssertEqual(callCount, 1)
    }

    func testVerifiedLifecycleForcedVerificationSupersedesAnOlderCheck() async throws {
        let (descriptor, _) = try makeFixtureModel()
        let firstVerificationStarted = Gate()
        let secondVerificationStarted = Gate()
        let releaseFirstVerification = Gate()
        let releaseSecondVerification = Gate()
        let calls = CallCounter()
        let obsoleteEvidence = ModelStore.VerifiedInstallation(
            descriptorID: descriptor.id,
            descriptorRevision: descriptor.revision,
            directory: workspace.appendingPathComponent("obsolete"),
            artifactBytes: Int64(descriptor.totalSizeBytes))
        let lifecycle = VerifiedModelLifecycle(
            verifyInstallation: { _ in
                let call = await calls.next()
                if call == 1 {
                    await firstVerificationStarted.open()
                    await releaseFirstVerification.wait()
                    return obsoleteEvidence
                }
                await secondVerificationStarted.open()
                await releaseSecondVerification.wait()
                return nil
            },
            installModel: { _, _ in obsoleteEvidence },
            removeModel: { _ in })

        let first = Task {
            await lifecycle.installation(
                for: descriptor,
                forceVerification: true)
        }
        await firstVerificationStarted.wait()
        let second = Task {
            await lifecycle.installation(
                for: descriptor,
                forceVerification: true)
        }
        await secondVerificationStarted.wait()
        await releaseFirstVerification.open()
        await releaseSecondVerification.open()

        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertNil(firstResult, "the original waiter must join the forced current check")
        XCTAssertNil(secondResult)
        let callCount = await calls.value
        XCTAssertGreaterThanOrEqual(callCount, 2)
        XCTAssertLessThanOrEqual(
            callCount,
            3,
            "a superseded waiter may perform one uncached confirmation after the current nil result")
    }

    func testVerifiedLifecycleSerializesInstallAndRemoveForOneDescriptor() async throws {
        let (descriptor, _) = try makeFixtureModel()
        let installStarted = Gate()
        let releaseInstall = Gate()
        let events = Recorder()
        let evidence = ModelStore.VerifiedInstallation(
            descriptorID: descriptor.id,
            descriptorRevision: descriptor.revision,
            directory: workspace.appendingPathComponent("verified"),
            artifactBytes: Int64(descriptor.totalSizeBytes))
        let lifecycle = VerifiedModelLifecycle(
            verifyInstallation: { _ in nil },
            installModel: { _, _ in
                await events.add("install-start")
                await installStarted.open()
                await releaseInstall.wait()
                await events.add("install-end")
                return evidence
            },
            removeModel: { _ in
                await events.add("remove")
            })

        let install = Task { try await lifecycle.install(descriptor) }
        await installStarted.wait()
        let remove = Task { try await lifecycle.remove(descriptor) }
        for _ in 0..<10 { await Task.yield() }
        let beforeRelease = await events.events
        XCTAssertEqual(beforeRelease, ["install-start"])

        await releaseInstall.open()
        _ = try await install.value
        try await remove.value

        let finalEvents = await events.events
        XCTAssertEqual(finalEvents, ["install-start", "install-end", "remove"])
        let current = await lifecycle.installation(for: descriptor)
        XCTAssertNil(current, "the later removal must remain the current lifecycle truth")
    }

    func testVerifiedLifecycleReportsInstallThatCommittedAfterCancellation() async throws {
        let (descriptor, _) = try makeFixtureModel()
        let installStarted = Gate()
        let releaseCommittedInstall = Gate()
        let evidence = ModelStore.VerifiedInstallation(
            descriptorID: descriptor.id,
            descriptorRevision: descriptor.revision,
            directory: workspace.appendingPathComponent("verified"),
            artifactBytes: Int64(descriptor.totalSizeBytes))
        let lifecycle = VerifiedModelLifecycle(
            verifyInstallation: { _ in nil },
            installModel: { _, _ in
                await installStarted.open()
                await releaseCommittedInstall.wait()
                return evidence
            },
            removeModel: { _ in })

        let install = Task { try await lifecycle.install(descriptor) }
        await installStarted.wait()
        install.cancel()
        await releaseCommittedInstall.open()

        let result = try await install.value
        XCTAssertEqual(result, evidence)
        let current = await lifecycle.installation(for: descriptor)
        XCTAssertEqual(
            current,
            evidence,
            "late cancellation must not report failure after filesystem publication")
    }

    func testChecksumMismatchRejectsDownload() async throws {
        let (descriptor, source) = try makeFixtureModel()
        // Attacker swaps the upstream file after we pinned its hash — same
        // byte count on purpose, so only the sha256 check can catch it.
        let original = try Data(contentsOf: source.appendingPathComponent("vocab.json"))
        try Data(repeating: UInt8(ascii: "x"), count: original.count).write(
            to: source.appendingPathComponent("vocab.json"))

        let store = ModelStore(rootDirectory: workspace.appendingPathComponent("store"), consumer: .tests)
        do {
            _ = try await store.ensureAvailable(descriptor)
            XCTFail("expected checksumMismatch")
        } catch let error as ModelStore.ModelStoreError {
            guard case .checksumMismatch(let path, _, _) = error else {
                return XCTFail("expected checksumMismatch, got \(error)")
            }
            XCTAssertEqual(path, "vocab.json")
        }

        // The rejected file must not be installed.
        let installed = try await store.directory(for: descriptor)
            .appendingPathComponent("vocab.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.path))
    }

    /// Two-artifact fixture "repo" served over file:// URLs.
    private func makeFixtureModel() throws -> (ModelDescriptor, sourceDirectory: URL) {
        let source = workspace.appendingPathComponent("upstream", isDirectory: true)
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("bundle.mlmodelc/weights"),
            withIntermediateDirectories: true)

        let weight = Data((0..<4096).map { UInt8($0 % 251) })
        let vocab = Data(#"{"0": "▁hola"}"#.utf8)
        try weight.write(to: source.appendingPathComponent("bundle.mlmodelc/weights/weight.bin"))
        try vocab.write(to: source.appendingPathComponent("vocab.json"))

        let descriptor = ModelDescriptor(
            id: "fixture",
            tasks: [.liveTranscription],
            displayName: "Fixture",
            folderName: "fixture-model",
            resolveBase: source,
            revision: "test",
            artifacts: [
                ModelArtifact(
                    path: "bundle.mlmodelc/weights/weight.bin",
                    sha256: Self.sha256(weight),
                    sizeBytes: weight.count),
                ModelArtifact(
                    path: "vocab.json",
                    sha256: Self.sha256(vocab),
                    sizeBytes: vocab.count),
            ],
            minimumRAMGB: 1,
            license: "MIT"
        )
        return (descriptor, source)
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension VerifiedModelLifecycle {
    /// Returns once every caller, queued on this actor in order, has reached its wait.
    func waitingCallers(
        _ count: Int, for descriptor: ModelDescriptor
    ) async -> [Task<ModelStore.VerifiedInstallation?, Never>] {
        let callers = (0..<count).map { _ in Task { await self.installation(for: descriptor) } }
        await Task { _ = self }.value
        return callers
    }
}

private actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private actor Recorder {
    private(set) var events: [String] = []
    func add(_ event: String) { events.append(event) }
}

private actor CallCounter {
    private(set) var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}

// MARK: - Segment mapping

final class ParakeetSegmentMapperTests: XCTestCase {
    private let meeting = MeetingID()

    func testLiveUpdateBecomesSegmentWithAbsoluteTimes() throws {
        var stream = ParakeetSegmentMapper.LiveStream()
        let segment = try stream.segment(
            text: " hola mundo ",
            isConfirmed: true,
            confidence: 0.93,
            tokenTimings: [
                timing("▁hola", 120.0, 120.4),
                timing("▁mundo", 120.5, 121.0),
            ],
            meetingID: meeting,
            channel: .system,
            language: "es"
        )
        XCTAssertNotNil(segment)
        XCTAssertEqual(segment?.text, "hola mundo")
        XCTAssertEqual(segment?.startTime, 120.0)
        XCTAssertEqual(segment?.endTime, 121.0)
        XCTAssertEqual(segment?.isFinal, true)
        XCTAssertEqual(segment?.channel, .system)
        XCTAssertEqual(segment?.language, "es")
        XCTAssertEqual(segment!.confidence!, 0.93, accuracy: 0.0001)
    }

    func testEmptyUpdateIsDropped() throws {
        var stream = ParakeetSegmentMapper.LiveStream()
        let segment = try stream.segment(
            text: "   ",
            isConfirmed: false,
            confidence: 0.5,
            tokenTimings: [],
            meetingID: meeting,
            channel: .microphone,
            language: nil
        )
        XCTAssertNil(segment)
    }

    /// Previously owned emission positions must not replay with a new window.
    func testOverlappingReDecodedTokensAreCut() throws {
        var stream = ParakeetSegmentMapper.LiveStream()
        _ = try stream.segment(
            text: "texto viejo", isConfirmed: false, confidence: 1,
            tokenTimings: [timing("▁texto", 10, 10.3), timing("▁viejo", 10.4, 10.8)],
            meetingID: meeting, channel: .microphone, language: nil)
        let segment = try stream.segment(
            text: "texto viejo repetido y algo nuevo",
            isConfirmed: true,
            confidence: 0.9,
            tokenTimings: [
                timing("▁texto", 10.0, 10.3),
                timing("▁viejo", 10.4, 10.8),
                timing("▁nuevo", 12.1, 12.6),
            ],
            meetingID: meeting,
            channel: .microphone,
            language: nil
        )
        XCTAssertEqual(segment?.text, "nuevo")
        XCTAssertEqual(segment?.startTime, 12.1)
        XCTAssertEqual(segment?.endTime, 12.6)
    }

    func testPureReDecodeUpdateIsDropped() throws {
        var stream = ParakeetSegmentMapper.LiveStream()
        _ = try stream.segment(
            text: "ya emitido", isConfirmed: false, confidence: 1,
            tokenTimings: [timing("▁ya", 5, 5.4), timing("▁emitido", 5.5, 6)],
            meetingID: meeting, channel: .microphone, language: nil)
        let segment = try stream.segment(
            text: "todo esto ya se había emitido",
            isConfirmed: true,
            confidence: 0.95,
            tokenTimings: [timing("▁ya", 5.0, 5.4), timing("▁emitido", 5.5, 6.0)],
            meetingID: meeting,
            channel: .microphone,
            language: nil
        )
        XCTAssertNil(segment)
    }

    func testMissingTimingsCannotClaimAudioOwnership() {
        var stream = ParakeetSegmentMapper.LiveStream()
        XCTAssertThrowsError(try stream.segment(
            text: "sin timings", isConfirmed: false, confidence: 0.7,
            tokenTimings: [], meetingID: meeting, channel: .microphone, language: nil))
    }

    func testEngineKeepsVendorHypothesisDiagnosticsOutOfConsole() {
        _ = ParakeetEngine(
            prepareLiveManager: { SlidingWindowAsrManager(config: $0) },
            prepareBatchManager: { AsrManager(config: $0) })
        XCTAssertFalse(AppLogger.mirrorsToConsole)
        XCTAssertEqual(AppLogger.minimumLevel, .warning)
    }

    @MainActor
    func testInvalidSampleRateThrowsInsteadOfBecomingSuccessfulSilence() async throws {
        for (samples, rate) in [([Float(0)], Double.nan), ([0], 0), ([0], -1)] {
            let manager = SlidingWindowAsrManager()
            let channel = ParakeetStreamChannel()
            let audio = AsyncStream<AudioChunk> { input in
                input.yield(AudioChunk(channel: .microphone, samples: samples, sampleRate: rate, timestamp: 0))
                input.finish()
            }
            do {
                try await ParakeetEngine.feed(audio, manager: manager, channelHolder: channel, probe: nil)
                XCTFail("malformed PCM cannot be skipped as silence")
            } catch ParakeetStreamChannel.Failure.invalidAudioChunk { }
            let bound = await channel.current
            XCTAssertNil(bound, "rejected PCM cannot acquire a capture channel")
            await manager.cancel()
        }
    }

    func testNonFiniteSamplesFeedAsSilenceAndBindTheChannel() async throws {
        for samples in [[Float.nan], [Float.infinity, 0.2]] {
            let manager = SlidingWindowAsrManager()
            let channel = ParakeetStreamChannel()
            let audio = AsyncStream<AudioChunk> { input in
                input.yield(AudioChunk(channel: .microphone, samples: samples, sampleRate: 16_000, timestamp: 0))
                input.finish()
            }
            try await ParakeetEngine.feed(audio, manager: manager, channelHolder: channel, probe: nil)
            let bound = await channel.current
            XCTAssertEqual(bound, .microphone, "A device glitch must not end the live session")
            await manager.cancel()
        }
    }

    @MainActor
    func testEmptyCallbackCannotBindOrFeedTheNativeJob() async throws {
        let manager = SlidingWindowAsrManager()
        let channel = ParakeetStreamChannel()
        let audio = AsyncStream<AudioChunk> { input in
            input.yield(AudioChunk(channel: .system, samples: [], sampleRate: 16_000, timestamp: 0))
            input.finish()
        }
        try await ParakeetEngine.feed(audio, manager: manager, channelHolder: channel, probe: nil)
        try await channel.set(.microphone)
        // A late subscriber would be rejected if even one buffer had been fed.
        let updates = await manager.tokenUpdates
        _ = try await manager.finish()
        var events = 0
        for try await update in updates {
            events += 1
            XCTAssertTrue(update.revision.isTerminal)
            XCTAssertTrue(update.tokens.isEmpty)
        }
        XCTAssertEqual(events, 1)
    }

    @MainActor
    func testProducerFailureCannotBeRelabeledByOutputDrivenCancellation() async throws {
        let channel = ParakeetStreamChannel()
        let cancelled = await channel.outcome(for: CancellationError(), cancelled: true)
        XCTAssertEqual(cancelled, .cancelled)
        await channel.markProducerFailure()
        let failed = await channel.outcome(for: CancellationError(), cancelled: true)
        XCTAssertEqual(failed, .failed)
    }

    @MainActor
    func testBufferedFinalDrainUsesTheSameReducerAndRetainsChannelAndConfirmation() async throws {
        let channel = ParakeetStreamChannel()
        try await channel.set(.system)
        let jobID = UUID()
        let updates = AsyncThrowingStream<SlidingWindowTokenUpdate, Error> { output in
            output.yield(.init(tokens: [timing("▁muy", 0, 0.2)], revision: .init(
                jobID: jobID, ordinal: 1, previousTokenCount: 0, retainedTokenCount: 0,
                stableTokenCount: 0, window: 0..<38400, center: 0..<32000, isTerminal: false)))
            output.yield(.init(tokens: [timing("▁muy", 0.2, 0.4), timing("▁bien", 0.4, 0.6)], revision: .init(
                jobID: jobID, ordinal: 2, previousTokenCount: 1, retainedTokenCount: 1,
                stableTokenCount: 2, window: 0..<38400, center: 0..<32000, isTerminal: false)))
            output.yield(.init(tokens: [], revision: .init(
                jobID: jobID, ordinal: 3, previousTokenCount: 3, retainedTokenCount: 3,
                stableTokenCount: 3, window: 0..<38400, center: 0..<32000, isTerminal: true)))
            output.finish()
        }
        let pair = AsyncThrowingStream<TranscriptSegment, Error>.makeStream()
        try await ParakeetEngine.consume(
            updates, hints: .init(language: "es", meetingID: meeting), channelHolder: channel,
            continuation: pair.continuation, probe: nil)
        pair.continuation.finish()
        var rows: [TranscriptSegment] = []
        var segments: [TranscriptSegment] = []
        for try await segment in pair.stream {
            segments.append(segment)
            CaptionCoalescer().apply(segment, to: &rows)
        }
        XCTAssertEqual(segments.map(\.isFinal), [false, true, false, true, false])
        XCTAssertEqual(segments.filter(\.isFinal).map(\.text), ["muy muy", "bien"])
        XCTAssertEqual(segments.filter { !$0.isFinal }.map(\.text), [" muy", " bien", ""])
        XCTAssertTrue(segments.allSatisfy { $0.channel == .system && $0.meetingID == meeting && $0.language == "es" })
        XCTAssertEqual(rows.map(\.text), ["muy muy bien"])
    }

    @MainActor
    func testCancelledConsumerDoesNotPublishBufferedUpdates() async throws {
        let channel = ParakeetStreamChannel()
        try await channel.set(.microphone)
        let updates = AsyncThrowingStream<SlidingWindowTokenUpdate, Error> { output in
            output.yield(.init(tokens: [timing("▁old", 0, 0.2)], revision: .init(
                jobID: UUID(), ordinal: 1, previousTokenCount: 0, retainedTokenCount: 0,
                stableTokenCount: 1, window: 0..<22400, center: 0..<16000, isTerminal: true)))
            output.finish()
        }
        let pair = AsyncThrowingStream<TranscriptSegment, Error>.makeStream()
        let task = Task {
            try await ParakeetEngine.consume(
                updates, hints: .init(meetingID: meeting), channelHolder: channel,
                continuation: pair.continuation, probe: nil)
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("A cancelled consumer must not process buffered updates")
        } catch is CancellationError { }
        pair.continuation.finish()
        var count = 0
        for try await _ in pair.stream { count += 1 }
        XCTAssertEqual(count, 0)
    }

    @MainActor
    func testAJobCannotRelabelItsDecoderWithAnotherChannel() async throws {
        let channel = ParakeetStreamChannel()
        try await channel.set(.system)
        try await channel.set(.system)
        do {
            try await channel.set(.microphone)
            XCTFail("One native decoder cannot own two audio channels")
        } catch is ParakeetStreamChannel.Failure { }
        let current = await channel.current
        XCTAssertEqual(current, .system)
    }

    func testMalformedUpdateCannotAdvanceOwnership() throws {
        for tokens in [
            [timing("▁bad", .nan, 1)],
            [timing("▁bad", 1, 0)],
            [timing("▁later", 1, 2), timing("▁earlier", 0, 1)]
        ] {
            var stream = ParakeetSegmentMapper.LiveStream()
            XCTAssertThrowsError(try stream.segment(
                text: "bad", isConfirmed: false, confidence: 1, tokenTimings: tokens,
                meetingID: meeting, channel: .microphone, language: nil))
            let valid = try stream.segment(
                text: "valid", isConfirmed: true, confidence: 1,
                tokenTimings: [timing("▁valid", 0, 0.2)],
                meetingID: meeting, channel: .microphone, language: nil)
            XCTAssertEqual(valid?.text, "valid")
        }
    }

    func testBatchSplitsAtPauses() {
        let timings = [
            timing("▁primera", 0.0, 0.5),
            timing("▁frase", 0.6, 1.0),
            // 2.5 s pause — new segment
            timing("▁segunda", 3.5, 4.0),
            timing("▁frase", 4.1, 4.5),
        ]
        let segments = ParakeetSegmentMapper.segments(
            fromBatchText: "primera frase segunda frase",
            tokenTimings: timings,
            audioDuration: 5.0,
            confidence: 0.9,
            meetingID: meeting,
            channel: .system,
            language: nil
        )
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].text, "primera frase")
        XCTAssertEqual(segments[1].text, "segunda frase")
        XCTAssertEqual(segments[0].endTime, 1.0)
        XCTAssertEqual(segments[1].startTime, 3.5)
        XCTAssertTrue(segments.allSatisfy(\.isFinal))
    }

    /// TDT timings carry no real gaps (token end = next token start), so
    /// sentence punctuation must cut even with zero pause between tokens.
    func testBatchSplitsAfterSentencePunctuation() {
        let timings = [
            timing("▁hola", 0.0, 0.5),
            timing("▁mundo.", 0.5, 1.0),
            timing("▁sigo", 1.0, 1.5),
            timing("▁hablando", 1.5, 2.0),
        ]
        let segments = ParakeetSegmentMapper.segments(
            fromBatchText: "hola mundo. sigo hablando",
            tokenTimings: timings,
            audioDuration: 2.0,
            confidence: 0.9,
            meetingID: meeting,
            channel: .system,
            language: nil
        )
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].text, "hola mundo.")
        XCTAssertEqual(segments[1].text, "sigo hablando")
        XCTAssertEqual(segments[1].startTime, 1.0)
    }

    func testALateClosingMarkStaysWithItsSentence() {
        let timings = [
            timing("▁is", 18.6, 19.0),
            timing("▁there", 19.0, 19.6),
            timing("▁one", 19.6, 20.0),
            timing("▁here", 20.0, 20.24),
            timing("?", 21.12, 21.44),
            timing("▁okay", 21.44, 22.0),
        ]
        let segments = ParakeetSegmentMapper.segments(
            fromBatchText: "is there one here? okay",
            tokenTimings: timings,
            audioDuration: 23,
            confidence: 0.9,
            meetingID: meeting,
            channel: .system,
            language: nil
        )
        XCTAssertEqual(segments.map(\.text), ["is there one here?", "okay"])
        XCTAssertEqual(segments[0].endTime, 20.24)
    }

    func testPunctuationNeverBecomesARowAndOpeningMarksLeadTheirSentence() {
        let timings = [
            timing(".", 0.0, 0.2),
            timing("▁¿", 2.0, 2.1),
            timing("▁vienes", 2.8, 3.2),
            timing("?", 3.2, 3.3),
        ]
        let segments = ParakeetSegmentMapper.segments(
            fromBatchText: ". ¿vienes?",
            tokenTimings: timings,
            audioDuration: 4,
            confidence: 0.9,
            meetingID: meeting,
            channel: .system,
            language: nil
        )
        XCTAssertEqual(segments.map(\.text), ["¿ vienes?"])
        XCTAssertEqual(segments[0].startTime, 2.8)
    }

    func testBatchWithoutTimingsYieldsSingleSegment() {
        let segments = ParakeetSegmentMapper.segments(
            fromBatchText: "todo el archivo",
            tokenTimings: [],
            audioDuration: 93.0,
            confidence: 0.88,
            meetingID: meeting,
            channel: .system,
            language: "es"
        )
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].startTime, 0)
        XCTAssertEqual(segments[0].endTime, 93.0)
        XCTAssertEqual(segments[0].text, "todo el archivo")
    }

    func testLongSegmentsSplitAtMaxDuration() {
        // 40 s of continuous tokens, one per second: must split before 30 s.
        let timings = (0..<40).map { second in
            timing("▁t\(second)", TimeInterval(second), TimeInterval(second) + 0.9)
        }
        let segments = ParakeetSegmentMapper.segments(
            fromBatchText: "x",
            tokenTimings: timings,
            audioDuration: 40,
            confidence: 0.9,
            meetingID: meeting,
            channel: .system,
            language: nil
        )
        XCTAssertGreaterThan(segments.count, 1)
        for segment in segments {
            XCTAssertLessThanOrEqual(segment.endTime - segment.startTime, 31)
        }
    }

    func testBatchPopulatesTimedWordsAcrossPunctuationSubwordsKoreanAndCJK() throws {
        // Opening mark, contraction subword, and late closing mark (does not stretch endTime).
        let spanishAndEnglish = [
            timing("▁¿", 1.0, 1.1),
            timing("▁don", 1.2, 1.5),
            timing("'t", 1.5, 1.7),
            timing("▁know", 1.7, 2.0),
            timing("?", 2.6, 2.7),
        ]
        let segments = ParakeetSegmentMapper.segments(
            fromBatchText: "¿ don't know?",
            tokenTimings: spanishAndEnglish,
            audioDuration: 3.0,
            confidence: 0.9,
            meetingID: meeting,
            channel: .system,
            language: nil
        )
        let first = try XCTUnwrap(segments.first)
        XCTAssertEqual(first.text, "¿ don't know?")
        let words = try XCTUnwrap(first.words)
        XCTAssertEqual(words.count, 2)
        XCTAssertEqual(words[0], TimedWord(text: "¿ don't", startTime: 1.2, endTime: 1.7))
        XCTAssertEqual(words[1], TimedWord(text: "know?", startTime: 1.7, endTime: 2.0))
        XCTAssertEqual(TimedWord.joinedText(words), first.text)

        // Korean Hangul uses spaces: non-initial Hangul subwords merge into one TimedWord.
        let korean = [
            timing("▁안녕", 0.0, 0.2),
            timing("하세", 0.2, 0.4),
            timing("요", 0.4, 0.6),
            timing("▁세계", 0.6, 1.0),
        ]
        let koreanWords = ParakeetSegmentMapper.timedWords(from: korean)
        XCTAssertEqual(koreanWords.map(\.text), ["안녕하세요", "세계"])
        XCTAssertEqual(koreanWords[0].startTime, 0.0, accuracy: 1e-6)
        XCTAssertEqual(koreanWords[0].endTime, 0.6, accuracy: 1e-6)
        XCTAssertEqual(TimedWord.joinedText(koreanWords), "안녕하세요 세계")

        // Unspaced Han/Kana tokens without "▁" stay individually timed with hasLeadingSpace == false.
        let japanese = [
            timing("▁日本", 0.0, 0.3),
            timing("語", 0.3, 0.5),
            timing("テスト", 0.5, 0.9),
        ]
        let japaneseWords = ParakeetSegmentMapper.timedWords(from: japanese)
        XCTAssertEqual(japaneseWords.map(\.text), ["日本", "語", "テスト"])
        XCTAssertEqual(japaneseWords.map(\.hasLeadingSpace), [true, false, false])
        XCTAssertEqual(TimedWord.joinedText(japaneseWords), "日本語テスト")

        // Leading closing mark and interpolated closing mark preserve text parity and isInterpolated.
        let leadingClosing = [
            timing("▁,", 0.0, 0.1),
            timing("▁hello", 0.2, 0.5),
            timing(".", 0.6, 0.7),
        ]
        let closingWords = ParakeetSegmentMapper.timedWords(
            from: leadingClosing, interpolatedTokenIndices: [2])
        XCTAssertEqual(closingWords.count, 1)
        XCTAssertEqual(closingWords[0].text, ", hello.")
        XCTAssertEqual(closingWords[0].startTime, 0.2, accuracy: 1e-6)
        XCTAssertEqual(closingWords[0].endTime, 0.5, accuracy: 1e-6)
        XCTAssertTrue(closingWords[0].isInterpolated)
        XCTAssertEqual(TimedWord.joinedText(closingWords), ParakeetSegmentMapper.joinedText(of: leadingClosing))
    }

    private func timing(_ token: String, _ start: TimeInterval, _ end: TimeInterval) -> TokenTiming {
        TokenTiming(token: token, tokenId: 0, startTime: start, endTime: end, confidence: 0.9)
    }
}

final class VocabularyPromptTests: XCTestCase {
    func testFormatsTermsAsNaturalSentence() {
        XCTAssertEqual(
            VocabularyPrompt.text(["QVTL", "Portavoz", "Ilarion"]),
            "In this meeting we discussed QVTL, Portavoz, Ilarion.")
    }

    func testFormatsSpanishTermsAsSpanishNaturalSentence() {
        XCTAssertEqual(
            VocabularyPrompt.text(["Qord2M", "Zephyr"], language: "es-CO"),
            "En esta reunión hablamos de Qord2M, Zephyr.")
    }

    func testEmptyAndBlankTermsYieldNoPrompt() {
        XCTAssertNil(VocabularyPrompt.text([]))
        XCTAssertNil(VocabularyPrompt.text(["  ", ""]))
    }

    func testParseSplitsAndTrimsCommaList() {
        XCTAssertEqual(
            VocabularyPrompt.parse(" QVTL , Portavoz,,  Ilarion "),
            ["QVTL", "Portavoz", "Ilarion"])
        XCTAssertEqual(VocabularyPrompt.parse(""), [])
    }
}

final class SpokenLanguageDetectorTests: XCTestCase {
    func testAutomaticRefineDoesNotPinOneLanguage() {
        XCTAssertNil(SpokenLanguageDetector.transcriptionLanguageHint())
    }

    func testHomogeneousSegmentLanguageTagsBecomeMeetingMetadata() {
        let segments = [
            languageSegment("This text was already refined in English.", language: "es-CO"),
            languageSegment("Another contaminated line after a refine pass.", language: "es"),
        ]

        XCTAssertEqual(SpokenLanguageDetector.homogeneousLanguage(in: segments), "es")
    }

    func testMixedSegmentLanguageTagsDoNotForceMeetingMetadata() {
        let segments = [
            languageSegment("uno dos tres", language: "es"),
            languageSegment("one two three", language: "en"),
        ]

        XCTAssertNil(SpokenLanguageDetector.homogeneousLanguage(in: segments))
    }

    func testExplicitTranscriptPolicyPinsRecoveryLanguage() {
        XCTAssertEqual(
            SpokenLanguageDetector.transcriptionLanguageHint(
                policy: .fixed(.spanish)),
            "es")
    }

    func testDetectsHomogeneousSpanishTextLocally() {
        let segments = [
            languageSegment(
                """
                La reunión se centró en la integración de mensajes y en aclarar \
                el contexto del proyecto con el equipo. También revisamos ingresos, \
                dependencias y próximos pasos para continuar el trabajo.
                """,
                language: nil),
        ]

        XCTAssertEqual(SpokenLanguageDetector.homogeneousLanguage(in: segments), "es")
    }

    func testMixedDetectedTextDoesNotForceOneMeetingLanguage() {
        let segments = [
            languageSegment(
                "Revisamos el presupuesto, los próximos pasos y la integración del proyecto.",
                language: nil),
            languageSegment(
                "We also discussed the launch plan, customer feedback, and support risks.",
                language: nil),
        ]

        XCTAssertNil(SpokenLanguageDetector.homogeneousLanguage(in: segments))
    }

    func testShortUnknownTranscriptFallsBackOnlyWhenProvided() {
        let segments = [languageSegment("ok", language: nil)]

        XCTAssertNil(SpokenLanguageDetector.homogeneousLanguage(in: segments))
        XCTAssertEqual(
            SpokenLanguageDetector.homogeneousLanguage(in: segments, fallback: "es-MX"),
            "es")
    }

    func testCanonicalLanguageCodeNormalizesBCP47Prefixes() {
        XCTAssertEqual(SpokenLanguageDetector.canonicalLanguageCode(" ES_CO "), "es")
        XCTAssertNil(SpokenLanguageDetector.canonicalLanguageCode("und"))
        XCTAssertNil(SpokenLanguageDetector.canonicalLanguageCode(""))
    }
}

final class AudioLevelTests: XCTestCase {
    func testQuietAudioIsBoostedToTargetPeak() {
        var samples: [Float] = [0.05, -0.1, 0.075]
        AudioLevel.normalizePeak(&samples)
        XCTAssertEqual(abs(samples[1]), 0.9, accuracy: 0.001)
        XCTAssertEqual(samples[0], 0.45, accuracy: 0.001)
    }

    func testHealthyAudioIsUntouched() {
        var samples: [Float] = [0.5, -0.95, 0.3]
        AudioLevel.normalizePeak(&samples)
        XCTAssertEqual(samples, [0.5, -0.95, 0.3])
    }

    func testGainIsCappedForNearSilence() {
        var samples: [Float] = [0.001, -0.0005]
        AudioLevel.normalizePeak(&samples)
        // 20x cap, not the 900x that target/peak would ask for.
        XCTAssertEqual(samples[0], 0.02, accuracy: 0.0001)
    }

    func testSilenceAndEmptyAreNoOps() {
        var empty: [Float] = []
        AudioLevel.normalizePeak(&empty)
        XCTAssertTrue(empty.isEmpty)
        var silence = [Float](repeating: 0, count: 8)
        AudioLevel.normalizePeak(&silence)
        XCTAssertEqual(silence, [Float](repeating: 0, count: 8))
    }
}

private func segment(
    _ text: String,
    channel: AudioChannel,
    meeting: MeetingID,
    start: TimeInterval,
    end: TimeInterval
) -> TranscriptSegment {
    TranscriptSegment(
        meetingID: meeting,
        channel: channel,
        text: text,
        startTime: start,
        endTime: end,
        isFinal: true)
}

private func languageSegment(_ text: String, language: String?) -> TranscriptSegment {
    TranscriptSegment(
        meetingID: MeetingID(),
        channel: .system,
        text: text,
        language: language,
        startTime: 0,
        endTime: 1,
        isFinal: true)
}

// MARK: - Mic bleed filter (field evidence, Jul 10)

/// With speakers, the mic hears the room; the refined mic channel must not
/// re-attribute the room's words to "Me" (a real demo showed 52% fake talk).
final class MicBleedFilterTests: XCTestCase {
    private func segment(
        _ text: String, channel: AudioChannel, start: TimeInterval, end: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: MeetingID(), speakerID: nil, channel: channel,
            text: text, startTime: start, endTime: end, isFinal: true)
    }

    func testRoomEchoInMicChannelIsDropped() {
        let system = [segment(
            "we updated all of the node asset IDs based on the spreadsheets",
            channel: .system, start: 100, end: 106)]
        let mic = [segment(
            "updated all the node asset IDs based on spreadsheets",
            channel: .microphone, start: 101, end: 105)]
        XCTAssertTrue(MicBleedFilter.filter(microphone: mic, system: system).isEmpty)
    }

    func testGenuineMicUtteranceSurvives() {
        let system = [segment(
            "we updated all of the node asset IDs",
            channel: .system, start: 100, end: 106)]
        let mic = [segment(
            "puedo compartir el dashboard que armamos ayer",
            channel: .microphone, start: 101, end: 105)]
        XCTAssertEqual(MicBleedFilter.filter(microphone: mic, system: system).count, 1)
    }

    func testSingleWordUtterancesRemainVisible() {
        let system = [segment("yeah exactly", channel: .system, start: 100, end: 102)]
        let mic = [segment("Yeah.", channel: .microphone, start: 100, end: 101)]
        XCTAssertEqual(MicBleedFilter.filter(microphone: mic, system: system).count, 1)
    }

    func testExactTwoWordCopyAtTheSameInstantIsDropped() {
        let system = [segment(
            "okay perfect", channel: .system, start: 100, end: 101.2)]
        let mic = [segment(
            "Okay perfect", channel: .microphone, start: 100.1, end: 101.3)]
        XCTAssertTrue(MicBleedFilter.filter(microphone: mic, system: system).isEmpty)
    }

    func testSequentialTwoWordReplySurvives() {
        let system = [segment(
            "thank you", channel: .system, start: 100, end: 101)]
        let mic = [segment(
            "Thank you", channel: .microphone, start: 101.2, end: 102)]
        XCTAssertEqual(MicBleedFilter.filter(microphone: mic, system: system).count, 1)
    }

    func testCrossTalkSharingMostOfAnEdgeSurvives() {
        // Both pairs share enough words to exceed the broad 60% containment
        // fallback, but the differing edge is real, contradictory speech.
        // Neither a shared opener nor a shared conclusion may erase it.
        let system = [
            segment(
                "we should ship the new build on friday after review",
                channel: .system, start: 100, end: 106),
            segment(
                "carla approved the release after security review",
                channel: .system, start: 110, end: 116),
        ]
        let mic = [
            segment(
                "we should ship the new build on monday after testing",
                channel: .microphone, start: 100, end: 106),
            segment(
                "diego rejected the release after security review",
                channel: .microphone, start: 110, end: 116),
        ]
        XCTAssertEqual(MicBleedFilter.filter(microphone: mic, system: system).count, 2)
    }

    func testTruncatedLeadingWindowCopyIsStillDropped() {
        // A system row that is entirely the leading window of the mic copy
        // remains bleed via the directional edges: the whole shorter row is
        // its own suffix, so suffix→prefix continuation covers containment.
        let system = [segment(
            "we updated all", channel: .system, start: 100, end: 101.5)]
        let mic = [segment(
            "we updated all of the node asset ids",
            channel: .microphone, start: 100, end: 104)]
        XCTAssertTrue(MicBleedFilter.filter(microphone: mic, system: system).isEmpty)
    }

    func testContiguousRollingSuffixAtTheSameInstantIsDropped() {
        let system = [segment(
            "it right now", channel: .system, start: 101.8, end: 103)]
        let mic = [segment(
            "we can we can do it right now",
            channel: .microphone,
            start: 100,
            end: 103)]
        XCTAssertTrue(MicBleedFilter.filter(microphone: mic, system: system).isEmpty)
    }

    func testDistantSystemTextDoesNotMatch() {
        let system = [segment(
            "we updated all of the node asset IDs based on the spreadsheets",
            channel: .system, start: 500, end: 506)]
        let mic = [segment(
            "updated all the node asset IDs based on spreadsheets",
            channel: .microphone, start: 101, end: 105)]
        XCTAssertEqual(MicBleedFilter.filter(microphone: mic, system: system).count, 1)
    }
}

/// From 5 repeats, a known silence phrase is dropped even with an irregular
/// cadence (bleed breaks the VAD rhythm while the flood continues).
final class RepeatedHallucinationCountTests: XCTestCase {
    func testHighCountDropsWithoutCadence() {
        let starts: [TimeInterval] = [10, 13, 47, 48, 120]
        let segments = starts.map {
            TranscriptSegment(
                meetingID: MeetingID(), speakerID: nil, channel: .microphone,
                text: "Thank you.", startTime: $0, endTime: $0 + 1, isFinal: true)
        }
        let phrases = TranscriptionTextFilter.repeatedSilenceHallucinationPhrases(in: segments)
        XCTAssertEqual(phrases, ["thank you"])
    }

    func testLowIrregularCountStillSurvives() {
        let starts: [TimeInterval] = [10, 13, 47]
        let segments = starts.map {
            TranscriptSegment(
                meetingID: MeetingID(), speakerID: nil, channel: .microphone,
                text: "Thank you.", startTime: $0, endTime: $0 + 1, isFinal: true)
        }
        XCTAssertTrue(
            TranscriptionTextFilter.repeatedSilenceHallucinationPhrases(in: segments).isEmpty)
    }
}

/// The lossy-refine guard must not fire against an impossible baseline:
/// a bleed-corrupted transcript claimed 108 min of speech in a 56-minute
/// meeting, flagging the GOOD refine (49:50 covered) as a failure.
final class RefineDraftLossyGuardTests: XCTestCase {
    private func draft(
        oldSpeech: TimeInterval, newSpeech: TimeInterval, meeting: TimeInterval?,
        speechEvidence: SpeechDecodeEvidence? = nil
    ) -> RefineDraft {
        let id = MeetingID()
        let segment = TranscriptSegment(
            meetingID: id, speakerID: nil, channel: .system,
            text: "x", startTime: 0, endTime: newSpeech, isFinal: true)
        return RefineDraft(
            sourceTranscriptRevision: 0,
            language: nil, speakers: [], segments: [segment],
            oldSegmentCount: 1, oldSpeakerCount: 1,
            oldSpeechSeconds: oldSpeech, meetingSeconds: meeting,
            speechEvidence: speechEvidence)
    }

    /// Field case: a transcript of silence hallucinations claimed 263:52 min;
    /// the speech-gated refine decoded 905 s of the 953 s Silero found.
    func testDecodedDetectedSpeechIsTheBaselineOverAHallucinatedTranscript() {
        let healthy = draft(
            oldSpeech: 15_832, newSpeech: 534, meeting: 10_153,
            speechEvidence: SpeechDecodeEvidence(detectedSeconds: 953, decodedSeconds: 904))
        XCTAssertFalse(healthy.looksLossy)
    }

    func testDecoderCollapseStillWarnsWithDetectedSpeech() {
        let lossy = draft(
            oldSpeech: 400, newSpeech: 300, meeting: 3_380,
            speechEvidence: SpeechDecodeEvidence(detectedSeconds: 2_000, decodedSeconds: 300))
        XCTAssertTrue(lossy.looksLossy)
    }

    func testEvidenceRequiresADetectorOnEveryChannel() {
        let gated = FileTranscription(
            text: "", segments: [], audioDuration: 60, processingTime: 1, detectedSpeechSeconds: 10)
        let ungated = FileTranscription(text: "", segments: [], audioDuration: 60, processingTime: 1)
        XCTAssertNotNil(SpeechDecodeEvidence([gated]))
        XCTAssertNil(SpeechDecodeEvidence([gated, ungated]))
        XCTAssertNil(SpeechDecodeEvidence([]))
    }

    func testCorruptBaselineIsCappedByMeetingDuration() {
        // Field case: old 108:54, new 49:50, meeting 56:20 → healthy.
        let healthy = draft(oldSpeech: 6_534, newSpeech: 2_990, meeting: 3_380)
        XCTAssertFalse(healthy.looksLossy)
    }

    func testGenuineLossStillWarns() {
        let lossy = draft(oldSpeech: 3_000, newSpeech: 900, meeting: 3_380)
        XCTAssertTrue(lossy.looksLossy)
    }

    func testUnknownDurationKeepsTheOldRule() {
        let lossy = draft(oldSpeech: 6_000, newSpeech: 2_000, meeting: nil)
        XCTAssertTrue(lossy.looksLossy)
    }
}

final class BoundedLiveAudioFeedsTests: XCTestCase {
    func testColdAttachmentReceivesOnlyNewestBufferedContext() async throws {
        let feeds = BoundedLiveAudioFeeds(
            channels: [.microphone],
            capacityPerChannel: 2)
        for index in 0..<5 {
            feeds.yield(AudioChunk(
                channel: .microphone,
                samples: [Float(index)],
                sampleRate: 16_000,
                timestamp: TimeInterval(index)))
        }
        feeds.finish()

        let stream = try XCTUnwrap(feeds.stream(for: .microphone))
        var timestamps: [TimeInterval] = []
        for await chunk in stream {
            timestamps.append(chunk.timestamp)
        }

        XCTAssertEqual(timestamps, [3, 4])
    }

    func testChannelsStayIsolated() async throws {
        let feeds = BoundedLiveAudioFeeds(
            channels: [.microphone, .system],
            capacityPerChannel: 2)
        feeds.yield(AudioChunk(
            channel: .microphone,
            samples: [0.1],
            sampleRate: 16_000,
            timestamp: 1))
        feeds.yield(AudioChunk(
            channel: .system,
            samples: [0.2],
            sampleRate: 16_000,
            timestamp: 2))
        feeds.finish()

        let mic = try XCTUnwrap(feeds.stream(for: .microphone))
        let system = try XCTUnwrap(feeds.stream(for: .system))
        var micTimes: [TimeInterval] = []
        var systemTimes: [TimeInterval] = []
        for await chunk in mic { micTimes.append(chunk.timestamp) }
        for await chunk in system { systemTimes.append(chunk.timestamp) }

        XCTAssertEqual(micTimes, [1])
        XCTAssertEqual(systemTimes, [2])
    }
}

final class ParakeetVerifiedLoadTests: XCTestCase {
    func testRejectsUnverifiedOptionalGraphBeforeLoading() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent(ModelNames.ASR.ctcHeadFile),
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await ParakeetEngine.load(fromVerifiedDirectory: directory)
            XCTFail("an unverified optional graph must not load")
        } catch ParakeetEngine.VerifiedLoadFailure.unexpectedOptionalModel {
            // Rejected before native compilation or a download-capable loader.
        }
    }
}


/// The rejected timestamp adapter, kept only to characterize why serving uses revisions.
extension ParakeetSegmentMapper {
    enum LiveFailure: Error { case missingTimings, invalidTimings }

    private struct LiveToken: Hashable, Sendable {
        let id: Int
        let piece: String
    }

    /// One reducer per native job. Starts identify emission positions; ends are
    /// display durations synthesized from the next token, not ownership cursors.
    /// Everything before the frontier is already owned. At the frontier, retain
    /// occurrence counts so equal-time subwords survive while replay is consumed
    /// only once. Retained state is limited to the current emission position.
    struct LiveStream: Sendable {
        private var frontier: TimeInterval?
        private var occurrences: [LiveToken: Int] = [:]
        private(set) var endTime: TimeInterval = 0
        private(set) var replayedAtFrontier = 0
        private(set) var replayedBeforeFrontier = 0

        mutating func segment( // swiftlint:disable:this function_parameter_count
            text: String,
            isConfirmed: Bool,
            confidence: Float,
            tokenTimings: [TokenTiming],
            meetingID: MeetingID,
            channel: AudioChannel,
            language: String?
        ) throws -> TranscriptSegment? {
            guard !tokenTimings.isEmpty else {
                guard text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw LiveFailure.missingTimings
                }
                return nil
            }
            guard tokenTimings.allSatisfy({
                $0.startTime.isFinite && $0.endTime.isFinite && $0.startTime >= 0 && $0.endTime >= $0.startTime
            }), zip(tokenTimings, tokenTimings.dropFirst()).allSatisfy({ $0.startTime <= $1.startTime }) else {
                throw LiveFailure.invalidTimings
            }

            var observed: [LiveToken: Int] = [:]
            var fresh: [TokenTiming] = []
            var nextFrontier = frontier
            var nextOccurrences = occurrences
            for timing in tokenTimings {
                if let frontier, timing.startTime < frontier {
                    replayedBeforeFrontier += 1
                    continue
                }
                let token = LiveToken(id: timing.tokenId, piece: timing.token)
                if timing.startTime == frontier {
                    observed[token, default: 0] += 1
                    if observed[token, default: 0] <= occurrences[token, default: 0] {
                        replayedAtFrontier += 1
                        continue
                    }
                }
                fresh.append(timing)
                if nextFrontier != timing.startTime {
                    nextFrontier = timing.startTime
                    nextOccurrences = [:]
                }
                nextOccurrences[token, default: 0] += 1
            }
            guard let first = fresh.first else { return nil }
            let end = fresh.reduce(first.endTime) { max($0, $1.endTime) }
            frontier = nextFrontier
            occurrences = nextOccurrences
            endTime = max(endTime, end)
            let body = joinedText(of: fresh)
            guard !body.isEmpty else { return nil }
            let startsWord = first.token.hasPrefix("▁") || first.token.first?.isWhitespace == true
            return TranscriptSegment(
                meetingID: meetingID, channel: channel, text: body, language: language,
                startTime: first.startTime, endTime: end,
                confidence: Double(confidence), isFinal: isConfirmed,
                liveUpdateMode: startsWord ? .tokenDelta : .tokenContinuation)
        }
    }
}
