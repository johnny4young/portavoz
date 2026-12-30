import ApplicationKit
import DiarizationKit
import Foundation
import os
import PortavozCore

/// Per-app capture of Zoom. Muting the microphone makes a second app join, and
/// unmuting it makes the remote side silent, so the UI test orders both.
struct UITestPerAppCaptureRuntime: StartRecordingRuntime {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime {
        StartRecordingPreparedRuntime(
            channels: [.microphone, .system],
            tappedMeetingApps: ["Zoom"],
            liveTranscriptionAvailable: true)
    }

    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession {
        request.callbacks.liveTranscription(.available)
        return UITestPerAppCaptureSession {
            for index in 0..<510 {
                let timestamp = Double(index) * 0.02
                if index.isMultiple(of: 25) {
                    request.callbacks.level(PersistedAudioLevel(
                        channel: .microphone, peak: 0.35, rms: 0.2,
                        timestamp: timestamp, duration: 0.02))
                }
                request.callbacks.level(PersistedAudioLevel(
                    channel: .system, peak: 0.0, rms: 0.0,
                    timestamp: timestamp, duration: 0.02))
            }
        }
    }

    func cancelPreparation() async {}
    func scheduleIdleRelease() async {}
}

private actor UITestPerAppCaptureSession: StartRecordingSession {
    private let goSilent: @Sendable () -> Void
    private let appsHandler = OSAllocatedUnfairLock<(@Sendable ([String]) -> Void)?>(initialState: nil)

    init(goSilent: @escaping @Sendable () -> Void) { self.goSilent = goSilent }

    func stop() async -> StopRecordingCapture { StopRecordingCapture(publishedFiles: [:]) }
    func voiceprint() async -> Voiceprint? { nil }
    func cancelVoiceprintRead() async {}

    nonisolated func setTappedMeetingAppsHandler(_ handler: @escaping @Sendable ([String]) -> Void) {
        appsHandler.withLock { $0 = handler }
    }

    nonisolated func setMicrophoneMuted(_ value: Bool) {
        if value {
            appsHandler.withLock { $0 }?(["Zoom", "Vivaldi"])
        } else {
            goSilent()
        }
    }
}
