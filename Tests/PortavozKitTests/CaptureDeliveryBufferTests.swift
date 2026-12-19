import AVFAudio
import Foundation
import os
import PortavozCore
import XCTest
@testable import AudioCaptureKit

final class CaptureDeliveryBufferTests: XCTestCase {
    private func buffer(frames: Int = 8, packets: Int = 4, chunk: Int = 3) -> CaptureDeliveryBuffer {
        CaptureDeliveryBuffer(channel: .microphone, limits: .init(frames: frames, packets: packets, chunkFrames: chunk))
    }

    private func append(_ values: [Float], to buffer: CaptureDeliveryBuffer, gap: Int = 0) {
        XCTAssertTrue(buffer.append(samples: values, rate: 10, timestamp: Double(gap) / 10,
                                    plan: .init(paddingFrameCount: gap, paddingTimestamp: 0,
                                                deliveredFrameCount: gap + values.count)))
    }

    func testStopDrainsExactSamplesAndSymbolicGapInBoundedChunks() async throws {
        let buffer = buffer()
        append([1, 2, 3, 4], to: buffer, gap: 13)
        XCTAssertEqual(buffer.highWater.frames, 4)
        buffer.finish()
        var samples: [Float] = []
        var times: [Double] = []
        for try await chunk in buffer.stream() {
            XCTAssertLessThanOrEqual(chunk.samples.count, 3)
            times.append(chunk.timestamp)
            samples += chunk.samples
        }
        XCTAssertEqual(samples, Array(repeating: 0, count: 13) + [1, 2, 3, 4])
        XCTAssertEqual(times, [0, 0.3, 0.6, 0.9, 1.2, 1.3, 1.6])
        XCTAssertEqual(buffer.report().acceptedFrames, 17)
        XCTAssertEqual(buffer.report().paddingFrames, 13)
    }

    func testPaddingChunksMarkIsPaddingAndRecordExactIntegerFrameDiscontinuities() async throws {
        let delivery = CaptureDeliveryBuffer(
            channel: .system,
            limits: .init(frames: 4096, packets: 8, chunkFrames: 512))
        let initialPlan = try CapturePCMGeometry.delivery(
            elapsed: 1.0, sampleRate: 48_000, delivered: 0, incoming: 512,
            mode: .initialAlignment(toleranceSeconds: 0.02))
        XCTAssertTrue(delivery.append(
            samples: [Float](repeating: 0.25, count: 512), rate: 48_000,
            plan: initialPlan, discontinuityReason: .initialOffset))
        let rebuildPlan = try CapturePCMGeometry.delivery(
            elapsed: 1.0 + (512.0 / 48_000.0) + 0.2, sampleRate: 48_000,
            delivered: initialPlan.deliveredFrameCount, incoming: 512,
            mode: .afterDiscontinuity(toleranceSeconds: 0.02))
        XCTAssertTrue(delivery.append(
            samples: [Float](repeating: 0.5, count: 512), rate: 48_000,
            plan: rebuildPlan, discontinuityReason: .processJoined))
        delivery.finish()

        var paddingChunkCount = 0
        var realChunkCount = 0
        var totalFrames = 0
        for try await chunk in delivery.stream() {
            if chunk.isPadding {
                paddingChunkCount += 1
            } else {
                realChunkCount += 1
            }
            totalFrames += chunk.samples.count
        }
        XCTAssertGreaterThan(paddingChunkCount, 0)
        XCTAssertEqual(realChunkCount, 2)
        XCTAssertEqual(totalFrames, rebuildPlan.deliveredFrameCount)

        let report = delivery.report(writtenFrames: Int64(totalFrames))
        XCTAssertTrue(report.hasValidCounts)
        XCTAssertTrue(report.hasValidDiagnostics)
        XCTAssertEqual(report.sampleRate, 48_000)
        XCTAssertEqual(report.alignmentPaddingFrames, 48_000)
        XCTAssertEqual(report.paddingFrames, Int64(rebuildPlan.paddingFrameCount))
        XCTAssertFalse(report.requiresAttention)
        XCTAssertEqual(report.discontinuities, [
            CaptureDiscontinuity(startFrame: 0, frameCount: 48_000, reason: .initialOffset),
            CaptureDiscontinuity(
                startFrame: 48_512,
                frameCount: Int64(rebuildPlan.paddingFrameCount),
                reason: .processJoined)
        ])
    }

    func testDiscontinuityCapSetsTruncatedFlagWhilePreservingFrameTotals() async throws {
        let totalEvents = CaptureDeliveryBuffer.maximumDiscontinuities + 6
        let delivery = CaptureDeliveryBuffer(
            channel: .microphone,
            limits: .init(frames: 4096, packets: totalEvents + 8, chunkFrames: 512))
        var delivered = 0
        for _ in 0..<totalEvents {
            let plan = CapturePCMGeometry.Delivery(
                paddingFrameCount: 10,
                paddingTimestamp: Double(delivered) / 1000,
                sampleTimestamp: Double(delivered + 10) / 1000,
                deliveredFrameCount: delivered + 11)
            XCTAssertTrue(delivery.append(
                samples: [0.1], rate: 1000, plan: plan, discontinuityReason: .clockJump))
            delivered = plan.deliveredFrameCount
        }
        delivery.finish()
        for try await _ in delivery.stream() {}

        let report = delivery.report(writtenFrames: Int64(delivered))
        XCTAssertTrue(report.hasValidCounts)
        XCTAssertTrue(report.hasValidDiagnostics)
        XCTAssertEqual(report.discontinuities?.count, CaptureDeliveryBuffer.maximumDiscontinuities)
        XCTAssertEqual(report.discontinuitiesTruncated, true)
        XCTAssertEqual(report.paddingFrames, Int64(totalEvents * 10))
    }

    func testBackpressureFailsOnceWithoutEvictingAcceptedPCM() async throws {
        let buffer = buffer()
        let failures = OSAllocatedUnfairLock(initialState: 0)
        buffer.setFailureHandler { failures.withLock { $0 += 1 } }
        append([1, 2, 3, 4], to: buffer)
        append([5, 6, 7, 8], to: buffer)
        XCTAssertFalse(buffer.append(samples: [9], rate: 10, timestamp: 0,
                                     plan: .init(paddingFrameCount: 0, paddingTimestamp: 0, deliveredFrameCount: 9)))
        buffer.finish(failure: .sourceFailed)
        var samples: [Float] = []
        do {
            for try await chunk in buffer.stream() { samples += chunk.samples }
            XCTFail("overflow must not become a successful end")
        } catch let failure as CaptureDeliveryFailure {
            XCTAssertEqual(failure.cause, .overloaded)
        }
        XCTAssertEqual(samples, [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(buffer.report().acceptedFrames, 8)
        XCTAssertEqual(buffer.report().rejectedFrames, 1)
        XCTAssertEqual(failures.withLock { $0 }, 1)
        XCTAssertEqual(buffer.highWater.frames, 8)
    }

    func testInvalidNativeGeometryDoesNotInventAZeroRejectedFrameCount() {
        let buffer = buffer()
        buffer.finish(failure: .invalidFormat)
        XCTAssertEqual(buffer.report().acceptedFrames, 0)
        XCTAssertNil(buffer.report().rejectedFrames)
        XCTAssertEqual(buffer.report().failure, .invalidFormat)
    }

    func testTinyCallbacksCannotGrowMetadataPastItsIndependentLimit() {
        let buffer = buffer(frames: 100, packets: 2)
        append([1], to: buffer)
        append([2], to: buffer)
        XCTAssertFalse(buffer.append(samples: [3], rate: 10, timestamp: 0,
                                     plan: .init(paddingFrameCount: 0, paddingTimestamp: 0, deliveredFrameCount: 3)))
        XCTAssertEqual(buffer.highWater.packets, 2)
        XCTAssertEqual(buffer.highWater.frames, 2)
        XCTAssertEqual(buffer.report().failure, .overloaded)
    }

    func testNativeAndResampledOversizeAreRejectedBeforeCopying() throws {
        for (input, source, target, rejected) in [(9, 10.0, 10.0, 9), (8, 10.0, 20.0, 16)] {
            let buffer = buffer()
            XCTAssertThrowsError(try buffer.admitNativeFrames(input, sourceRate: source, targetRate: target))
            XCTAssertEqual(buffer.report().acceptedFrames, 0)
            XCTAssertEqual(buffer.report().rejectedFrames, Int64(rejected))
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let native = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 9))
        native.frameLength = 9
        let buffer = buffer()
        XCTAssertThrowsError(try Downmix.mono(from: native) {
            try buffer.admitNativeFrames($0, sourceRate: 48_000, targetRate: 48_000)
        })
    }

    func testTwoHourGapConsumesNoQueuedSilenceAllocation() async throws {
        let buffer = buffer(frames: 4, packets: 1, chunk: 4096)
        let gap = 2 * 60 * 60 * 48_000
        append([0.25], to: buffer, gap: gap)
        buffer.finish()
        var frames = 0
        var final: Float?
        for try await chunk in buffer.stream() {
            frames += chunk.samples.count
            final = chunk.samples.last
            XCTAssertLessThanOrEqual(chunk.samples.count, 4096)
        }
        XCTAssertEqual(frames, gap + 1)
        XCTAssertEqual(final, 0.25)
        XCTAssertEqual(buffer.highWater.frames, 1)
        XCTAssertEqual(buffer.highWater.packets, 1)
    }

    func testCancellationWakesAnEmptyConsumerAndRetiresProducer() async {
        let buffer = buffer()
        let failed = expectation(description: "producer retired")
        buffer.setFailureHandler { failed.fulfill() }
        let consumer = Task {
            do {
                for try await _ in buffer.stream() {}
                try Task.checkCancellation()
            } catch { return error is CancellationError }
            return false
        }
        consumer.cancel()
        let cancelled = await consumer.value
        XCTAssertTrue(cancelled)
        await fulfillment(of: [failed], timeout: 1)
        XCTAssertFalse(buffer.isAccepting)
    }

    func testCancellationWhileParkedWakesAndReleasesTheConsumer() async {
        let parked = expectation(description: "consumer parked")
        let retired = expectation(description: "producer retired")
        let buffer = CaptureDeliveryBuffer(channel: .system, onConsumerWait: { parked.fulfill() })
        buffer.setFailureHandler { retired.fulfill() }
        let consumer = Task {
            do {
                for try await _ in buffer.stream() {}
                try Task.checkCancellation()
                return false
            } catch { return error is CancellationError }
        }
        await fulfillment(of: [parked], timeout: 1)
        consumer.cancel()
        let cancelled = await consumer.value
        XCTAssertTrue(cancelled)
        await fulfillment(of: [retired], timeout: 1)
        XCTAssertFalse(buffer.isAccepting)
    }

    func testFinishedStreamDoesNotRetainItsBuffer() async throws {
        var owner: CaptureDeliveryBuffer? = buffer()
        weak let weakOwner = owner
        var stream: AsyncThrowingStream<AudioChunk, Error>? = owner?.stream()
        owner?.finish()
        if let sequence = stream { for try await _ in sequence {} }
        stream = nil
        owner = nil
        XCTAssertNil(weakOwner)
    }

    func testFixedStressMatrixWrapsRingWithoutFrameLossOrRetention() async throws {
        for _ in 0..<25 {
            let buffer = buffer(frames: 8, packets: 2, chunk: 4)
            var iterator = buffer.stream().makeAsyncIterator()
            for value in 0..<100 {
                append([Float(value)], to: buffer)
                let next = try await iterator.next()
                XCTAssertEqual(next?.samples, [Float(value)])
            }
            buffer.finish()
            let end = try await iterator.next()
            XCTAssertNil(end)
            XCTAssertEqual(buffer.report().acceptedFrames, 100)
            XCTAssertEqual(buffer.highWater.frames, 1)
        }
    }

    func testSessionPublishesAcceptedPrefixAndHealthyPeerWithDurableCounts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let microphone = BufferedCaptureFixture(channel: .microphone, fails: true)
        let system = BufferedCaptureFixture(channel: .system, fails: false)
        let session = RecordingSession(outputDirectory: root)
        try await session.start(sources: [microphone, system])
        let summary = await session.stop()
        XCTAssertEqual(summary.framesWritten, [.microphone: 8, .system: 8])
        XCTAssertEqual(summary.publishedFiles.count, 2)
        let report = try XCTUnwrap(summary.captureReport)
        XCTAssertTrue(report.requiresAttention)
        let mic = try XCTUnwrap(report.channels.first { $0.channel == .microphone })
        XCTAssertEqual(mic.acceptedFrames, 8)
        XCTAssertEqual(mic.writtenFrames, 8)
        XCTAssertEqual(mic.rejectedFrames, 1)
        XCTAssertEqual(mic.failure, .overloaded)
        for url in summary.files.values {
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.length, 8)
        }
        XCTAssertEqual(microphone.stops.withLock { $0 }, 1)
        XCTAssertEqual(system.stops.withLock { $0 }, 1)
    }

    func testProductionLimitsLetFrameBudgetGovernCallbacksOf256FramesOrMore() throws {
        let limits = CaptureDeliveryBuffer.Limits.production
        XCTAssertGreaterThanOrEqual(limits.packets * 256, limits.frames)

        // Direct append: 2,048 × 512 frames fills the 4 MiB PCM budget without hitting the packet cap.
        let direct512 = CaptureDeliveryBuffer(channel: .system, limits: limits)
        let block512 = [Float](repeating: 0.1, count: 512)
        for index in 0..<2_048 {
            let plan = CapturePCMGeometry.Delivery(
                paddingFrameCount: 0, paddingTimestamp: 0,
                deliveredFrameCount: (index + 1) * 512)
            XCTAssertTrue(
                direct512.append(
                    samples: block512, rate: 48_000,
                    timestamp: Double(index) * 512.0 / 48_000.0, plan: plan),
                "Expected 512-frame packet \(index) to fit within Limits.production")
        }
        XCTAssertEqual(direct512.highWater.frames, limits.frames)
        XCTAssertEqual(direct512.highWater.packets, 2_048)
        let overflow512 = CapturePCMGeometry.Delivery(
            paddingFrameCount: 0, paddingTimestamp: 0, deliveredFrameCount: 2_049 * 512)
        XCTAssertFalse(direct512.append(samples: block512, rate: 48_000, timestamp: 22.0, plan: overflow512))
        direct512.finish()

        // Direct append: 4,096 × 256 frames fills both caps cleanly; packet 4,097 is rejected.
        let direct256 = CaptureDeliveryBuffer(channel: .system, limits: limits)
        let block256 = [Float](repeating: 0.1, count: 256)
        for index in 0..<4_096 {
            let plan = CapturePCMGeometry.Delivery(
                paddingFrameCount: 0, paddingTimestamp: 0,
                deliveredFrameCount: (index + 1) * 256)
            XCTAssertTrue(
                direct256.append(
                    samples: block256, rate: 48_000,
                    timestamp: Double(index) * 256.0 / 48_000.0, plan: plan))
        }
        XCTAssertEqual(direct256.highWater.packets, 4_096)
        let overflow256 = CapturePCMGeometry.Delivery(
            paddingFrameCount: 0, paddingTimestamp: 0, deliveredFrameCount: 4_097 * 256)
        XCTAssertFalse(direct256.append(samples: block256, rate: 48_000, timestamp: 22.0, plan: overflow256))
        direct256.finish()

        // admitNativeFrames reserves streamingCarryFrames (1 frame), so 2,047 × 512 pass and 2,048 fails closed.
        let admitted = CaptureDeliveryBuffer(channel: .system, limits: limits)
        for index in 0..<2_047 {
            try admitted.admitNativeFrames(512, sourceRate: 48_000, targetRate: 48_000)
            let plan = CapturePCMGeometry.Delivery(
                paddingFrameCount: 0, paddingTimestamp: 0,
                deliveredFrameCount: (index + 1) * 512)
            XCTAssertTrue(admitted.append(
                samples: block512, rate: 48_000, timestamp: Double(index) * 512.0 / 48_000.0, plan: plan))
        }
        XCTAssertThrowsError(try admitted.admitNativeFrames(512, sourceRate: 48_000, targetRate: 48_000))
        XCTAssertEqual(admitted.report().failure, .overloaded)
        XCTAssertEqual(admitted.report().rejectedFrames, 512)
    }
}

private final class BufferedCaptureFixture: CaptureReportingSource, Sendable {
    let channel: AudioChannel
    let buffer: CaptureDeliveryBuffer
    let fails: Bool
    let stops = OSAllocatedUnfairLock(initialState: 0)
    init(channel: AudioChannel, fails: Bool) {
        self.channel = channel
        self.fails = fails
        buffer = CaptureDeliveryBuffer(channel: channel, limits: .init(frames: 8, packets: 2, chunkFrames: 3))
    }
    var captureReport: CaptureChannelReport { buffer.report() }
    func setCaptureFailureHandler(_ handler: @escaping @Sendable () -> Void) { buffer.setFailureHandler(handler) }
    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        buffer.append(samples: Array(repeating: 0.2, count: 8), rate: 48_000, timestamp: 0,
                      plan: .init(paddingFrameCount: 0, paddingTimestamp: 0, deliveredFrameCount: 8))
        if fails {
            buffer.append(samples: [0.3], rate: 48_000, timestamp: 0,
                          plan: .init(paddingFrameCount: 0, paddingTimestamp: 0, deliveredFrameCount: 9))
        }
        return buffer.stream()
    }
    func stop() async { stops.withLock { $0 += 1 }; buffer.finish() }
}
