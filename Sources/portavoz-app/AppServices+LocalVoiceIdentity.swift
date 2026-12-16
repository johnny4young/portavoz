import ApplicationKit
import AudioCaptureKit
import DiarizationKit
import Foundation
import PlatformKit

enum LocalVoiceCaptureError: Error, Equatable {
    case microphonePermissionDenied
}

extension AppServices {
    func localVoiceIdentityStatus() async throws -> Voiceprint? {
        guard case .status(let voiceprint) = try await localVoiceIdentity.execute(.status)
        else { return nil }
        return voiceprint
    }

    func enrollLocalVoice(
        from sample: LocalVoiceSample,
        progress: @escaping LocalVoiceEnrollmentProgressHandler = { _ in }
    ) async throws -> Voiceprint {
        guard case .enrolled(let voiceprint) = try await localVoiceIdentity.execute(
            .enrollSample(sample, progress: progress))
        else { throw ManageLocalVoiceIdentityError.unsupportedEnrollmentSource }
        return voiceprint
    }

    func recordAndEnrollLocalVoice(
        seconds: Int,
        mode: LocalVoiceCaptureMode,
        progress: @escaping LocalVoiceEnrollmentProgressHandler = { _ in }
    ) async throws -> Voiceprint {
        guard case .enrolled(let voiceprint) = try await localVoiceIdentity.execute(
            .recordAndEnroll(seconds: seconds, mode: mode, progress: progress))
        else { throw ManageLocalVoiceIdentityError.unsupportedEnrollmentSource }
        return voiceprint
    }

    func deleteLocalVoiceIdentity() async throws {
        _ = try await localVoiceIdentity.execute(.delete)
    }

    private var localVoiceIdentity: ManageLocalVoiceIdentity {
        let arguments = ProcessInfo.processInfo.arguments
        let usesTemporaryStore = arguments.contains("-use-temp-store")
        return ManageLocalVoiceIdentity(
            sampleCapture: AppLocalVoiceSampleCapture(
                authorizeMicrophone: { [microphonePermissions] in
                    await microphonePermissions.authorizeIfNeeded()
                }),
            identities: AppLocalVoiceIdentityStore(
                storage: voiceprintStore,
                disabled: usesTemporaryStore,
                simulateUnavailable: usesTemporaryStore
                    && arguments.contains("-simulate-voice-storage-unavailable")),
            sampleExtractor: AppLocalVoiceSampleExtractor(services: self))
    }
}

private struct AppLocalVoiceIdentityStore: LocalVoiceIdentityStoring {
    let storage: VoiceprintStore
    let disabled: Bool
    let simulateUnavailable: Bool

    func loadVoiceIdentity() async throws -> Voiceprint? {
        if simulateUnavailable {
            throw VoiceprintStore.VoiceprintError.missingKey
        }
        guard !disabled else { return nil }
        let storage = storage
        return try await Task.detached(priority: .utility) {
            try storage.load()
        }.value
    }

    func saveVoiceIdentity(_ voiceprint: Voiceprint) async throws {
        guard !disabled else { return }
        let storage = storage
        try await Task.detached(priority: .utility) {
            try storage.save(voiceprint)
        }.value
    }

    func deleteVoiceIdentity() async throws {
        guard !disabled else { return }
        let storage = storage
        try await Task.detached(priority: .utility) {
            try storage.delete()
        }.value
    }
}

@MainActor
private final class AppLocalVoiceSampleExtractor: LocalVoiceSampleIdentityExtracting {
    private weak var services: AppServices?

    init(services: AppServices) {
        self.services = services
    }

    func extractVoiceIdentity(from sample: LocalVoiceSample) async throws -> Voiceprint {
        guard let services else { throw CancellationError() }
        let runtime = try await services.acquireDiarizationRuntime()
        defer {
            _ = services.finishDiarizationRuntime(runtime)
            services.scheduleRecordingEnginesRelease()
        }
        let diarizer = services.makeDiarizer(from: runtime)
        return try await diarizer.extractVoiceprint(
            fromSamples: sample.samples,
            sampleRate: sample.sampleRate)
    }
}

private struct AppLocalVoiceSampleCapture: LocalVoiceSampleCapturing {
    let authorizeMicrophone: @Sendable () async -> Bool

    func captureVoiceSample(
        seconds: Int,
        mode: LocalVoiceCaptureMode,
        progress: @escaping LocalVoiceEnrollmentProgressHandler
    ) async throws -> LocalVoiceSample {
        guard await authorizeMicrophone() else {
            throw LocalVoiceCaptureError.microphonePermissionDenied
        }
        try Task.checkCancellation()
        let microphone = MicrophoneSource(voiceProcessing: mode == .echoCancelled)
        let stream = try await microphone.start()
        var samples: [Float] = []
        var sampleRate = 16_000.0
        let clock = ContinuousClock()
        let startedAt = clock.now
        var lastRemaining = seconds
        do {
            for try await chunk in stream {
                try Task.checkCancellation()
                samples.append(contentsOf: chunk.samples)
                sampleRate = chunk.sampleRate
                let elapsed = startedAt.duration(to: clock.now).timeInterval
                let remaining = max(0, seconds - Int(elapsed))
                if remaining != lastRemaining {
                    lastRemaining = remaining
                    await progress(.capturing(secondsRemaining: remaining))
                }
                if elapsed >= Double(seconds) { break }
            }
            await microphone.stop()
            return LocalVoiceSample(samples: samples, sampleRate: sampleRate)
        } catch {
            await microphone.stop()
            throw error
        }
    }
}
