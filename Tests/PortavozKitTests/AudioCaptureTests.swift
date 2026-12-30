import AVFAudio
import Foundation
import XCTest
@testable import AudioCaptureKit
@testable import PortavozCore

final class AudioInputFormatPolicyTests: XCTestCase {
    func testAcceptsOnlyFinitePositiveRateWithAtLeastOneChannel() {
        XCTAssertTrue(AudioInputFormatPolicy.isUsable(
            sampleRate: 48_000,
            channelCount: 1))
        XCTAssertFalse(AudioInputFormatPolicy.isUsable(
            sampleRate: 0,
            channelCount: 1))
        XCTAssertFalse(AudioInputFormatPolicy.isUsable(
            sampleRate: 48_000,
            channelCount: 0))
        XCTAssertFalse(AudioInputFormatPolicy.isUsable(
            sampleRate: -.infinity,
            channelCount: 1))
        XCTAssertFalse(AudioInputFormatPolicy.isUsable(
            sampleRate: .nan,
            channelCount: 1))
    }

    func testInputTapObservesEachDeliveredHardwareFormatWithoutRequestingOne() throws {
        let builtInFormat = try XCTUnwrap(AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 1))
        let bluetoothFormat = try XCTUnwrap(AVAudioFormat(
            standardFormatWithSampleRate: 24_000,
            channels: 1))

        XCTAssertNil(AudioInputTapPolicy.requestedFormat)
        XCTAssertEqual(
            AudioInputTapPolicy.sourceSampleRate(for: builtInFormat),
            48_000)
        XCTAssertEqual(
            AudioInputTapPolicy.sourceSampleRate(for: bluetoothFormat),
            24_000)
    }
}

final class AudioRouteTransitionGateTests: XCTestCase {
    func testOnlyNewestRequestMayMutateTheActiveGraph() throws {
        var gate = AudioRouteTransitionGate()
        gate.activate()

        let stale = try XCTUnwrap(gate.request())
        let newest = try XCTUnwrap(gate.request())

        XCTAssertFalse(gate.admits(stale))
        XCTAssertTrue(gate.admits(newest))
    }

    func testStopInvalidatesDelayedRouteWork() throws {
        var gate = AudioRouteTransitionGate()
        gate.activate()
        let ticket = try XCTUnwrap(gate.request())

        gate.deactivate()

        XCTAssertFalse(gate.admits(ticket))
        XCTAssertNil(gate.request())
    }

    func testNewCaptureGenerationRejectsPriorTickets() throws {
        var gate = AudioRouteTransitionGate()
        gate.activate()
        let priorCapture = try XCTUnwrap(gate.request())

        gate.deactivate()
        gate.activate()
        let currentCapture = try XCTUnwrap(gate.request())

        XCTAssertFalse(gate.admits(priorCapture))
        XCTAssertTrue(gate.admits(currentCapture))
    }

    func testRouteTransitionRetriesAreBoundedAndResetOnNewRequest() throws {
        var gate = AudioRouteTransitionGate()
        gate.activate()
        let first = try XCTUnwrap(gate.request())

        for _ in 0..<AudioRouteTransitionTiming.maxRetries {
            XCTAssertTrue(gate.recordRetry(for: first))
        }
        XCTAssertFalse(gate.recordRetry(for: first))

        let replacement = try XCTUnwrap(gate.request())
        XCTAssertFalse(gate.recordRetry(for: first))
        XCTAssertTrue(gate.recordRetry(for: replacement))
    }

    #if os(macOS)
    func testPerAppTapNeverSilentlyWidensToGlobalWhenTargetProcessesDisappear() throws {
        XCTAssertEqual(
            try ProcessTapSource.resolveTapScope(requestedProcessIDs: [], resolvedObjects: []),
            .global(excluding: []))
        XCTAssertEqual(
            try ProcessTapSource.resolveTapScope(
                requestedProcessIDs: [], resolvedObjects: [], excludedObjects: [9, 12]),
            .global(excluding: [9, 12]),
            "a global fallback keeps filtered chat apps out")
        XCTAssertEqual(
            try ProcessTapSource.resolveTapScope(
                requestedProcessIDs: [101], resolvedObjects: [7], excludedObjects: [9]),
            .processes([7]))
        XCTAssertEqual(
            try ProcessTapSource.resolveTapScope(requestedProcessIDs: [101], resolvedObjects: [7]),
            .processes([7]))
        XCTAssertThrowsError(
            try ProcessTapSource.resolveTapScope(requestedProcessIDs: [101], resolvedObjects: [])
        ) { error in
            guard case AudioCaptureError.targetProcessesUnavailable = error else {
                return XCTFail("expected targetProcessesUnavailable, got \(error)")
            }
        }
    }
    #endif
}

final class CaptureFileWriterTests: XCTestCase {
    func testWritesMono16BitCAFReadableByAVAudioFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.partial.caf")

        var framesWritten: AVAudioFramePosition = 0
        var secondsWritten: TimeInterval = 0
        try autoreleasepool {
            let writer = try CaptureFileWriter(url: url, sampleRate: 48_000)
            try writer.append([Float](repeating: 0.25, count: 4_800))
            try writer.append([Float](repeating: -0.25, count: 2_400))
            try writer.append([Float](repeating: 0.125, count: 7_200))
            framesWritten = writer.framesWritten
            secondsWritten = writer.secondsWritten
        }

        XCTAssertEqual(framesWritten, 14_400)
        XCTAssertEqual(secondsWritten, 0.3, accuracy: 0.0001)

        let read = try AVAudioFile(forReading: url)
        XCTAssertEqual(read.length, 14_400)
        XCTAssertEqual(read.fileFormat.channelCount, 1)
        XCTAssertEqual(read.fileFormat.sampleRate, 48_000)
    }

    func testEmptyAppendIsANoOp() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = try CaptureFileWriter(url: url, sampleRate: 48_000)
        try writer.append([])
        XCTAssertEqual(writer.framesWritten, 0)
    }

    func testExplicitCloseIsIdempotentAndRejectsLaterPCM() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try CaptureFileWriter(url: url, sampleRate: 48_000)
        try writer.append([0.25])

        writer.close()
        writer.close()

        XCTAssertThrowsError(try writer.append([0.25])) { error in
            guard case AudioCaptureError.captureWriterClosed = error else {
                return XCTFail("wrong error: \(error)")
            }
        }
        XCTAssertEqual(writer.framesWritten, 1)
        XCTAssertEqual(writer.secondsWritten, 1.0 / 48_000, accuracy: 0.000_001)
    }
}

final class RecordingSummaryTests: XCTestCase {
    func testFailedProducerRetiresBeforeGlobalStopAndPreservesBothFilesAndHealthyPeer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let microphone = FakeCaptureSource(channel: .microphone)
        let system = FakeCaptureSource(channel: .system)
        let probe = CaptureLivenessProbe()
        let session = RecordingSession(outputDirectory: root)
        try await session.start(sources: [microphone, system],
            onChunk: { probe.record(chunk: $0) }, onHealthEvent: { probe.record(event: $0) })
        microphone.yield(at: 0)
        system.yield(at: 0)
        try await waitUntil { probe.chunkCount(for: .microphone) == 1 && probe.chunkCount(for: .system) == 1 }
        microphone.fail()
        try await waitUntil { microphone.stopCount == 1 }
        XCTAssertTrue(probe.events.contains(.streamFailed(channel: .microphone)))
        XCTAssertEqual(system.stopCount, 0)
        let recording = await session.isRecording
        XCTAssertTrue(recording)
        system.yield(at: 0.1)
        try await waitUntil { probe.chunkCount(for: .system) == 2 }
        let summary = await session.stop()
        XCTAssertEqual(microphone.stopCount, 1)
        XCTAssertEqual(system.stopCount, 1)
        XCTAssertNotNil(summary.errors[.microphone])
        XCTAssertNil(summary.errors[.system])
        XCTAssertEqual(summary.framesWritten[.microphone], 1)
        XCTAssertEqual(summary.framesWritten[.system], 2)
        for (channel, frames) in [(AudioChannel.microphone, Int64(1)), (.system, Int64(2))] {
            let url = try XCTUnwrap(summary.files[channel])
            XCTAssertEqual(try AVAudioFile(forReading: url).length, frames)
        }
        _ = await session.stop()
        XCTAssertEqual(microphone.stopCount, 1)
        XCTAssertEqual(system.stopCount, 1)
    }

    func testStartTightensAnExistingRecordingFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: root) }
        let session = RecordingSession(outputDirectory: root)
        try await session.start(sources: [FakeCaptureSource(channel: .microphone)], onChunk: { _ in })
        _ = await session.stop()

        let mode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700)
    }

    func testInvalidWriterGeometryRetiresOnlyItsSourceWithoutCreatingInvalidMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let microphone = FakeCaptureSource(channel: .microphone, chunks: [
            AudioChunk(channel: .microphone, samples: [0.1], sampleRate: .nan, timestamp: 0)
        ])
        let system = FakeCaptureSource(channel: .system)
        let probe = CaptureLivenessProbe()
        let session = RecordingSession(outputDirectory: root)
        try await session.start(sources: [microphone, system], onChunk: { probe.record(chunk: $0) })
        try await waitUntil { microphone.stopCount == 1 }
        XCTAssertEqual(system.stopCount, 0)
        system.yield(at: 0)
        try await waitUntil { probe.chunkCount(for: .system) == 1 }
        let summary = await session.stop()
        XCTAssertNil(summary.files[.microphone])
        XCTAssertNotNil(summary.errors[.microphone])
        XCTAssertEqual(summary.framesWritten[.system], 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(
            AudioCapturePath.stagingFilename(for: .microphone)).path))
        XCTAssertEqual(microphone.stopCount, 1)
    }

    func testGlobalStopOwnsTeardownWhenItsSourceFinishesWithAnError() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = FakeCaptureSource(channel: .microphone, stopError: FakeCaptureError.streamFailed, chunks: [
            AudioChunk(channel: .microphone, samples: [0.25, 0.25], sampleRate: 48_000, timestamp: 0)
        ])
        let session = RecordingSession(outputDirectory: root)
        try await session.start(sources: [source])
        let summary = await session.stop()
        XCTAssertEqual(source.stopCount, 1, "failure teardown cannot steal an already-claimed producer")
        XCTAssertEqual(summary.framesWritten[.microphone], 2)
        XCTAssertNotNil(summary.files[.microphone])
        XCTAssertNotNil(summary.errors[.microphone])
    }

    func testOverlappingStopsShareOneCompleteSummary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = FakeCaptureSource(channel: .microphone, stopError: FakeCaptureError.streamFailed, chunks: [
            AudioChunk(channel: .microphone, samples: [0.25], sampleRate: 48_000, timestamp: 0)
        ])
        let session = RecordingSession(outputDirectory: root)
        try await session.start(sources: [source])

        async let first = session.stop()
        async let second = session.stop()
        for summary in await [first, second] {
            XCTAssertEqual(summary.framesWritten[.microphone], 1)
            XCTAssertNotNil(summary.files[.microphone])
            XCTAssertNotNil(summary.errors[.microphone])
            XCTAssertNotNil(summary.captureReport)
        }
        XCTAssertEqual(source.stopCount, 1)
    }

    func testDriftRequiresBothChannels() {
        let micOnly = RecordingSession.Summary(
            files: [.microphone: URL(fileURLWithPath: "/tmp/microphone.wav")],
            secondsWritten: [.microphone: 10]
        )
        XCTAssertNil(micOnly.driftSeconds)
    }

    func testDriftIsAbsoluteDifference() {
        let summary = RecordingSession.Summary(
            files: [:],
            secondsWritten: [.microphone: 10.00, .system: 10.03]
        )
        XCTAssertEqual(summary.driftSeconds ?? 0, 0.03, accuracy: 0.0001)
    }

    func testStartStopsAlreadyStartedSourcesWhenLaterSourceFails() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let started = FakeCaptureSource(channel: .microphone)
        let failing = FakeCaptureSource(channel: .system, startError: FakeCaptureError.startFailed)
        let session = RecordingSession(outputDirectory: directory)

        do {
            try await session.start(sources: [started, failing])
            XCTFail("Expected the second source to fail startup")
        } catch FakeCaptureError.startFailed {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(started.stopCount, 1)
        XCTAssertEqual(failing.stopCount, 0)
        let isRecording = await session.isRecording
        XCTAssertFalse(isRecording)

        let summary = await session.stop()
        XCTAssertTrue(summary.files.isEmpty)
    }

    func testSystemCallbackStallRequestsRecoveryWhileMicrophoneKeepsWriting() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let clock = TestMonotonicClock()
        let microphone = FakeCaptureSource(channel: .microphone)
        let system = FakeRecoverableCaptureSource()
        let probe = CaptureLivenessProbe()
        let session = RecordingSession(
            outputDirectory: directory,
            livenessConfiguration: .init(stallAfter: 8, retryEvery: 8),
            monotonicNow: { clock.now })

        try await session.start(
            sources: [system, microphone],
            onChunk: { probe.record(chunk: $0) },
            onHealthEvent: { probe.record(event: $0) })

        clock.now = 1
        system.yield(at: 0)
        try await waitUntil { probe.chunkCount(for: .system) == 1 }

        clock.now = 9
        microphone.yield(at: 8)
        try await waitUntil {
            system.recoveryCount == 1
                && probe.chunkCount(for: .microphone) == 1
                && probe.events.count == 2
        }
        XCTAssertEqual(probe.events, [
            .stalled(channel: .system, secondsWithoutFrames: 8),
            .recoveryRequested(channel: .system, attempt: 1, secondsWithoutFrames: 8)
        ])

        clock.now = 10
        system.yield(at: 9)
        try await waitUntil { probe.events.count == 3 }
        XCTAssertEqual(probe.events.last, .recovered(channel: .system, outageSeconds: 9))

        let summary = await session.stop()
        XCTAssertNotNil(summary.files[.microphone])
        XCTAssertNotNil(summary.files[.system])
    }

    func testMicrophoneCallbackStallRequestsRecoveryWhileSystemKeepsWriting() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let clock = TestMonotonicClock()
        let microphone = FakeRecoverableCaptureSource(channel: .microphone)
        let system = FakeCaptureSource(channel: .system)
        let probe = CaptureLivenessProbe()
        let session = RecordingSession(
            outputDirectory: directory,
            livenessConfiguration: .init(stallAfter: 8, retryEvery: 8),
            monotonicNow: { clock.now })

        try await session.start(
            sources: [microphone, system],
            onChunk: { probe.record(chunk: $0) },
            onHealthEvent: { probe.record(event: $0) })

        clock.now = 1
        microphone.yield(at: 0)
        try await waitUntil { probe.chunkCount(for: .microphone) == 1 }

        clock.now = 9
        system.yield(at: 8)
        try await waitUntil {
            microphone.recoveryCount == 1
                && probe.chunkCount(for: .system) == 1
                && probe.events.count == 2
        }
        XCTAssertEqual(probe.events, [
            .stalled(channel: .microphone, secondsWithoutFrames: 8),
            .recoveryRequested(channel: .microphone, attempt: 1, secondsWithoutFrames: 8)
        ])

        clock.now = 10
        microphone.yield(at: 9)
        try await waitUntil { probe.events.count == 3 }
        XCTAssertEqual(probe.events.last, .recovered(channel: .microphone, outageSeconds: 9))

        let summary = await session.stop()
        XCTAssertNotNil(summary.files[.microphone])
        XCTAssertNotNil(summary.files[.system])
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ predicate: @escaping () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !predicate() {
            if clock.now >= deadline {
                XCTFail("condition did not become true before timeout")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testStopPublishesValidatedCAFAndCompleteMediaEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let samples = [Float](repeating: 0.25, count: 4_800)
        let source = FakeCaptureSource(
            channel: .microphone,
            chunks: [AudioChunk(
                channel: .microphone,
                samples: samples,
                sampleRate: 48_000,
                timestamp: 0)])
        let session = RecordingSession(outputDirectory: directory)

        try await session.start(sources: [source])
        let finalURL = directory.appendingPathComponent(
            AudioCapturePath.publishedFilename(for: .microphone))
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalURL.path))

        let summary = await session.stop()
        let media = try XCTUnwrap(summary.publishedFiles[.microphone])
        let stagingURL = directory.appendingPathComponent(
            AudioCapturePath.stagingFilename(for: .microphone))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalURL.path))
        XCTAssertEqual(summary.files[.microphone], finalURL)
        XCTAssertEqual(summary.framesWritten[.microphone], 4_800)
        XCTAssertEqual(media.url, finalURL)
        XCTAssertEqual(media.container, "caf")
        XCTAssertEqual(media.codec, "pcm-s16le")
        XCTAssertEqual(media.sampleRate, 48_000)
        XCTAssertEqual(media.channelCount, 1)
        XCTAssertEqual(media.durationSeconds, 0.1, accuracy: 0.0001)
        XCTAssertGreaterThan(media.byteCount, 0)
        XCTAssertEqual(media.sha256.count, 64)
        XCTAssertTrue(media.sha256.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        XCTAssertEqual(media.healthStatus, .healthy)
        XCTAssertEqual(media.peakDBFS, -12.041, accuracy: 0.01)
        XCTAssertEqual(media.rmsDBFS, -12.041, accuracy: 0.01)
    }

    func testPersistedChunkPublishesCompactLevelEvidenceFromWriterPass() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = FakeCaptureSource(
            channel: .microphone,
            chunks: [AudioChunk(
                channel: .microphone,
                samples: [-2, 0.5],
                sampleRate: 48_000,
                timestamp: 4.25)])
        let probe = PersistedAudioLevelProbe()
        let session = RecordingSession(outputDirectory: directory)

        try await session.start(
            sources: [source],
            onLevel: { probe.record($0) })
        _ = await session.stop()

        let level = try XCTUnwrap(probe.values.first)
        XCTAssertEqual(probe.values.count, 1)
        XCTAssertEqual(level.channel, .microphone)
        XCTAssertEqual(level.peak, 1, accuracy: 0.0001)
        XCTAssertEqual(level.rms, 0.790_569, accuracy: 0.0001)
        XCTAssertEqual(level.timestamp, 4.25)
        XCTAssertEqual(level.duration, 2.0 / 48_000, accuracy: 0.000_001)
    }

    func testPublisherNeverOverwritesAnExistingFinalFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stagingURL = directory.appendingPathComponent(
            AudioCapturePath.stagingFilename(for: .microphone))
        let finalURL = directory.appendingPathComponent(
            AudioCapturePath.publishedFilename(for: .microphone))
        try autoreleasepool {
            let writer = try CaptureFileWriter(url: stagingURL, sampleRate: 48_000)
            try writer.append([Float](repeating: 0, count: 480))
        }
        let existing = Data("do-not-overwrite".utf8)
        try existing.write(to: finalURL)

        XCTAssertThrowsError(try CaptureFilePublisher.publish(
            stagingURL: stagingURL,
            finalURL: finalURL,
            peak: 0,
            rms: 0)) { error in
            guard case AudioCaptureError.captureDestinationExists(let path) = error else {
                return XCTFail("wrong error: \(error)")
            }
            XCTAssertEqual(path, finalURL.path)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingURL.path))
        XCTAssertEqual(try Data(contentsOf: finalURL), existing)
    }

    func testStopPublishesHealthyPeerWhenOneChannelDestinationAlreadyExists() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chunk = [Float](repeating: 0.25, count: 4_800)
        let microphone = FakeCaptureSource(
            channel: .microphone,
            chunks: [AudioChunk(
                channel: .microphone,
                samples: chunk,
                sampleRate: 48_000,
                timestamp: 0)])
        let system = FakeCaptureSource(
            channel: .system,
            chunks: [AudioChunk(
                channel: .system,
                samples: chunk,
                sampleRate: 48_000,
                timestamp: 0)])
        let session = RecordingSession(outputDirectory: directory)
        try await session.start(sources: [microphone, system])

        let protectedSystemURL = directory.appendingPathComponent(
            AudioCapturePath.publishedFilename(for: .system))
        let protected = Data("keep-existing-system-file".utf8)
        try protected.write(to: protectedSystemURL)

        let summary = await session.stop()

        XCTAssertNotNil(summary.publishedFiles[.microphone])
        XCTAssertNil(summary.publishedFiles[.system])
        XCTAssertNotNil(summary.errors[.system])
        XCTAssertEqual(try Data(contentsOf: protectedSystemURL), protected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory
            .appendingPathComponent(AudioCapturePath.stagingFilename(for: .system)).path))
    }

    func testPublicationClassifiesSilenceAndClampedPCMClipping() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func record(_ samples: [Float], in name: String) async throws -> PublishedCaptureFile {
            let directory = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let source = FakeCaptureSource(
                channel: .microphone,
                chunks: [AudioChunk(
                    channel: .microphone,
                    samples: samples,
                    sampleRate: 48_000,
                    timestamp: 0)])
            let session = RecordingSession(outputDirectory: directory)
            try await session.start(sources: [source])
            let summary = await session.stop()
            return try XCTUnwrap(summary.publishedFiles[.microphone])
        }

        let silent = try await record([Float](repeating: 0, count: 480), in: "silent")
        XCTAssertEqual(silent.healthStatus, .silent)
        XCTAssertEqual(silent.peakDBFS, -160, accuracy: 0.001)
        XCTAssertEqual(silent.rmsDBFS, -160, accuracy: 0.001)

        let clipped = try await record([Float](repeating: 2, count: 480), in: "clipped")
        XCTAssertEqual(clipped.healthStatus, .clipped)
        XCTAssertEqual(clipped.peakDBFS, 0, accuracy: 0.001)
        XCTAssertEqual(clipped.rmsDBFS, 0, accuracy: 0.001)
    }

    func testCrashRecoveryMeasuresPersistedPCMAndPublishesWithoutMemoryState() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stagingURL = directory.appendingPathComponent(
            AudioCapturePath.stagingFilename(for: .microphone))
        let finalURL = directory.appendingPathComponent(
            AudioCapturePath.publishedFilename(for: .microphone))
        try autoreleasepool {
            let writer = try CaptureFileWriter(url: stagingURL, sampleRate: 48_000)
            try writer.append([Float](repeating: 0.25, count: 4_800))
        }

        let recovered = try CaptureFileRecovery.publish(
            stagingURL: stagingURL, finalURL: finalURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalURL.path))
        XCTAssertEqual(recovered.healthStatus, .healthy)
        XCTAssertEqual(recovered.durationSeconds, 0.1, accuracy: 0.0001)
        XCTAssertEqual(recovered.peakDBFS, -12.041, accuracy: 0.02)
        XCTAssertEqual(recovered.rmsDBFS, -12.041, accuracy: 0.02)

        let revalidated = try CaptureFileRecovery.inspectPublishedFile(at: finalURL)
        XCTAssertEqual(revalidated.sha256, recovered.sha256)
        XCTAssertEqual(revalidated.byteCount, recovered.byteCount)
        XCTAssertEqual(revalidated.peakDBFS, recovered.peakDBFS, accuracy: 0.0001)
        XCTAssertEqual(revalidated.rmsDBFS, recovered.rmsDBFS, accuracy: 0.0001)

        let floatURL = directory.appendingPathComponent("float.caf")
        try autoreleasepool {
            let format = try XCTUnwrap(AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16_000,
                channels: 1,
                interleaved: false))
            let writer = try AVAudioFile(forWriting: floatURL, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: 1_600))
            buffer.frameLength = 1_600
            for index in 0..<1_600 { buffer.floatChannelData?[0][index] = 0.25 }
            try writer.write(from: buffer)
        }
        XCTAssertThrowsError(try CaptureFileRecovery.inspectPublishedFile(at: floatURL))
    }
}

final class SystemCaptureLivenessPolicyTests: XCTestCase {
    func testStopSuggestionRequiresTwoMinutesOfContinuousOutage() {
        XCTAssertFalse(RecordingOutageNudgePolicy.shouldSuggestStop(
            secondsWithoutFrames: 119.999))
        XCTAssertTrue(RecordingOutageNudgePolicy.shouldSuggestStop(
            secondsWithoutFrames: 120))
        XCTAssertFalse(RecordingOutageNudgePolicy.shouldSuggestStop(
            secondsWithoutFrames: .infinity))
    }

    func testRequiresARealSystemFrameBeforeMonitoring() {
        var policy = SystemCaptureLivenessPolicy(configuration: .init(
            stallAfter: 8,
            retryEvery: 8))

        XCTAssertTrue(policy.observe(channel: .microphone, at: 20).isEmpty)
    }

    func testDetectsRetriesAndRecoversAStalledSystemChannel() {
        var policy = SystemCaptureLivenessPolicy(configuration: .init(
            stallAfter: 8,
            retryEvery: 8))

        XCTAssertTrue(policy.observe(channel: .system, at: 1).isEmpty)
        XCTAssertTrue(policy.observe(channel: .microphone, at: 8.9).isEmpty)
        XCTAssertEqual(policy.observe(channel: .microphone, at: 9), [
            .stalled(channel: .system, secondsWithoutFrames: 8),
            .recoveryDue(channel: .system, attempt: 1, secondsWithoutFrames: 8)
        ])
        XCTAssertTrue(policy.observe(channel: .microphone, at: 16.9).isEmpty)
        XCTAssertEqual(policy.observe(channel: .microphone, at: 17), [
            .recoveryDue(channel: .system, attempt: 2, secondsWithoutFrames: 16)
        ])
        XCTAssertEqual(policy.observe(channel: .system, at: 18), [
            .recovered(channel: .system, outageSeconds: 17)
        ])
        XCTAssertTrue(policy.observe(channel: .system, at: 19).isEmpty)
    }

    func testDetectsRetriesAndRecoversAStalledMicrophoneChannel() {
        var policy = SystemCaptureLivenessPolicy(configuration: .init(
            stallAfter: 8,
            retryEvery: 8))

        XCTAssertTrue(policy.observe(channel: .microphone, at: 1).isEmpty)
        XCTAssertTrue(policy.observe(channel: .system, at: 8.9).isEmpty)
        XCTAssertEqual(policy.observe(channel: .system, at: 9), [
            .stalled(channel: .microphone, secondsWithoutFrames: 8),
            .recoveryDue(channel: .microphone, attempt: 1, secondsWithoutFrames: 8)
        ])
        XCTAssertEqual(policy.observe(channel: .microphone, at: 11), [
            .recovered(channel: .microphone, outageSeconds: 10)
        ])
    }

    func testRetiringFailedChannelStopsEmittingStallsForIt() {
        var policy = SystemCaptureLivenessPolicy(configuration: .init(
            stallAfter: 8,
            retryEvery: 8))

        XCTAssertTrue(policy.observe(channel: .microphone, at: 1).isEmpty)
        policy.retire(channel: .microphone)
        XCTAssertTrue(policy.observe(channel: .system, at: 20).isEmpty)
    }

    func testRoomFramesNeverHideOrTriggerTheRemoteChannelPolicy() {
        var policy = SystemCaptureLivenessPolicy(configuration: .init(
            stallAfter: 8,
            retryEvery: 8))

        XCTAssertTrue(policy.observe(channel: .system, at: 1).isEmpty)
        XCTAssertTrue(policy.observe(channel: .room, at: 20).isEmpty)
        XCTAssertEqual(policy.observe(channel: .microphone, at: 20), [
            .stalled(channel: .system, secondsWithoutFrames: 19),
            .recoveryDue(channel: .system, attempt: 1, secondsWithoutFrames: 19)
        ])
    }
}

private enum FakeCaptureError: Error {
    case startFailed
    case streamFailed
}

private final class FakeCaptureSource: AudioCaptureSource, @unchecked Sendable {
    let channel: AudioChannel
    private let startError: Error?
    private let stopError: Error?
    private let chunks: [AudioChunk]
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var stops = 0

    init(
        channel: AudioChannel,
        startError: Error? = nil,
        stopError: Error? = nil,
        chunks: [AudioChunk] = []
    ) {
        self.channel = channel
        self.startError = startError
        self.stopError = stopError
        self.chunks = chunks
    }

    var stopCount: Int {
        lock.withLock { stops }
    }

    func fail() {
        lock.withLock { continuation }?.finish(throwing: FakeCaptureError.streamFailed)
    }

    func yield(at timestamp: TimeInterval) {
        lock.withLock { continuation }?.yield(AudioChunk(
            channel: channel,
            samples: [0.1],
            sampleRate: 48_000,
            timestamp: timestamp))
    }

    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        if let startError { throw startError }
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        lock.withLock {
            self.continuation = continuation
        }
        for chunk in chunks { continuation.yield(chunk) }
        return stream
    }

    func stop() async {
        let continuation = lock.withLock {
            stops += 1
            let current = self.continuation
            self.continuation = nil
            return current
        }
        if let stopError { continuation?.finish(throwing: stopError) } else { continuation?.finish() }
    }
}

private final class FakeRecoverableCaptureSource:
    RecoverableAudioCaptureSource, @unchecked Sendable
{
    let channel: AudioChannel
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var recoveries = 0

    init(channel: AudioChannel = .system) {
        self.channel = channel
    }

    var recoveryCount: Int { lock.withLock { recoveries } }

    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        lock.withLock { self.continuation = continuation }
        return stream
    }

    func yield(at timestamp: TimeInterval) {
        lock.withLock { continuation }?.yield(AudioChunk(
            channel: channel,
            samples: [0.1],
            sampleRate: 48_000,
            timestamp: timestamp))
    }

    func requestRecovery() async {
        lock.withLock { recoveries += 1 }
    }

    func stop() async {
        let continuation = lock.withLock {
            let current = self.continuation
            self.continuation = nil
            return current
        }
        continuation?.finish()
    }
}

private final class TestMonotonicClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0

    var now: TimeInterval {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

private final class CaptureLivenessProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var channels: [AudioChannel] = []
    private var capturedEvents: [RecordingCaptureHealthEvent] = []

    var events: [RecordingCaptureHealthEvent] { lock.withLock { capturedEvents } }

    func chunkCount(for channel: AudioChannel) -> Int {
        lock.withLock { channels.count(where: { $0 == channel }) }
    }

    func record(chunk: AudioChunk) {
        lock.withLock { channels.append(chunk.channel) }
    }

    func record(event: RecordingCaptureHealthEvent) {
        lock.withLock { capturedEvents.append(event) }
    }
}

private final class PersistedAudioLevelProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var capturedValues: [PersistedAudioLevel] = []

    var values: [PersistedAudioLevel] {
        lock.withLock { capturedValues }
    }

    func record(_ value: PersistedAudioLevel) {
        lock.withLock { capturedValues.append(value) }
    }
}

final class DownmixTests: XCTestCase {
    func testStereoBufferAveragesToMono() throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for frame in 0..<4 {
            channels[0][frame] = 1.0
            channels[1][frame] = 0.0
        }

        let mono = try Downmix.mono(from: buffer)
        XCTAssertEqual(mono.count, 4)
        for value in mono {
            XCTAssertEqual(value, 0.5, accuracy: 0.0001)
        }
    }
}
