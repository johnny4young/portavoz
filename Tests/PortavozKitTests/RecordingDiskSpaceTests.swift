import AVFAudio
@testable import AudioCaptureKit
import Foundation
import PortavozCore
import XCTest

final class RecordingDiskSpaceTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-disk-full-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testClassifierDetectsOutOfSpaceErrorsIncludingUnderlyingChain() {
        let enospc = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let edquot = NSError(domain: NSPOSIXErrorDomain, code: Int(EDQUOT))
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        let avfDiskFull = NSError(domain: "com.apple.coreaudio.avfaudio", code: -34)
        let osStatusDiskFull = NSError(domain: NSOSStatusErrorDomain, code: -1429)
        let wrapped = NSError(
            domain: "AudioCapture", code: 1, userInfo: [NSUnderlyingErrorKey: enospc])
        let unrelated = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))

        XCTAssertTrue(DiskSpaceErrorClassifier.isOutOfSpace(enospc))
        XCTAssertTrue(DiskSpaceErrorClassifier.isOutOfSpace(edquot))
        XCTAssertTrue(DiskSpaceErrorClassifier.isOutOfSpace(cocoa))
        XCTAssertTrue(DiskSpaceErrorClassifier.isOutOfSpace(avfDiskFull))
        XCTAssertTrue(DiskSpaceErrorClassifier.isOutOfSpace(osStatusDiskFull))
        XCTAssertTrue(DiskSpaceErrorClassifier.isOutOfSpace(wrapped))
        XCTAssertFalse(DiskSpaceErrorClassifier.isOutOfSpace(unrelated))
    }

    func testDiskSpacePolicyThresholdsMatchAudioBitrate() {
        // 48 kHz * 2 bytes * 2 channels * 1800 s = 345_600_000 bytes (30 min).
        let thirtyMin = RecordingDiskSpacePolicy.estimatedBytes(
            durationSeconds: 30 * 60, sampleRate: 48_000, channelCount: 2)
        XCTAssertEqual(thirtyMin, 345_600_000)
        XCTAssertTrue(RecordingDiskSpacePolicy.isLowAtStart(availableBytes: thirtyMin - 1))
        XCTAssertFalse(RecordingDiskSpacePolicy.isLowAtStart(availableBytes: thirtyMin))

        let fiveMin = RecordingDiskSpacePolicy.estimatedBytes(
            durationSeconds: 5 * 60, sampleRate: 48_000, channelCount: 2)
        XCTAssertTrue(RecordingDiskSpacePolicy.isLowDuringRecording(availableBytes: fiveMin - 1))
        XCTAssertFalse(RecordingDiskSpacePolicy.isLowDuringRecording(availableBytes: fiveMin))
    }

    func testRecordingSessionClassifiesENOSPCAsDiskFullAndKeepsWrittenFrames() async throws {
        let events = HealthEventCollector()
        let failingWriterFactory: @Sendable (URL, Double) throws -> any CaptureChunkWriting = { url, sampleRate in
            let realWriter = try CaptureFileWriter(url: url, sampleRate: sampleRate)
            return OutOfSpaceAfterFirstAppendWriter(wrapping: realWriter)
        }
        let session = RecordingSession(
            outputDirectory: directory,
            writerFactory: failingWriterFactory)
        let source = BurstAudioSource(channel: .microphone, chunks: [
            AudioChunk(
                channel: .microphone,
                samples: Array(repeating: 0.25, count: 480),
                sampleRate: 48_000,
                timestamp: 0),
            AudioChunk(
                channel: .microphone,
                samples: Array(repeating: 0.25, count: 480),
                sampleRate: 48_000,
                timestamp: 0.01),
        ])

        try await session.start(
            sources: [source],
            onHealthEvent: { event in events.record(event) })
        try await Task.sleep(for: .milliseconds(150))
        let summary = await session.stop()

        let micReport = summary.captureReport?.channels.first { $0.channel == .microphone }
        XCTAssertEqual(micReport?.failure, .diskFull)
        XCTAssertEqual(summary.framesWritten[.microphone], 480)
        XCTAssertTrue(events.snapshot().contains(.diskFull(channel: .microphone)))
        XCTAssertFalse(events.snapshot().contains(.streamFailed(channel: .microphone)))
    }
}

private final class OutOfSpaceAfterFirstAppendWriter: CaptureChunkWriting, @unchecked Sendable {
    private let wrapped: CaptureFileWriter
    private var appends = 0

    init(wrapping wrapped: CaptureFileWriter) {
        self.wrapped = wrapped
    }

    var url: URL { wrapped.url }
    var framesWritten: AVAudioFramePosition { wrapped.framesWritten }
    var secondsWritten: TimeInterval { wrapped.secondsWritten }

    func append(_ samples: [Float]) throws {
        appends += 1
        if appends >= 2 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        }
        try wrapped.append(samples)
    }

    func close() {
        wrapped.close()
    }
}

private final class HealthEventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [RecordingCaptureHealthEvent] = []

    func record(_ event: RecordingCaptureHealthEvent) {
        lock.withLock { items.append(event) }
    }

    func snapshot() -> [RecordingCaptureHealthEvent] {
        lock.withLock { items }
    }
}

private final class BurstAudioSource: AudioCaptureSource, @unchecked Sendable {
    let channel: AudioChannel
    private let chunks: [AudioChunk]

    init(channel: AudioChannel, chunks: [AudioChunk]) {
        self.channel = channel
        self.chunks = chunks
    }

    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let emitted = chunks
        return AsyncThrowingStream { continuation in
            for chunk in emitted {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
    }

    func stop() async {}
}
