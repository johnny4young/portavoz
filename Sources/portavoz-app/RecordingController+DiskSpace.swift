import Foundation
import PortavozCore

extension RecordingController {
    var isDiskFull: Bool {
        diskFullDetected
            || microphoneCaptureHealth == .diskFull
            || systemCaptureHealth == .diskFull
    }

    func applyCaptureHealthForTesting(
        microphone: RecordingSystemCaptureHealth,
        system: RecordingSystemCaptureHealth
    ) {
        microphoneCaptureHealth = microphone
        systemCaptureHealth = system
    }

    /// Checks available capacity on the recordings volume before/at recording
    /// start (`volumeAvailableCapacityForImportantUsageKey`) and periodically
    /// during capture (`volumeAvailableCapacityKey`), off the audio thread.
    func startDiskSpaceMonitoring(directory: URL, channelCount: Int) {
        diskSpaceMonitorTask?.cancel()
        let generation = captureHealthGeneration
        let effectiveChannels = max(1, channelCount)
        diskSpaceMonitorTask = Task { @MainActor [weak self] in
            let initialBytes = await Task.detached(priority: .utility) {
                RecordingDiskSpacePolicy.availableBytesAtStart(for: directory)
            }.value
            guard !Task.isCancelled else { return }
            if let controller = self, controller.captureHealthGeneration == generation {
                if let initialBytes,
                   RecordingDiskSpacePolicy.isLowAtStart(
                       availableBytes: initialBytes,
                       channelCount: effectiveChannels) {
                    controller.lowDiskSpaceMinutes = RecordingDiskSpacePolicy.estimatedRemainingMinutes(
                        availableBytes: initialBytes,
                        channelCount: effectiveChannels)
                } else if initialBytes != nil {
                    controller.lowDiskSpaceMinutes = nil
                }
            } else {
                return
            }

            let interval = RecordingDiskSpacePolicy.liveSamplingInterval
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let controller = self,
                      controller.captureHealthGeneration == generation else { return }
                let sampledBytes = await Task.detached(priority: .utility) {
                    RecordingDiskSpacePolicy.availableBytesDuringRecording(for: directory)
                }.value
                guard !Task.isCancelled, let controller = self,
                      controller.captureHealthGeneration == generation else { return }
                if let sampledBytes {
                    let isLow = RecordingDiskSpacePolicy.isLowDuringRecording(
                        availableBytes: sampledBytes,
                        channelCount: effectiveChannels)
                        || (controller.lowDiskSpaceMinutes != nil
                            && RecordingDiskSpacePolicy.isLowAtStart(
                                availableBytes: sampledBytes,
                                channelCount: effectiveChannels))
                    if isLow {
                        controller.lowDiskSpaceMinutes = RecordingDiskSpacePolicy.estimatedRemainingMinutes(
                            availableBytes: sampledBytes,
                            channelCount: effectiveChannels)
                    } else {
                        controller.lowDiskSpaceMinutes = nil
                    }
                }
            }
        }
    }

    func stopDiskSpaceMonitoring() {
        diskSpaceMonitorTask?.cancel()
        diskSpaceMonitorTask = nil
    }
}
