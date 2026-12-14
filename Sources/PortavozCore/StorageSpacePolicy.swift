import Foundation

/// Shared out-of-space / disk-quota error classifier across storage, model
/// downloads, and audio capture writers.
public enum DiskSpaceErrorClassifier {
    /// Whether a disk-full (`ENOSPC`, `NSFileWriteOutOfSpaceError`) or quota
    /// (`EDQUOT`) error appears anywhere in the error's underlying cause chain.
    public static func isOutOfSpace(_ error: any Error) -> Bool {
        isOutOfSpace(error as NSError)
    }

    public static func isOutOfSpace(_ error: NSError) -> Bool {
        isOutOfSpace(error, depth: 0)
    }

    private static func isOutOfSpace(_ error: NSError, depth: Int) -> Bool {
        guard depth < 16 else { return false }
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain,
           error.code == Int(ENOSPC) || error.code == Int(EDQUOT) {
            return true
        }
        // Core Audio / ExtAudioFile / AVAudioFile report disk full via OSStatus codes.
        if error.domain == NSOSStatusErrorDomain || error.domain == "com.apple.coreaudio.avfaudio" {
            let outOfSpaceOSStatuses: Set<Int> = [
                -34,      // dskFulErr
                -1425,    // errFSQuotaExceeded
                -1429,    // errFSNotEnoughSpaceForOperation
                100_028,  // kPOSIXErrorENOSPC
                100_069,  // kPOSIXErrorEDQUOT
                Int(ENOSPC),
                Int(EDQUOT)
            ]
            if outOfSpaceOSStatuses.contains(error.code) {
                return true
            }
        }
        var causes = (error.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError]) ?? []
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            causes.append(underlying)
        }
        return causes.contains { isOutOfSpace($0, depth: depth + 1) }
    }
}

/// Pure capacity thresholds and volume queries for recording disk-space checks.
public enum RecordingDiskSpacePolicy {
    /// 16-bit linear PCM uses 2 bytes per mono sample.
    public static let bytesPerSample: UInt64 = 2
    /// Pre-start warning margin: 30 minutes of dual-channel capture.
    public static let startWarningSeconds: TimeInterval = 30 * 60
    /// Live early-warning margin while recording: 5 minutes remaining.
    public static let liveWarningSeconds: TimeInterval = 5 * 60
    /// Periodic off-audio-thread check interval while recording.
    public static let liveSamplingInterval: TimeInterval = 45

    public static func estimatedBytes(
        durationSeconds: TimeInterval,
        sampleRate: Double,
        channelCount: Int
    ) -> UInt64 {
        guard durationSeconds.isFinite, durationSeconds > 0,
              sampleRate.isFinite, sampleRate > 0,
              channelCount > 0
        else { return 0 }
        let raw = durationSeconds * sampleRate * Double(bytesPerSample) * Double(channelCount)
        guard raw.isFinite, raw > 0 else { return UInt64.max }
        return raw >= Double(UInt64.max) ? UInt64.max : UInt64(raw.rounded(.up))
    }

    public static func isLowAtStart(
        availableBytes: UInt64,
        sampleRate: Double = 48_000,
        channelCount: Int = 2
    ) -> Bool {
        availableBytes < estimatedBytes(
            durationSeconds: startWarningSeconds,
            sampleRate: sampleRate,
            channelCount: channelCount)
    }

    public static func isLowDuringRecording(
        availableBytes: UInt64,
        sampleRate: Double = 48_000,
        channelCount: Int = 2
    ) -> Bool {
        availableBytes < estimatedBytes(
            durationSeconds: liveWarningSeconds,
            sampleRate: sampleRate,
            channelCount: channelCount)
    }

    public static func estimatedRemainingMinutes(
        availableBytes: UInt64,
        sampleRate: Double = 48_000,
        channelCount: Int = 2
    ) -> Int {
        let bytesPerMinute = estimatedBytes(
            durationSeconds: 60,
            sampleRate: sampleRate,
            channelCount: channelCount)
        guard bytesPerMinute > 0 else { return 0 }
        return Int(min(UInt64(Int.max), availableBytes / bytesPerMinute))
    }

    /// Reads the volume's capacity for important usage at recording start.
    /// Expensive purgeable-space accounting runs once at start, never on a loop.
    public static func availableBytesAtStart(for directory: URL) -> UInt64? {
        var target = existingAncestor(of: directory)
        target.removeAllCachedResourceValues()
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let values = try? target.resourceValues(forKeys: keys) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage, important >= 0 {
            return UInt64(important)
        }
        if let basic = values.volumeAvailableCapacity, basic >= 0 {
            return UInt64(basic)
        }
        return nil
    }

    /// Reads the lightweight available-capacity key for periodic live checks.
    public static func availableBytesDuringRecording(for directory: URL) -> UInt64? {
        var target = existingAncestor(of: directory)
        target.removeAllCachedResourceValues()
        guard let values = try? target.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
              let basic = values.volumeAvailableCapacity,
              basic >= 0
        else { return nil }
        return UInt64(basic)
    }

    private static func existingAncestor(of url: URL) -> URL {
        let manager = FileManager.default
        var current = url.standardizedFileURL
        while !manager.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return current
    }
}
