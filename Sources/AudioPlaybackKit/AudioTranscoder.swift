import AudioToolbox
import AVFoundation
import CryptoKit
import Darwin
import Foundation

/// Transcodes a meeting's lossless audio channels to speech-tuned AAC/m4a
/// using staged files, durability flushes, exclusive publication, and
/// idempotent crash reconciliation.
public enum AudioTranscoder {
    typealias AACEncoder = @Sendable (_ source: URL, _ output: URL) async throws -> Void
    public typealias BeforePublishHook = @Sendable () async throws -> Void
    public typealias PublishedChannelsHook = @Sendable (_ published: [ChannelFileInfo]) async throws -> Void

    public static let monoTargetBitrate = 64_000
    public static let stereoTargetBitrate = 96_000
    public static let maximumAACSampleRate = 48_000.0
    public static let defaultStaleStagingAge: TimeInterval = 60
    static let durationTolerance: TimeInterval = 0.5

    static let validAACSampleRates: [Double] = [
        8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000
    ]
    private static let canonicalChannelNames = ["system", "microphone"]

    public struct AACProfile: Equatable, Sendable {
        public let sampleRate: Double
        public let channelCount: Int
        public let bitrate: Int

        public init(sampleRate: Double, channelCount: Int, bitrate: Int) {
            self.sampleRate = sampleRate
            self.channelCount = channelCount
            self.bitrate = bitrate
        }
    }

    public struct ChannelFileInfo: Equatable, Sendable {
        public let url: URL
        public let sampleRate: Double
        public let channelCount: Int
        public let durationSeconds: TimeInterval
        public let byteCount: Int64
        public let sha256: String

        public init(
            url: URL,
            sampleRate: Double,
            channelCount: Int,
            durationSeconds: TimeInterval,
            byteCount: Int64,
            sha256: String
        ) {
            self.url = url
            self.sampleRate = sampleRate
            self.channelCount = channelCount
            self.durationSeconds = durationSeconds
            self.byteCount = byteCount
            self.sha256 = sha256
        }
    }

    public struct DirectoryReconciliation: Equatable, Sendable {
        /// Valid canonical `.m4a` files currently present on disk (including
        /// roll-forward pairs whose lossless original is listed in
        /// `rollForwardSourcesToRemove`).
        public let validCompressedChannels: [ChannelFileInfo]
        /// Lossless originals whose paired `.m4a` verified cleanly and may be
        /// removed once `.compressed` metadata is recorded.
        public let rollForwardSourcesToRemove: [URL]
        /// Corrupt `.m4a` files removed so the paired lossless source remains
        /// authoritative.
        public let rolledBackOutputs: [URL]
        /// Abandoned `.<channel>.<uuid>.partial.m4a` staging files removed.
        public let removedStagingFiles: [URL]
        /// Canonical `.m4a` files still on disk, readable or not.
        public let existingCompressedFiles: [URL]

        public init(
            validCompressedChannels: [ChannelFileInfo] = [],
            rollForwardSourcesToRemove: [URL] = [],
            rolledBackOutputs: [URL] = [],
            removedStagingFiles: [URL] = [],
            existingCompressedFiles: [URL] = []
        ) {
            self.validCompressedChannels = validCompressedChannels
            self.rollForwardSourcesToRemove = rollForwardSourcesToRemove
            self.rolledBackOutputs = rolledBackOutputs
            self.removedStagingFiles = removedStagingFiles
            self.existingCompressedFiles = existingCompressedFiles
        }
    }

    public enum TranscodeError: Error, LocalizedError, Equatable {
        case exportFailed(String)
        case outputAlreadyExists(String)

        public var errorDescription: String? {
            switch self {
            case .exportFailed(let reason):
                return "Could not compress audio: \(reason)"
            case .outputAlreadyExists(let filename):
                return "Could not compress audio because \(filename) already exists."
            }
        }
    }

    /// Distinguishes compression staging (`<hidden>.<uuid>.partial.m4a` and
    /// `.<uuid>.downmix.partial.caf`) from capture staging (`<channel>.partial.caf`).
    public static func isCompressionStagingFilename(_ filename: String) -> Bool {
        filename.hasPrefix(".")
            && (filename.hasSuffix(".partial.m4a") || filename.hasSuffix(".downmix.partial.caf"))
    }

    /// Removes abandoned `.<channel>.<uuid>.partial.m4a` staging files that
    /// have aged past `minimumAge`. Safe even when the meeting is not settled.
    @discardableResult
    public static func removeAbandonedStagingFiles(
        in directory: URL,
        minimumAge: TimeInterval = defaultStaleStagingAge,
        now: Date = Date()
    ) -> [URL] {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [])
        else { return [] }

        var removed: [URL] = []
        for entry in entries where isCompressionStagingFilename(entry.lastPathComponent) {
            let values = try? entry.resourceValues(
                forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            if minimumAge > 0, let modified = values?.contentModificationDate,
               now.timeIntervalSince(modified) < minimumAge {
                continue
            }
            if (try? manager.removeItem(at: entry)) != nil {
                removed.append(entry)
            }
        }
        return removed
    }

    /// Reconciles interrupted compression files inside a **settled** meeting
    /// directory. Callers must verify settled admission before invoking this;
    /// outside settled state, call `removeAbandonedStagingFiles(in:)` only.
    /// With a `recordedDigests` entry (live `.compressed` row), a lossless
    /// sibling is removed only when the `.m4a` still matches that digest; a
    /// readable mismatch keeps both files.
    public static func reconcileSettledDirectory(
        _ directory: URL,
        losslessExtensions: Set<String>,
        recordedDigests: [String: String] = [:],
        minimumStagingAge: TimeInterval = defaultStaleStagingAge,
        now: Date = Date()
    ) throws -> DirectoryReconciliation {
        let removedStaging = removeAbandonedStagingFiles(
            in: directory, minimumAge: minimumStagingAge, now: now)
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [])
        else {
            return DirectoryReconciliation(
                removedStagingFiles: removedStaging,
                existingCompressedFiles: existingCompressedFiles(in: directory))
        }

        let regularFiles = entries.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        let normalizedLossless = Set(losslessExtensions.map { $0.lowercased() })

        var validCompressed: [ChannelFileInfo] = []
        var rollForwardSources: [URL] = []
        var rolledBackOutputs: [URL] = []

        for channel in canonicalChannelNames {
            let outcome = try reconcileChannel(
                named: channel,
                in: directory,
                regularFiles: regularFiles,
                losslessExtensions: normalizedLossless,
                recordedDigest: recordedDigests[channel])
            if let info = outcome.validCompressed { validCompressed.append(info) }
            rollForwardSources.append(contentsOf: outcome.rollForwardSources)
            if let rolledBack = outcome.rolledBackOutput { rolledBackOutputs.append(rolledBack) }
        }

        let existingCompressed = existingCompressedFiles(in: directory)
        return DirectoryReconciliation(
            validCompressedChannels: validCompressed,
            rollForwardSourcesToRemove: rollForwardSources,
            rolledBackOutputs: rolledBackOutputs,
            removedStagingFiles: removedStaging,
            existingCompressedFiles: existingCompressed)
    }

    /// Transcodes every raw channel as one failure-safe batch. Originals remain
    /// in place until every staged AAC output is verified, flushed, published
    /// via `RENAME_EXCL`, parent-directory synced, and acknowledged by
    /// `onPublished`.
    public static func toAAC(
        sources: [URL],
        deleteSources: Bool = true,
        beforePublish: BeforePublishHook? = nil,
        onPublished: PublishedChannelsHook? = nil
    ) async throws -> [URL] {
        try await toAAC(
            sources: sources,
            deleteSources: deleteSources,
            beforePublish: beforePublish,
            onPublished: onPublished,
            encoder: encodeAAC)
    }

    static func toAAC(
        sources: [URL],
        deleteSources: Bool = true,
        beforePublish: BeforePublishHook? = nil,
        onPublished: PublishedChannelsHook? = nil,
        encoder: AACEncoder
    ) async throws -> [URL] {
        guard !sources.isEmpty else { return [] }
        let rawSources = sources.filter { $0.pathExtension.lowercased() != "m4a" }
        guard !rawSources.isEmpty else { return sources }

        let (outputs, parentDirectory) = try validatedBatchOutputs(for: rawSources)
        let stagedOutputs = outputs.map { stagingURL(for: $0) }
        let verifiedInfos = try await stageVerifiedChannels(
            rawSources: rawSources,
            outputs: outputs,
            stagedOutputs: stagedOutputs,
            beforePublish: beforePublish,
            encoder: encoder)

        try publishStagedBatch(
            stagedOutputs: stagedOutputs,
            outputs: outputs,
            parentDirectory: parentDirectory)

        // Publication has crossed its durable boundary. If persisting derived
        // metadata fails, keep both the valid `.m4a` and lossless originals so
        // the next settled reconciliation rolls forward cleanly. The caller's
        // cancellation no longer applies past this point.
        if let onPublished {
            try await Task { try await onPublished(verifiedInfos) }.value
        }

        if deleteSources {
            removeFiles(rawSources)
        }

        let replacements = Dictionary(
            uniqueKeysWithValues: zip(rawSources, outputs).map {
                ($0.standardizedFileURL, $1)
            })
        return sources.map { source in
            replacements[source.standardizedFileURL] ?? source
        }
    }

    private static func existingCompressedFiles(in directory: URL) -> [URL] {
        canonicalChannelNames
            .map { directory.appendingPathComponent("\($0).m4a") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// True when a compression staging file exists or a channel has both an
    /// `.m4a` and a lossless sibling, the only states reconciliation changes
    /// without a database gap.
    public static func needsReconciliation(
        in directory: URL,
        losslessExtensions: Set<String>
    ) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return false }
        if names.contains(where: isCompressionStagingFilename) { return true }
        let normalized = Set(losslessExtensions.map { $0.lowercased() })
        return canonicalChannelNames.contains { channel in
            names.contains("\(channel).m4a") && names.contains { name in
                let url = URL(fileURLWithPath: name)
                return url.deletingPathExtension().lastPathComponent == channel
                    && normalized.contains(url.pathExtension.lowercased())
            }
        }
    }

    /// Lists canonical channel files (`system` / `microphone`) whose extension
    /// matches `losslessExtensions` inside `directory`.
    public static func losslessChannelFiles(
        in directory: URL,
        losslessExtensions: Set<String>
    ) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [])
        else { return [] }
        let normalized = Set(losslessExtensions.map { $0.lowercased() })
        return entries.filter { file in
            let stem = file.deletingPathExtension().lastPathComponent
            let ext = file.pathExtension.lowercased()
            return canonicalChannelNames.contains(stem) && normalized.contains(ext)
        }
    }

    /// Removes a set of files best-effort.
    public static func removeFiles(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Bytes on disk for a set of files (missing ones count as 0).
    public static func totalBytes(of urls: [URL]) -> Int64 {
        urls.reduce(0) { sum, url in
            // URL resource values may retain a file-size cache after this
            // exact URL was deleted during compression. Query the filesystem
            // so before/after accounting reflects what is actually on disk.
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
    }
}

private struct ChannelReconciliationOutcome {
    let validCompressed: AudioTranscoder.ChannelFileInfo?
    let rollForwardSources: [URL]
    let rolledBackOutput: URL?
}

extension AudioTranscoder {
    static func stagingURL(for canonicalOutput: URL) -> URL {
        let stem = canonicalOutput.deletingPathExtension().lastPathComponent
        let token = UUID().uuidString.lowercased()
        return canonicalOutput
            .deletingLastPathComponent()
            .appendingPathComponent(".\(stem).\(token).partial.m4a")
    }

    private static func reconcileChannel(
        named channel: String,
        in directory: URL,
        regularFiles: [URL],
        losslessExtensions: Set<String>,
        recordedDigest: String?
    ) throws -> ChannelReconciliationOutcome {
        let manager = FileManager.default
        let m4aURL = directory.appendingPathComponent("\(channel).m4a")
        let hasM4A = manager.fileExists(atPath: m4aURL.path)
        let losslessMatches = regularFiles.filter { file in
            file.deletingPathExtension().lastPathComponent == channel
                && losslessExtensions.contains(file.pathExtension.lowercased())
        }

        if hasM4A, !losslessMatches.isEmpty {
            let inspectedM4A = try inspectAudioIfReadable(at: m4aURL)
            let sourceDurations = losslessMatches.map { AudioFileDuration.seconds(of: $0) }
            let isValid: Bool
            if let info = inspectedM4A, let recordedDigest {
                guard info.sha256 == recordedDigest else {
                    // Truncated or changed outside this app: keep both copies.
                    return ChannelReconciliationOutcome(
                        validCompressed: nil, rollForwardSources: [], rolledBackOutput: nil)
                }
                isValid = true
            } else if let info = inspectedM4A {
                isValid = sourceDurations.allSatisfy { (duration: TimeInterval?) -> Bool in
                    guard let duration else { return false }
                    return abs(info.durationSeconds - duration) <= durationTolerance
                }
            } else {
                isValid = false
            }
            if isValid, let info = inspectedM4A {
                return ChannelReconciliationOutcome(
                    validCompressed: info,
                    rollForwardSources: losslessMatches,
                    rolledBackOutput: nil)
            }
            if sourceDurations.contains(where: { $0 != nil }) {
                try manager.removeItem(at: m4aURL)
                return ChannelReconciliationOutcome(
                    validCompressed: nil,
                    rollForwardSources: [],
                    rolledBackOutput: m4aURL)
            }
            return ChannelReconciliationOutcome(
                validCompressed: inspectedM4A,
                rollForwardSources: [],
                rolledBackOutput: nil)
        }

        if hasM4A, let info = try inspectAudioIfReadable(at: m4aURL) {
            return ChannelReconciliationOutcome(
                validCompressed: info,
                rollForwardSources: [],
                rolledBackOutput: nil)
        }
        return ChannelReconciliationOutcome(
            validCompressed: nil,
            rollForwardSources: [],
            rolledBackOutput: nil)
    }

    private static func validatedBatchOutputs(for rawSources: [URL]) throws -> ([URL], URL) {
        let outputs = rawSources.map {
            $0.deletingPathExtension().appendingPathExtension("m4a")
        }
        guard Set(outputs.map(\.standardizedFileURL)).count == outputs.count else {
            throw TranscodeError.exportFailed("multiple channels resolve to the same output")
        }
        if let existing = outputs.first(where: {
            FileManager.default.fileExists(atPath: $0.path)
        }) {
            throw TranscodeError.outputAlreadyExists(existing.lastPathComponent)
        }

        let parentDirectories = Set(outputs.map {
            $0.deletingLastPathComponent().standardizedFileURL
        })
        guard parentDirectories.count == 1, let parentDirectory = parentDirectories.first else {
            throw TranscodeError.exportFailed("meeting channels are not colocated")
        }
        return (outputs, parentDirectory)
    }

    private static func stageVerifiedChannels(
        rawSources: [URL],
        outputs: [URL],
        stagedOutputs: [URL],
        beforePublish: BeforePublishHook?,
        encoder: AACEncoder
    ) async throws -> [ChannelFileInfo] {
        var verifiedInfos: [ChannelFileInfo] = []
        verifiedInfos.reserveCapacity(rawSources.count)
        do {
            for index in rawSources.indices {
                try Task.checkCancellation()
                try await encoder(rawSources[index], stagedOutputs[index])
                try Task.checkCancellation()
                let info = try verifyAudio(at: stagedOutputs[index], matching: rawSources[index])
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: stagedOutputs[index].path)
                try flushFileToDisk(stagedOutputs[index])
                verifiedInfos.append(ChannelFileInfo(
                    url: outputs[index],
                    sampleRate: info.sampleRate,
                    channelCount: info.channelCount,
                    durationSeconds: info.durationSeconds,
                    byteCount: info.byteCount,
                    sha256: info.sha256))
            }
            try Task.checkCancellation()
            if let beforePublish {
                try await beforePublish()
            }
            return verifiedInfos
        } catch {
            removeFiles(stagedOutputs)
            throw error
        }
    }

    private static func publishStagedBatch(
        stagedOutputs: [URL],
        outputs: [URL],
        parentDirectory: URL
    ) throws {
        var publishedOutputs: [URL] = []
        do {
            for index in outputs.indices {
                try exclusiveRename(from: stagedOutputs[index], to: outputs[index])
                publishedOutputs.append(outputs[index])
            }
        } catch {
            removeFiles(stagedOutputs)
            // Only unlink canonical outputs that this exact call created via
            // RENAME_EXCL, never touching a peer process's published file.
            removeFiles(publishedOutputs)
            throw error
        }
        try? flushDirectoryToDisk(parentDirectory)
    }

    static func verifyAudio(at output: URL, matching source: URL) throws -> ChannelFileInfo {
        let info = try inspectAudio(at: output)
        guard let sourceDuration = AudioFileDuration.seconds(of: source),
              abs(info.durationSeconds - sourceDuration) <= durationTolerance
        else {
            throw TranscodeError.exportFailed("output duration does not match the original")
        }
        return info
    }

    static func inspectAudio(at url: URL) throws -> ChannelFileInfo {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let fileSize = (attributes[.size] as? NSNumber)?.int64Value, fileSize > 0 else {
            throw TranscodeError.exportFailed("output is empty")
        }
        guard let audioFile = try? AVAudioFile(forReading: url) else {
            throw TranscodeError.exportFailed("output is not readable audio")
        }
        let format = audioFile.fileFormat
        let sampleRate = format.sampleRate
        let channelCount = Int(format.channelCount)
        guard sampleRate.isFinite, sampleRate > 0, channelCount > 0 else {
            throw TranscodeError.exportFailed("output has invalid audio format")
        }
        let duration = Double(audioFile.length) / audioFile.processingFormat.sampleRate
        guard duration.isFinite, duration > 0 else {
            throw TranscodeError.exportFailed("output is not readable audio")
        }
        let digest = try sha256(of: url)
        return ChannelFileInfo(
            url: url,
            sampleRate: sampleRate,
            channelCount: channelCount,
            durationSeconds: duration,
            byteCount: fileSize,
            sha256: digest)
    }

    /// A cancelled hash must not make a valid file look unreadable.
    private static func inspectAudioIfReadable(at url: URL) throws -> ChannelFileInfo? {
        do {
            return try inspectAudio(at: url)
        } catch let error as CancellationError {
            throw error
        } catch {
            return nil
        }
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let reachedEnd = try autoreleasepool { () throws -> Bool in
                guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else {
                    return true
                }
                hasher.update(data: data)
                return false
            }
            if reachedEnd { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func exclusiveRename(
        from staged: URL,
        to destination: URL,
        renameExclusive: (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32 = {
            renamex_np($0, $1, UInt32(RENAME_EXCL))
        }
    ) throws {
        try staged.withUnsafeFileSystemRepresentation { sourcePath in
            try destination.withUnsafeFileSystemRepresentation { destPath in
                guard let sourcePath, let destPath else {
                    throw publicationError(EINVAL, destination: destination)
                }
                if renameExclusive(sourcePath, destPath) == 0 { return }
                let code = errno
                // exFAT and some network volumes lack RENAME_EXCL: reserve the
                // name with O_EXCL, then replace that placeholder.
                guard code == ENOTSUP || code == EINVAL else {
                    throw publicationError(code, destination: destination)
                }
                let placeholder = open(destPath, O_WRONLY | O_CREAT | O_EXCL, 0o600)
                guard placeholder >= 0 else {
                    throw publicationError(errno, destination: destination)
                }
                close(placeholder)
                guard rename(sourcePath, destPath) == 0 else {
                    let renameError = errno
                    unlink(destPath)
                    throw publicationError(renameError, destination: destination)
                }
            }
        }
    }

    private static func publicationError(_ code: Int32, destination: URL) -> TranscodeError {
        if code == EEXIST {
            return .outputAlreadyExists(destination.lastPathComponent)
        }
        let message = String(cString: strerror(code))
        return .exportFailed("could not publish compressed audio: \(message)")
    }

    private static func flushFileToDisk(_ url: URL) throws {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else {
                errno = EINVAL
                return -1
            }
            return open(path, O_RDWR)
        }
        guard fd >= 0 else {
            let message = String(cString: strerror(errno))
            throw TranscodeError.exportFailed("could not flush staged audio: \(message)")
        }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 {
            let message = String(cString: strerror(errno))
            throw TranscodeError.exportFailed("could not flush staged audio: \(message)")
        }
    }

    private static func flushDirectoryToDisk(_ directory: URL) throws {
        let fd = directory.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else {
                errno = EINVAL
                return -1
            }
            return open(path, O_RDONLY | O_DIRECTORY)
        }
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fsync(fd)
    }
}
