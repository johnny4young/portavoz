import FluidAudio
import Foundation
import ModelStoreKit
import PortavozCore

// A type named `FluidAudio` inside the module shadows module
// qualification; the scoped import wins name resolution for `Speaker`
// in this file (our domain Speaker is not used here).
///
/// Core ML weights are process-reusable, while `DiarizerManager` speaker
/// state is not. This runtime retains only the verified model pair and creates
/// one fresh diarizer session for every meeting or extraction operation.
public struct PyannoteDiarizationRuntime: Sendable {
    private let models: DiarizerModels
    private let installationLease: ModelStore.ModelLease?

    public static func load(
        fromVerifiedDirectory directory: URL
    ) throws -> PyannoteDiarizationRuntime {
        try load(directory: directory, installationLease: nil)
    }

    private static func load(
        directory: URL,
        installationLease: ModelStore.ModelLease?
    ) throws -> PyannoteDiarizationRuntime {
        PyannoteDiarizationRuntime(
            models: try DiarizerModels.load(
                localSegmentationModel: directory.appendingPathComponent(
                    "pyannote_segmentation.mlmodelc"),
                localEmbeddingModel: directory.appendingPathComponent(
                    "wespeaker_v2.mlmodelc")),
            installationLease: installationLease)
    }

    public static func loadRecommended(
        store: ModelStore,
        progress: (@Sendable (ModelStore.DownloadProgress) -> Void)? = nil
    ) async throws -> PyannoteDiarizationRuntime {
        _ = try await store.ensureAvailable(
            ModelCatalog.speakerDiarization,
            progress: progress)
        let lease = try await store.lease(ModelCatalog.speakerDiarization)
        return try load(directory: lease.directory, installationLease: lease)
    }

    public func makeDiarizer(
        clusteringThreshold: Float = PyannoteDiarizer.defaultClusteringThreshold,
        voiceprint: Voiceprint? = nil
    ) -> PyannoteDiarizer {
        let sessionModels = models
        return PyannoteDiarizer(
            models: sessionModels,
            clusteringThreshold: clusteringThreshold,
            voiceprint: voiceprint,
            installationLease: installationLease)
    }
}

public actor PyannoteDiarizer: Diarizer {
    /// Streaming window fed to the model. Matches FluidAudio's internal
    /// chunk duration; speaker continuity across windows comes from the
    /// shared `SpeakerManager`, not from window overlap.
    static let windowSeconds: TimeInterval = 10
    static let modelSampleRate = 16_000
    /// How far a chunk's session timestamp may sit from where the held buffer
    /// ends before the two are treated as non-contiguous. Wide enough for
    /// resampling rounding, far under the half-second silence the capture layer
    /// pads a real output-switch gap with.
    static let continuityTolerance: TimeInterval = 0.25

    /// FluidAudio's `.default` (0.7) multiplies out to a 0.84 cosine-
    /// distance assignment threshold (`speakerThreshold = clustering ×
    /// 1.2`) — permissive enough that it merged the two speakers of
    /// pyannote's AMI reference sample into one, and 0.55 still did.
    /// 0.45 (→ 0.54 assignment) reproduces the AMI reference RTTM almost
    /// exactly and separates two-voice TTS fixtures correctly (calibrated
    /// 2026-07-07). Revisit with the M3 acceptance meeting (real 4 people,
    /// DER < 15%): if it over-splits there, the knob is per-call.
    public static let defaultClusteringThreshold: Float = 0.45

    private let manager: DiarizerManager
    private let converter = AudioConverter()
    private let installationLease: ModelStore.ModelLease?

    /// The reserved speaker id an enrolled voiceprint matches to; its
    /// turns come out labeled "Me" (isMe in attribution). This is what
    /// identifies the user in the system/room channel — hybrid meetings
    /// where their voice arrives through a room mic, not their own.
    static let enrolledSpeakerID = "me"
    public static let enrolledLabel = "Me"

    /// Loads from a directory the `ModelStore` verified. Uses FluidAudio's
    /// explicit-paths loader, which never falls back to downloading.
    public static func load(
        fromVerifiedDirectory directory: URL,
        clusteringThreshold: Float = defaultClusteringThreshold,
        voiceprint: Voiceprint? = nil
    ) throws -> PyannoteDiarizer {
        try PyannoteDiarizationRuntime.load(
            fromVerifiedDirectory: directory
        ).makeDiarizer(
            clusteringThreshold: clusteringThreshold,
            voiceprint: voiceprint)
    }

    /// Ensures the catalog model is downloaded + verified, then loads it
    /// while holding a shared-store deletion lease for the session's lifetime.
    public static func loadRecommended(
        store: ModelStore,
        clusteringThreshold: Float = defaultClusteringThreshold,
        voiceprint: Voiceprint? = nil,
        progress: (@Sendable (ModelStore.DownloadProgress) -> Void)? = nil
    ) async throws -> PyannoteDiarizer {
        try await PyannoteDiarizationRuntime.loadRecommended(
            store: store,
            progress: progress
        ).makeDiarizer(
            clusteringThreshold: clusteringThreshold,
            voiceprint: voiceprint)
    }

    init(
        models: consuming DiarizerModels,
        clusteringThreshold: Float = defaultClusteringThreshold,
        voiceprint: Voiceprint? = nil,
        installationLease: ModelStore.ModelLease? = nil
    ) {
        var config = DiarizerConfig.default
        config.clusteringThreshold = clusteringThreshold
        let manager = DiarizerManager(config: config)
        manager.initialize(models: models)
        if let voiceprint {
            manager.initializeKnownSpeakers([
                Speaker(
                    id: Self.enrolledSpeakerID,
                    name: Self.enrolledLabel,
                    currentEmbedding: voiceprint.embedding,
                    isPermanent: true)
            ])
        }
        self.manager = manager
        self.installationLease = installationLease
    }

    // MARK: - Enrollment

    /// Builds a `Voiceprint` from a recording of the user speaking alone
    /// (≥ 5 s recommended). The embedding is all that leaves this call —
    /// the audio itself is the caller's to discard.
    public func extractVoiceprint(fromFile url: URL) throws -> Voiceprint {
        let samples = try converter.resampleAudioFile(url)
        return Voiceprint(embedding: try manager.extractSpeakerEmbedding(from: samples))
    }

    /// Same, from live-captured samples (the in-app enrollment path).
    public func extractVoiceprint(fromSamples samples: [Float], sampleRate: Double) throws -> Voiceprint {
        let resampled =
            sampleRate == Double(Self.modelSampleRate)
            ? samples
            : try converter.resample(samples, from: sampleRate)
        return Voiceprint(embedding: try manager.extractSpeakerEmbedding(from: resampled))
    }

    /// One voiceprint per speaker from their speech ranges in a meeting's
    /// audio (the cross-meeting name-suggestion path). Seeks directly to the
    /// longest ranges per speaker up to `maximumSeconds` so multi-hour files
    /// never decode fully into RAM. Only embeddings leave this call.
    public func extractVoiceprints(
        fromFile url: URL,
        rangesBySpeaker: [String: [ClosedRange<TimeInterval>]],
        minimumSeconds: TimeInterval = 5,
        maximumSeconds: TimeInterval = 20
    ) throws -> [String: Voiceprint] {
        let minimumSamples = Int(minimumSeconds * Double(Self.modelSampleRate))
        var result: [String: Voiceprint] = [:]
        for (label, ranges) in rangesBySpeaker {
            let gathered = try StreamingAudioFileReader.extractMonoRanges(
                url: url,
                ranges: ranges,
                targetSampleRate: Self.modelSampleRate,
                maximumSeconds: maximumSeconds)
            guard gathered.count >= minimumSamples else { continue }
            result[label] = Voiceprint(
                embedding: try manager.extractSpeakerEmbedding(from: gathered))
        }
        return result
    }

    // MARK: - Diarizer

    nonisolated public func diarize(
        _ audio: AsyncStream<AudioChunk>
    ) -> AsyncThrowingStream<SpeakerTurn, Error> {
        AsyncThrowingStream { continuation in
            let job = Task {
                do {
                    var cutter = DiarizationWindowCutter()
                    for await chunk in audio {
                        try Task.checkCancellation()
                        let resampled = try await self.resample(chunk)
                        for window in cutter.accept(
                            resampled,
                            at: chunk.timestamp,
                            sourceDuration: chunk.duration) {
                            for turn in try await self.processWindow(
                                window.samples, at: window.start) {
                                continuation.yield(turn)
                            }
                        }
                    }
                    if let tail = cutter.flush() {
                        for turn in try await self.processWindow(
                            tail.samples, at: tail.start) {
                            continuation.yield(turn)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in job.cancel() }
        }
    }

    /// Batch: streams 10 s mono 16 kHz windows from disk into the session's
    /// shared `SpeakerManager`, matching FluidAudio's internal 10 s chunk size
    /// while keeping PCM memory bounded to one window on multi-hour recordings.
    public func diarizeFile(at url: URL) throws -> [SpeakerTurn] {
        var turns: [SpeakerTurn] = []
        let duration = try Self.streamFileWindows(at: url) { window, offset in
            let result = try manager.performCompleteDiarization(
                window,
                sampleRate: Self.modelSampleRate,
                atTime: offset)
            turns.append(contentsOf: result.segments.map(Self.turn(from:)))
        }
        return Self.renumberedByFirstAppearance(
            Self.mergeMicroClusters(
                Self.sanitizeTurns(turns, audioDuration: duration)))
    }

    /// Inference here is synchronous, so a multi-hour file stops at the next
    /// window boundary once its task is cancelled instead of running to the end.
    static func streamFileWindows(
        at url: URL,
        onWindow: (_ samples: [Float], _ offset: TimeInterval) throws -> Void
    ) throws -> TimeInterval {
        try StreamingAudioFileReader.streamMonoWindows(
            url: url,
            targetSampleRate: modelSampleRate,
            windowSeconds: windowSeconds
        ) { window, offset in
            try Task.checkCancellation()
            try onWindow(window, offset)
        }
    }

    /// Cluster ids are creation order across every window, so survivors of
    /// the merges above read "S4, S11, S2". People are numbered S1, S2, …
    /// in the order they first speak; "Me" keeps its label.
    static func renumberedByFirstAppearance(_ turns: [SpeakerTurn]) -> [SpeakerTurn] {
        var labels: [String: String] = [:]
        for turn in turns.sorted(by: {
            if $0.startTime != $1.startTime { return $0.startTime < $1.startTime }
            if $0.endTime != $1.endTime { return $0.endTime < $1.endTime }
            return $0.voiceLabel < $1.voiceLabel
        })
        where turn.voiceLabel != enrolledLabel && labels[turn.voiceLabel] == nil {
            labels[turn.voiceLabel] = "S\(labels.count + 1)"
        }
        return turns.map { turn in
            guard let label = labels[turn.voiceLabel] else { return turn }
            return SpeakerTurn(
                voiceLabel: label,
                startTime: turn.startTime,
                endTime: turn.endTime,
                confidence: turn.confidence)
        }
    }

    /// Drops phantom speakers born in the last, zero-padded window: the
    /// padding dilutes that window's embedding, which routinely spawns a
    /// brand-new low-quality label for a voice that already has one
    /// (observed on every TTS fixture as a trailing "S3", q ≈ 0.2). A
    /// label is phantom only when ALL its turns start inside the final
    /// window AND its best quality stays low — a real latecomer with a
    /// clear voice survives, and "Me" (voiceprint) is never touched.
    /// Their audio becomes unattributed, which is the honest state.
    static func sanitizeTurns(
        _ turns: [SpeakerTurn],
        audioDuration: TimeInterval,
        qualityFloor: Double = 0.35
    ) -> [SpeakerTurn] {
        let tailStart = max(0, audioDuration - windowSeconds)
        let byLabel = Dictionary(grouping: turns, by: \.voiceLabel)
        let phantoms = byLabel.filter { label, turns in
            label != enrolledLabel
                && turns.allSatisfy { $0.startTime >= tailStart }
                && (turns.compactMap(\.confidence).max() ?? 0) < qualityFloor
        }.keys
        guard !phantoms.isEmpty else { return turns }
        return turns.filter { !phantoms.contains($0.voiceLabel) }
    }

    /// Real remote meetings fragment: per-participant codecs and mics push
    /// within-speaker embedding variance just past the assignment threshold,
    /// spawning micro-clusters (observed: 11 labels where ~4 people spoke,
    /// 6 of them carrying 3–28 s of a 1119 s meeting). The threshold itself
    /// can't move — 0.05 higher already merges AMI's two real speakers — so
    /// tiny labels get re-assigned instead: every turn of a label whose
    /// total speech stays under `minSpeechSeconds` moves to the temporally
    /// nearest turn of a major label. "Me" is identity (voiceprint-verified),
    /// so it is never merged away and never absorbs anyone; with no major
    /// label to inherit the turns, they stay as they are — a short meeting
    /// of short speakers is not fragmentation.
    static func mergeMicroClusters(
        _ turns: [SpeakerTurn],
        minSpeechSeconds: TimeInterval = 15
    ) -> [SpeakerTurn] {
        func totalSpeech(_ turns: [SpeakerTurn]) -> TimeInterval {
            turns.reduce(0) { $0 + ($1.endTime - $1.startTime) }
        }
        let byLabel = Dictionary(grouping: turns, by: \.voiceLabel)
        let protected = Set(
            byLabel.filter {
                $0.key == enrolledLabel || totalSpeech($0.value) >= minSpeechSeconds
            }.keys)
        guard protected.count < byLabel.count else { return turns }
        let targets = turns.filter {
            protected.contains($0.voiceLabel) && $0.voiceLabel != enrolledLabel
        }
        guard !targets.isEmpty else { return turns }

        return turns.map { turn in
            guard !protected.contains(turn.voiceLabel) else { return turn }
            let middle = (turn.startTime + turn.endTime) / 2
            guard
                let nearest = targets.min(by: {
                    Self.distance(from: middle, to: $0) < Self.distance(from: middle, to: $1)
                })
            else { return turn }
            return SpeakerTurn(
                voiceLabel: nearest.voiceLabel,
                startTime: turn.startTime,
                endTime: turn.endTime,
                confidence: turn.confidence
            )
        }
    }

    private static func distance(from point: TimeInterval, to turn: SpeakerTurn) -> TimeInterval {
        if point < turn.startTime { return turn.startTime - point }
        if point > turn.endTime { return point - turn.endTime }
        return 0
    }

    // MARK: - Internals

    private func resample(_ chunk: AudioChunk) throws -> [Float] {
        guard chunk.sampleRate != Double(Self.modelSampleRate) else { return chunk.samples }
        return try converter.resample(chunk.samples, from: chunk.sampleRate)
    }

    private func processWindow(_ samples: [Float], at offset: TimeInterval) throws -> [SpeakerTurn] {
        let result = try manager.performCompleteDiarization(
            samples, sampleRate: Self.modelSampleRate, atTime: offset)
        return result.segments.map(Self.turn(from:))
    }

    /// FluidAudio labels speakers "1", "2", … — our domain labels are
    /// "S1", "S2", … The enrolled voiceprint's reserved id maps to "Me".
    static func turn(from segment: TimedSpeakerSegment) -> SpeakerTurn {
        SpeakerTurn(
            voiceLabel: segment.speakerId == enrolledSpeakerID
                ? enrolledLabel : "S\(segment.speakerId)",
            startTime: TimeInterval(segment.startTimeSeconds),
            endTime: TimeInterval(segment.endTimeSeconds),
            confidence: Double(segment.qualityScore)
        )
    }
}
