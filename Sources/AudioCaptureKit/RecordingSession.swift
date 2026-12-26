import Foundation
import PortavozCore

/// Coordinates capture sources and per-channel writers for one meeting
/// recording. Channels stay separate on disk (`microphone.caf`,
/// `system.caf` — CAF for crash-safety) — the foundation of structural
/// who-said-what.
public actor RecordingSession {
    public struct Summary: Sendable {
        /// Reader-visible files that passed inspection and atomic publication.
        public let files: [AudioChannel: URL]
        /// Finalized media evidence keyed by structural capture channel.
        public let publishedFiles: [AudioChannel: PublishedCaptureFile]
        /// Exact PCM frames accepted by each channel writer. Keeping the
        /// integer count alongside derived seconds lets long-run evidence
        /// detect even one lost or duplicated frame without floating-point
        /// reconstruction.
        public let framesWritten: [AudioChannel: Int64]
        public let secondsWritten: [AudioChannel: TimeInterval]
        /// Highest absolute sample per channel (0...1). A channel that wrote
        /// audio but peaks at 0 delivered pure silence — on `.system` that
        /// almost always means the system-audio-recording permission is
        /// missing (macOS taps yield silence instead of failing).
        public let peaks: [AudioChannel: Float]
        /// Root-mean-square amplitude per channel (0...1 for normal PCM).
        public let rms: [AudioChannel: Float]
        /// Capture errors per channel; a failed channel doesn't kill the session.
        public let errors: [AudioChannel: String]
        public let captureReport: CaptureReport?

        public init(
            files: [AudioChannel: URL],
            framesWritten: [AudioChannel: Int64] = [:],
            secondsWritten: [AudioChannel: TimeInterval],
            peaks: [AudioChannel: Float] = [:],
            rms: [AudioChannel: Float] = [:],
            publishedFiles: [AudioChannel: PublishedCaptureFile] = [:],
            errors: [AudioChannel: String] = [:],
            captureReport: CaptureReport? = nil
        ) {
            self.files = files
            self.publishedFiles = publishedFiles
            self.framesWritten = framesWritten
            self.secondsWritten = secondsWritten
            self.peaks = peaks
            self.rms = rms
            self.errors = errors
            self.captureReport = captureReport
        }

        /// Absolute difference in written duration between mic and system —
        /// the M1 acceptance metric (target < 0.05 s on a 30-min recording).
        public var driftSeconds: TimeInterval? {
            guard
                let mic = secondsWritten[.microphone],
                let system = secondsWritten[.system]
            else { return nil }
            return abs(mic - system)
        }
    }

    private struct OwnedSource: Sendable {
        let id = UUID()
        let source: any AudioCaptureSource
    }

    private let outputDirectory: URL
    private let writerFactory: @Sendable (URL, Double) throws -> any CaptureChunkWriting
    private var sources: [AudioChannel: OwnedSource] = [:]
    private var writers: [AudioChannel: any CaptureChunkWriting] = [:]
    private var consumers: [AudioChannel: Task<Void, Never>] = [:]
    private var peaks: [AudioChannel: Float] = [:]
    private var rms: [AudioChannel: Float] = [:]
    private var errors: [AudioChannel: String] = [:]
    private var startedChannels: Set<AudioChannel> = []
    private var reportingSources: [AudioChannel: any CaptureReportingSource] = [:]
    private enum Lifecycle {
        case idle
        case starting
        case recording
        case stopping
    }

    private var failures: [AudioChannel: CaptureFailure] = [:]
    private let systemLiveness: SystemCaptureLivenessMonitor
    private var lifecycle: Lifecycle = .idle
    public var isRecording: Bool { lifecycle == .recording }

    public init(outputDirectory: URL) {
        self.outputDirectory = outputDirectory
        writerFactory = { url, sampleRate in
            try CaptureFileWriter(url: url, sampleRate: sampleRate)
        }
        systemLiveness = SystemCaptureLivenessMonitor()
    }

    init(
        outputDirectory: URL,
        livenessConfiguration: SystemCaptureLivenessPolicy.Configuration = .init(),
        monotonicNow: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        writerFactory: @escaping @Sendable (URL, Double) throws -> any CaptureChunkWriting = { url, sampleRate in
            try CaptureFileWriter(url: url, sampleRate: sampleRate)
        }
    ) {
        self.outputDirectory = outputDirectory
        self.writerFactory = writerFactory
        systemLiveness = SystemCaptureLivenessMonitor(
            configuration: livenessConfiguration,
            monotonicNow: monotonicNow)
    }

    /// Starts every source and streams its chunks into its own CAF file.
    /// Writers are created lazily on the first chunk, at the source's real
    /// sample rate.
    ///
    /// `onChunk` observes every chunk *after* it is persisted — the seam
    /// where live transcription hangs off the recording pipeline without
    /// the writer ever waiting on it. `onLevel` receives compact signal
    /// evidence computed by the same pass that updates final media health, so
    /// optional presentation never scans the PCM buffer again.
    public func start(
        sources newSources: [any AudioCaptureSource],
        onChunk: (@Sendable (AudioChunk) -> Void)? = nil,
        onLevel: (@Sendable (PersistedAudioLevel) -> Void)? = nil,
        onHealthEvent: (@Sendable (RecordingCaptureHealthEvent) -> Void)? = nil
    ) async throws {
        guard lifecycle == .idle else { return }
        lifecycle = .starting
        do {
            try FileManager.default.createDirectory(
                at: outputDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            // `attributes` only applies to a folder this call creates.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: outputDirectory.path)

            let sessionClock = HostClock(anchorHostTime: mach_absolute_time())
            for source in newSources {
                let channel = source.channel
                let stagingURL = outputDirectory.appendingPathComponent(
                    AudioCapturePath.stagingFilename(for: channel))
                if let clockAware = source as? any SessionClockAwareAudioCaptureSource {
                    clockAware.bindSessionClock(sessionClock)
                }
                if let reporting = source as? any CaptureReportingSource {
                    reporting.setCaptureFailureHandler { onHealthEvent?(.streamFailed(channel: channel)) }
                    reportingSources[channel] = reporting
                }
                let stream = try await source.start()
                startedChannels.insert(channel)
                let owned = OwnedSource(source: source)
                sources[channel] = owned
                consumers[channel] = makeConsumer(
                    stream: stream,
                    stagingURL: stagingURL,
                    source: owned,
                    onChunk: onChunk,
                    onLevel: onLevel,
                    onHealthEvent: onHealthEvent)
            }
            systemLiveness.markStarted(channels: startedChannels)
        } catch {
            // Startup is all-or-nothing: release already-live sources before throwing.
            _ = await stopSession(allowFromStarting: true)
            throw error
        }
        lifecycle = .recording
    }

    private func makeConsumer(
        stream: AsyncThrowingStream<AudioChunk, Error>,
        stagingURL: URL,
        source: OwnedSource,
        onChunk: (@Sendable (AudioChunk) -> Void)?,
        onLevel: (@Sendable (PersistedAudioLevel) -> Void)?,
        onHealthEvent: (@Sendable (RecordingCaptureHealthEvent) -> Void)?
    ) -> Task<Void, Never> {
        let livenessMonitor = systemLiveness
        let channel = source.source.channel
        let makeWriter = writerFactory
        return Task { [weak self] in
            var writer: (any CaptureChunkWriting)?
            var peak: Float = 0
            var sumSquares = 0.0
            var sampleCount: Int64 = 0
            var writing = false
            do {
                for try await chunk in stream {
                    writing = true
                    if writer == nil {
                        let created = try makeWriter(stagingURL, chunk.sampleRate)
                        writer = created
                        await self?.register(writer: created, for: channel)
                    }
                    try writer?.append(chunk.samples)
                    writing = false
                    let signal = PersistedChunkSignal.measure(chunk.samples)
                    peak = max(peak, signal.peak)
                    sumSquares += signal.sumSquares
                    sampleCount += Int64(chunk.samples.count)
                    let signals = livenessMonitor.observe(channel: chunk.channel)
                    if !signals.isEmpty {
                        let events = await self?.handleLiveness(signals) ?? []
                        for event in events { onHealthEvent?(event) }
                    }
                    onChunk?(chunk)
                    onLevel?(PersistedAudioLevel(
                        channel: chunk.channel,
                        peak: signal.peak,
                        rms: signal.rms,
                        timestamp: chunk.timestamp,
                        duration: chunk.duration))
                }
                try Task.checkCancellation()
                await self?.report(
                    peak: peak,
                    rms: PersistedChunkSignal.rms(
                        sumSquares: sumSquares, sampleCount: sampleCount),
                    error: nil,
                    for: channel)
            } catch {
                // A failed channel ends its own file; the session keeps the
                // other channels alive.
                await self?.handleConsumerFailure(
                    error: error,
                    writing: writing,
                    peak: peak,
                    rms: PersistedChunkSignal.rms(
                        sumSquares: sumSquares, sampleCount: sampleCount),
                    source: source,
                    onHealthEvent: onHealthEvent)
            }
        }
    }

    private func handleConsumerFailure(
        error: Error,
        writing: Bool,
        peak: Float,
        rms: Float,
        source: OwnedSource,
        onHealthEvent: (@Sendable (RecordingCaptureHealthEvent) -> Void)?
    ) async {
        let channel = source.source.channel
        report(
            peak: peak,
            rms: rms,
            error: String(describing: error),
            for: channel)
        let isDiskFull = writing && DiskSpaceErrorClassifier.isOutOfSpace(error)
        let failure: CaptureFailure = if isDiskFull {
            .diskFull
        } else if writing {
            .writerFailed
        } else {
            (error as? CaptureDeliveryFailure)?.cause
                ?? (error is CancellationError ? .cancelled : .sourceFailed)
        }
        recordFailure(failure, for: channel)
        if isDiskFull {
            writers[channel]?.close()
            onHealthEvent?(.diskFull(channel: channel))
        } else if (source.source as? any CaptureReportingSource)?.captureReport.failure == nil {
            onHealthEvent?(.streamFailed(channel: channel))
        }
        // Retire the failed producer off its realtime callback. A
        // completed consumer must not leave hardware/queued PCM alive
        // until the user eventually stops an otherwise healthy peer.
        await retireFailedSource(channel: channel, ownerID: source.id)
    }

    private func recordFailure(_ failure: CaptureFailure, for channel: AudioChannel) {
        failures[channel] = failure
    }

    private func retireFailedSource(channel: AudioChannel, ownerID: UUID) async {
        systemLiveness.retire(channel: channel)
        guard let owned = sources[channel], owned.id == ownerID else { return }
        sources.removeValue(forKey: channel)
        await owned.source.stop()
    }

    /// Stops all sources, drains pending chunks, and reports what was written.
    public func stop() async -> Summary {
        await stopSession(allowFromStarting: false)
    }

    private struct StoppedSessionSnapshot {
        let frames: [AudioChannel: Int64]
        let seconds: [AudioChannel: TimeInterval]
        let stagingURLs: [AudioChannel: URL]
        let peaks: [AudioChannel: Float]
        let rms: [AudioChannel: Float]
        let errors: [AudioChannel: String]
        let failures: [AudioChannel: CaptureFailure]
        let startedChannels: Set<AudioChannel>
        let reportingSources: [AudioChannel: any CaptureReportingSource]
    }

    private func takeStoppedSessionSnapshot() -> StoppedSessionSnapshot {
        var frames: [AudioChannel: Int64] = [:]
        var seconds: [AudioChannel: TimeInterval] = [:]
        for (channel, writer) in writers {
            frames[channel] = Int64(writer.framesWritten)
            seconds[channel] = writer.secondsWritten
        }
        let snapshot = StoppedSessionSnapshot(
            frames: frames,
            seconds: seconds,
            stagingURLs: writers.mapValues(\.url),
            peaks: peaks,
            rms: rms,
            errors: errors,
            failures: failures,
            startedChannels: startedChannels,
            reportingSources: reportingSources)
        sources.removeAll()
        for writer in writers.values { writer.close() }
        writers.removeAll()
        consumers.removeAll()
        peaks.removeAll()
        rms.removeAll()
        errors.removeAll()
        failures.removeAll()
        startedChannels.removeAll()
        reportingSources.removeAll()
        systemLiveness.reset()
        return snapshot
    }

    private func stopSession(allowFromStarting: Bool) async -> Summary {
        guard lifecycle == .recording || (allowFromStarting && lifecycle == .starting) else {
            return Summary(
                files: [:],
                framesWritten: [:],
                secondsWritten: [:],
                peaks: [:],
                rms: [:],
                publishedFiles: [:],
                errors: [:],
                captureReport: nil)
        }
        lifecycle = .stopping
        defer { lifecycle = .idle }

        // Claim teardown before suspension so consumer failures cannot double-stop.
        let retiring = sources
        sources.removeAll()
        for owned in retiring.values {
            await owned.source.stop()
        }
        for consumer in consumers.values {
            await consumer.value
        }

        let snapshot = takeStoppedSessionSnapshot()
        let publication = await CapturePublicationWorker.publish(
            stagingURLs: snapshot.stagingURLs,
            outputDirectory: outputDirectory,
            peaks: snapshot.peaks,
            rms: snapshot.rms)
        var sessionErrors = snapshot.errors
        for (channel, error) in publication.errors {
            sessionErrors[channel] = sessionErrors[channel].map { "\($0); \(error)" } ?? error
        }
        let report = captureReport(
            frames: snapshot.frames,
            publicationErrors: Set(publication.errors.keys),
            startedChannels: snapshot.startedChannels,
            failures: snapshot.failures,
            reportingSources: snapshot.reportingSources)
        return Summary(
            files: publication.files,
            framesWritten: snapshot.frames,
            secondsWritten: snapshot.seconds,
            peaks: snapshot.peaks,
            rms: snapshot.rms,
            publishedFiles: publication.publishedFiles,
            errors: sessionErrors,
            captureReport: report)
    }

    private func captureReport(
        frames: [AudioChannel: Int64],
        publicationErrors: Set<AudioChannel>,
        startedChannels: Set<AudioChannel>,
        failures: [AudioChannel: CaptureFailure],
        reportingSources: [AudioChannel: any CaptureReportingSource]
    ) -> CaptureReport? {
        let channelReports = startedChannels.map { channel in
            let producer = reportingSources[channel]?.captureReport
            let failure: CaptureFailure? = failures[channel] == .diskFull
                ? .diskFull
                : (producer?.failure ?? failures[channel])
            let raw = CaptureChannelReport(
                channel: channel, acceptedFrames: producer?.acceptedFrames,
                paddingFrames: producer?.paddingFrames, rejectedFrames: producer?.rejectedFrames,
                writtenFrames: failures[channel] == .writerFailed ? nil : frames[channel] ?? 0,
                failure: failure,
                publicationFailed: publicationErrors.contains(channel),
                addedProcessIDs: producer?.addedProcessIDs,
                sampleRate: producer?.sampleRate,
                alignmentPaddingFrames: producer?.alignmentPaddingFrames,
                discontinuities: producer?.discontinuities,
                discontinuitiesTruncated: producer?.discontinuitiesTruncated)
            return raw.hasValidDiagnostics ? raw : raw.sanitizingInvalidDiagnostics()
        }
        // Reports are constructed from checked native counts, not dependency text.
        do {
            return channelReports.isEmpty ? nil : try CaptureReport(channels: channelReports)
        } catch {
            return CaptureReport.unverified(channels: startedChannels)
        }
    }

    private func handleLiveness(
        _ signals: [SystemCaptureLivenessPolicy.Signal]
    ) async -> [RecordingCaptureHealthEvent] {
        var events: [RecordingCaptureHealthEvent] = []
        for signal in signals {
            switch signal {
            case .stalled(let channel, let secondsWithoutFrames):
                events.append(.stalled(
                    channel: channel,
                    secondsWithoutFrames: secondsWithoutFrames))
            case .neverStarted(let channel, let secondsWaiting):
                events.append(.neverStarted(
                    channel: channel,
                    secondsWaiting: secondsWaiting))
            case .recoveryDue(let channel, let attempt, let secondsWithoutFrames):
                guard let source = sources[channel]?.source as? any RecoverableAudioCaptureSource else {
                    continue
                }
                await source.requestRecovery()
                events.append(.recoveryRequested(
                    channel: channel,
                    attempt: attempt,
                    secondsWithoutFrames: secondsWithoutFrames))
            case .recovered(let channel, let outageSeconds):
                events.append(.recovered(channel: channel, outageSeconds: outageSeconds))
            }
        }
        return events
    }

    private func register(writer: any CaptureChunkWriting, for channel: AudioChannel) {
        writers[channel] = writer
    }

    private func report(
        peak: Float,
        rms: Float,
        error: String?,
        for channel: AudioChannel
    ) {
        peaks[channel] = peak
        self.rms[channel] = rms
        if let error { errors[channel] = error }
    }
}

private struct PersistedChunkSignal {
    let peak: Float
    let sumSquares: Double
    let rms: Float

    /// Signal evidence describes only bytes accepted by the writer. Clamp to
    /// signed PCM because file conversion clips out-of-range Float32 input.
    static func measure(_ samples: [Float]) -> PersistedChunkSignal {
        var peak: Float = 0
        var sumSquares = 0.0
        for sample in samples {
            let magnitude = min(abs(sample), 1)
            peak = max(peak, magnitude)
            sumSquares += Double(magnitude) * Double(magnitude)
        }
        return PersistedChunkSignal(
            peak: peak,
            sumSquares: sumSquares,
            rms: rms(sumSquares: sumSquares, sampleCount: Int64(samples.count)))
    }

    static func rms(sumSquares: Double, sampleCount: Int64) -> Float {
        guard sampleCount > 0 else { return 0 }
        return Float((sumSquares / Double(sampleCount)).squareRoot())
    }
}

private struct CapturePublicationBatch: Sendable {
    var files: [AudioChannel: URL] = [:]
    var publishedFiles: [AudioChannel: PublishedCaptureFile] = [:]
    var errors: [AudioChannel: String] = [:]
}

private enum CapturePublicationWorker {
    private static let queue = DispatchQueue(
        label: "app.portavoz.capture-publication",
        qos: .utility)

    static func publish(
        stagingURLs: [AudioChannel: URL],
        outputDirectory: URL,
        peaks: [AudioChannel: Float],
        rms: [AudioChannel: Float]
    ) async -> CapturePublicationBatch {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: publishSynchronously(
                    stagingURLs: stagingURLs,
                    outputDirectory: outputDirectory,
                    peaks: peaks,
                    rms: rms))
            }
        }
    }

    private static func publishSynchronously(
        stagingURLs: [AudioChannel: URL],
        outputDirectory: URL,
        peaks: [AudioChannel: Float],
        rms: [AudioChannel: Float]
    ) -> CapturePublicationBatch {
        var batch = CapturePublicationBatch()
        for (channel, stagingURL) in stagingURLs {
            let finalURL = outputDirectory.appendingPathComponent(
                AudioCapturePath.publishedFilename(for: channel))
            do {
                let result = try CaptureFilePublisher.publish(
                    stagingURL: stagingURL,
                    finalURL: finalURL,
                    peak: peaks[channel] ?? 0,
                    rms: rms[channel] ?? 0)
                batch.files[channel] = result.url
                batch.publishedFiles[channel] = result
            } catch {
                batch.errors[channel] = String(describing: error)
            }
        }
        return batch
    }
}
