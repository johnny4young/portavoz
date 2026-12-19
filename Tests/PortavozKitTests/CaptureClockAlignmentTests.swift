import AVFAudio
import CoreAudio
import Foundation
import os
import PortavozCore
import XCTest
@testable import AudioCaptureKit
@testable import DiarizationKit

final class CaptureClockAlignmentTests: XCTestCase {
    private static let ticksPerSecond: Double = 1_000_000_000

    private func makeClock() -> HostClock {
        HostClock { ticks in Double(ticks) / Self.ticksPerSecond }
    }

    private func hostTicks(seconds: TimeInterval, base: UInt64 = 10_000_000_000) -> UInt64 {
        base + UInt64((seconds * Self.ticksPerSecond).rounded())
    }

    private func makeMonoPCMBuffer(sampleRate: Double, samples: [Float]) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        let channel = try XCTUnwrap(buffer.floatChannelData).pointee
        for (index, value) in samples.enumerated() { channel[index] = value }
        return buffer
    }

    private func invokeTapHandler(
        _ handler: AudioDeviceIOBlock,
        samples: [Float],
        hostTime: UInt64,
        hostTimeValid: Bool = true
    ) {
        var mutableSamples = samples
        var now = AudioTimeStamp()
        var inputTime = AudioTimeStamp()
        inputTime.mHostTime = hostTime
        if hostTimeValid {
            inputTime.mFlags = .hostTimeValid
        }
        var outputTime = AudioTimeStamp()
        var outputList = AudioBufferList(
            mNumberBuffers: 0,
            mBuffers: AudioBuffer(mNumberChannels: 0, mDataByteSize: 0, mData: nil))
        mutableSamples.withUnsafeMutableBufferPointer { ptr in
            var inputList = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(ptr.count * MemoryLayout<Float>.size),
                    mData: ptr.baseAddress))
            withUnsafePointer(to: &now) { nowPtr in
                withUnsafePointer(to: &inputList) { inputPtr in
                    withUnsafePointer(to: &inputTime) { inTimePtr in
                        withUnsafeMutablePointer(to: &outputList) { outputPtr in
                            withUnsafePointer(to: &outputTime) { outTimePtr in
                                handler(nowPtr, inputPtr, inTimePtr, outputPtr, outTimePtr)
                            }
                        }
                    }
                }
            }
        }
    }

    private func monoFloat32ASBD(sampleRate: Double) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0)
    }

    func testSharedClockAlignsLateSystemStart248sWithoutRequiresAttention() async throws {
        let clock = makeClock()
        let mic = MicrophoneSource()
        let tap = ProcessTapSource()
        mic.bindSessionClock(clock)
        tap.bindSessionClock(clock)

        let micBuffer = CaptureDeliveryBuffer(channel: .microphone)
        let tapBuffer = CaptureDeliveryBuffer(channel: .system)
        let micTap = mic.makeInputTap(target: 24_000, continuation: micBuffer)
        let tapHandler = tap.makeInputHandler(
            format: monoFloat32ASBD(sampleRate: 48_000),
            targetRate: 48_000,
            continuation: tapBuffer)

        // Mic delivers first at t = 0 (24 kHz, an AirPods HFP start).
        let micFrames = try makeMonoPCMBuffer(sampleRate: 24_000, samples: [Float](repeating: 0.2, count: 480))
        micTap(micFrames, AVAudioTime(hostTime: hostTicks(seconds: 0)))

        // System tap delivers its first 512-frame callback 248 s later.
        invokeTapHandler(
            tapHandler,
            samples: [Float](repeating: 0.3, count: 512),
            hostTime: hostTicks(seconds: 248.0))

        micBuffer.finish()
        tapBuffer.finish()
        var tapFrames: Int64 = 0
        for try await chunk in tapBuffer.stream() { tapFrames += Int64(chunk.samples.count) }
        for try await _ in micBuffer.stream() {}

        let tapReport = tapBuffer.report(writtenFrames: tapFrames)
        XCTAssertEqual(tapReport.sampleRate, 48_000)
        XCTAssertEqual(tapReport.alignmentPaddingFrames, 248 * 48_000)
        XCTAssertEqual(tapReport.paddingFrames, 0)
        XCTAssertFalse(tapReport.requiresAttention)
        XCTAssertEqual(tapReport.discontinuities, [
            CaptureDiscontinuity(startFrame: 0, frameCount: 248 * 48_000, reason: .initialOffset)
        ])
        XCTAssertEqual(Double(tapFrames) / 48_000.0, 248.0 + 512.0 / 48_000.0, accuracy: 1e-6)
    }

    func testProcessJoinedRebuildsOf200msAnd341msReconcileWithZeroDriftAndNoBanner() async throws {
        let clock = makeClock()
        let tap = ProcessTapSource()
        tap.bindSessionClock(clock)

        let tapBuffer = CaptureDeliveryBuffer(channel: .system)
        let asbd = monoFloat32ASBD(sampleRate: 48_000)
        var generation = tap.beginCaptureGeneration(reason: nil)
        var handler = tap.makeInputHandler(
            format: asbd, targetRate: 48_000, continuation: tapBuffer, generation: generation)

        // Deliver 100 callbacks of 512 frames (~1.067 s).
        var currentSeconds: TimeInterval = 0
        let step = 512.0 / 48_000.0
        for _ in 0..<100 {
            invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 512),
                             hostTime: hostTicks(seconds: currentSeconds))
            currentSeconds += step
        }

        // First processJoined rebuild: 200 ms downtime.
        currentSeconds += 0.200
        generation = tap.beginCaptureGeneration(reason: .processJoined)
        handler = tap.makeInputHandler(
            format: asbd, targetRate: 48_000, continuation: tapBuffer, generation: generation)
        for _ in 0..<50 {
            invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 512),
                             hostTime: hostTicks(seconds: currentSeconds))
            currentSeconds += step
        }

        // Second processJoined rebuild: 341 ms downtime.
        currentSeconds += 0.341
        generation = tap.beginCaptureGeneration(reason: .processJoined)
        handler = tap.makeInputHandler(
            format: asbd, targetRate: 48_000, continuation: tapBuffer, generation: generation)
        for _ in 0..<50 {
            invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 512),
                             hostTime: hostTicks(seconds: currentSeconds))
            currentSeconds += step
        }

        tapBuffer.finish()
        var totalFrames: Int64 = 0
        for try await chunk in tapBuffer.stream() { totalFrames += Int64(chunk.samples.count) }

        let report = tapBuffer.report(writtenFrames: totalFrames)
        let actualDuration = Double(totalFrames) / 48_000.0
        XCTAssertEqual(actualDuration, currentSeconds, accuracy: 0.001)
        XCTAssertTrue(report.hasValidCounts)
        XCTAssertTrue(report.hasValidDiagnostics)
        XCTAssertEqual(report.discontinuities?.count, 2)
        XCTAssertEqual(report.discontinuities?.map(\.reason), [.processJoined, .processJoined])
        // Each gap is <= 0.5 s even though combined > 0.5 s -> no false interruption banner.
        XCTAssertFalse(report.requiresAttention)
    }

    func testBidirectionalBluetoothHFPSwitchesMaintainZeroDrift() async throws {
        // Direction 1: 48 kHz -> 16 kHz (200 ms explicit restart + 800 ms silent rate flip).
        do {
            let clock = makeClock()
            let mic = MicrophoneSource()
            mic.bindSessionClock(clock)
            let delivery = CaptureDeliveryBuffer(channel: .microphone)
            var generation = mic.beginCaptureGeneration(reason: nil)
            var tap = mic.makeInputTap(target: 48_000, continuation: delivery, generation: generation)

            let buf48 = try makeMonoPCMBuffer(sampleRate: 48_000, samples: [Float](repeating: 0.2, count: 4_800))
            tap(buf48, AVAudioTime(hostTime: hostTicks(seconds: 0.0)))
            tap(buf48, AVAudioTime(hostTime: hostTicks(seconds: 0.1)))

            // Explicit route change restart with 200 ms gap to 16 kHz HFP.
            generation = mic.beginCaptureGeneration(reason: .routeChange)
            tap = mic.makeInputTap(target: 48_000, continuation: delivery, generation: generation)
            let buf16 = try makeMonoPCMBuffer(sampleRate: 16_000, samples: [Float](repeating: 0.2, count: 1_600))
            tap(buf16, AVAudioTime(hostTime: hostTicks(seconds: 0.4)))
            tap(buf16, AVAudioTime(hostTime: hostTicks(seconds: 0.5)))

            // Silent rate flip back to 48 kHz after 800 ms gap without graph restart.
            tap(buf48, AVAudioTime(hostTime: hostTicks(seconds: 1.4)))

            delivery.finish()
            var totalFrames: Int64 = 0
            for try await chunk in delivery.stream() { totalFrames += Int64(chunk.samples.count) }
            let report = delivery.report(writtenFrames: totalFrames)
            XCTAssertEqual(Double(totalFrames) / 48_000.0, 1.5, accuracy: 0.001)
            XCTAssertEqual(report.discontinuities?.map(\.reason), [.routeChange, .routeChange])
            XCTAssertTrue(report.requiresAttention)
        }

        // Direction 2: Reverse 24 kHz (AirPods HFP at start) -> 48 kHz built-in mic.
        do {
            let clock = makeClock()
            let mic = MicrophoneSource()
            mic.bindSessionClock(clock)
            let delivery = CaptureDeliveryBuffer(channel: .microphone)
            var generation = mic.beginCaptureGeneration(reason: nil)
            var tap = mic.makeInputTap(target: 24_000, continuation: delivery, generation: generation)

            let buf24 = try makeMonoPCMBuffer(sampleRate: 24_000, samples: [Float](repeating: 0.2, count: 2_400))
            tap(buf24, AVAudioTime(hostTime: hostTicks(seconds: 0.0)))

            // Switch to 48 kHz built-in mic with 250 ms gap.
            generation = mic.beginCaptureGeneration(reason: .routeChange)
            tap = mic.makeInputTap(target: 24_000, continuation: delivery, generation: generation)
            let buf48 = try makeMonoPCMBuffer(sampleRate: 48_000, samples: [Float](repeating: 0.2, count: 4_800))
            tap(buf48, AVAudioTime(hostTime: hostTicks(seconds: 0.35)))

            delivery.finish()
            var totalFrames: Int64 = 0
            for try await chunk in delivery.stream() { totalFrames += Int64(chunk.samples.count) }
            let report = delivery.report(writtenFrames: totalFrames)
            XCTAssertEqual(Double(totalFrames) / 24_000.0, 0.45, accuracy: 0.001)
            XCTAssertEqual(report.discontinuities?.count, 1)
            XCTAssertEqual(report.discontinuities?.first?.reason, .routeChange)
            XCTAssertFalse(report.requiresAttention)
        }
    }

    func testStaleRetiredCallbackIsFencedOutAfterRebuildArming() async throws {
        let clock = makeClock()
        let mic = MicrophoneSource()
        mic.bindSessionClock(clock)
        let delivery = CaptureDeliveryBuffer(channel: .microphone)

        let gen1 = mic.beginCaptureGeneration(reason: nil)
        let retiredTap = mic.makeInputTap(target: 48_000, continuation: delivery, generation: gen1)
        let buf = try makeMonoPCMBuffer(sampleRate: 48_000, samples: [Float](repeating: 0.25, count: 4_800))
        retiredTap(buf, AVAudioTime(hostTime: hostTicks(seconds: 0.0)))

        // Rebuild bumps generation and arms .routeChange.
        let gen2 = mic.beginCaptureGeneration(reason: .routeChange)
        let activeTap = mic.makeInputTap(target: 48_000, continuation: delivery, generation: gen2)

        // Late callback from retired generation 1 arrives before gen2 delivers.
        retiredTap(buf, AVAudioTime(hostTime: hostTicks(seconds: 0.1)))

        // Active generation 2 callback arrives after 250 ms rebuild gap.
        activeTap(buf, AVAudioTime(hostTime: hostTicks(seconds: 0.35)))

        delivery.finish()
        var totalFrames: Int64 = 0
        for try await chunk in delivery.stream() { totalFrames += Int64(chunk.samples.count) }

        // Only 2 real buffers (0.1 s each) + 0.25 s gap = 0.45 s. Stale callback was ignored.
        XCTAssertEqual(totalFrames, 21_600)
        let report = delivery.report(writtenFrames: totalFrames)
        XCTAssertEqual(report.discontinuities, [
            CaptureDiscontinuity(startFrame: 4_800, frameCount: 12_000, reason: .routeChange)
        ])
    }

    func testConsecutiveInvalidHostTimesExtrapolateMonotonicallyWithoutAnchoring() async throws {
        let clock = makeClock()
        let tap = ProcessTapSource()
        tap.bindSessionClock(clock)
        let delivery = CaptureDeliveryBuffer(channel: .system)
        let asbd = monoFloat32ASBD(sampleRate: 48_000)
        let handler = tap.makeInputHandler(format: asbd, targetRate: 48_000, continuation: delivery)

        // Two invalid callbacks before any valid hostTime must not anchor the clock.
        invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 4_800), hostTime: 0, hostTimeValid: false)
        invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 4_800), hostTime: 999, hostTimeValid: false)

        // First valid hostTime anchors at 0 (for t = 10 s on wall clock), no bogus gap.
        invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 4_800),
                         hostTime: hostTicks(seconds: 10.0), hostTimeValid: true)

        // Two consecutive invalid callbacks after a valid callback advance monotonically.
        invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 4_800), hostTime: 0, hostTimeValid: false)
        invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 4_800), hostTime: 0, hostTimeValid: false)

        delivery.finish()
        var timestamps: [TimeInterval] = []
        for try await chunk in delivery.stream() {
            timestamps.append(chunk.timestamp)
        }
        // Each 4_800-frame callback splits into 4096 + 704 frames; timestamps strictly increase.
        for index in 1..<timestamps.count {
            XCTAssertGreaterThan(timestamps[index], timestamps[index - 1])
        }
        XCTAssertEqual(delivery.report().paddingFrames, 0)
        XCTAssertNil(delivery.report().alignmentPaddingFrames)
    }

    func testNegativePeerSkewAndFastCrystalDriftNeverDropSamples() async throws {
        let clock = makeClock()
        // Peer anchors at t = 1.005 s; second source arrives 5 ms earlier (t = 1.000 s).
        XCTAssertEqual(clock.elapsed(hostTime: hostTicks(seconds: 1.005)), 0, accuracy: 1e-9)
        XCTAssertEqual(clock.elapsed(hostTime: hostTicks(seconds: 1.000)), 0, accuracy: 1e-9)

        // +4 ppm fast crystal over 3 hours: delivered slightly ahead of host clock -> 0 dropped, < 50 ms drift.
        var delivered = 0
        let sampleRate = 48_000.0
        let chunkFrames = 4_800
        let totalCallbacks = 3 * 3_600 * 10 // 3 hours in 100 ms steps
        for step in 0..<totalCallbacks {
            let nominalSeconds = Double(step) * 0.1
            // Hardware crystal delivers 4 ppm faster than host clock (host elapsed slightly smaller).
            let hostElapsed = nominalSeconds * (1.0 - 4e-6)
            let plan = try CapturePCMGeometry.delivery(
                elapsed: hostElapsed, sampleRate: sampleRate, delivered: delivered, incoming: chunkFrames)
            XCTAssertEqual(plan.paddingFrameCount, 0)
            delivered = plan.deliveredFrameCount
        }
        let drift = abs((Double(delivered) / sampleRate) - (Double(totalCallbacks) * 0.1 * (1.0 - 4e-6)))
        XCTAssertLessThan(drift, 0.05)
    }

    func testSessionSanitizesBrokenDiagnosticsWithoutDegradingToUnverified() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = BrokenDiagnosticsSource(channel: .system)
        let session = RecordingSession(outputDirectory: root)
        try await session.start(sources: [source])
        let summary = await session.stop()

        let report = try XCTUnwrap(summary.captureReport)
        let channel = try XCTUnwrap(report.channels.first { $0.channel == .system })
        XCTAssertNil(channel.failure)
        XCTAssertEqual(channel.acceptedFrames, 480)
        XCTAssertEqual(channel.writtenFrames, 480)
        XCTAssertNil(channel.discontinuities)
        XCTAssertEqual(channel.discontinuitiesTruncated, true)
        XCTAssertTrue(channel.hasValidCounts)
        XCTAssertTrue(channel.hasValidDiagnostics)
    }

    func testUnnotified250msOverloadDropTriggersPerCallbackJumpDetector() async throws {
        let clock = makeClock()
        let tap = ProcessTapSource()
        tap.bindSessionClock(clock)
        let delivery = CaptureDeliveryBuffer(channel: .system)
        let asbd = monoFloat32ASBD(sampleRate: 48_000)
        let handler = tap.makeInputHandler(format: asbd, targetRate: 48_000, continuation: delivery)

        let step = 512.0 / 48_000.0
        var time: TimeInterval = 0
        for _ in 0..<20 {
            invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 512), hostTime: hostTicks(seconds: time))
            time += step
        }
        // Unnotified 250 ms OS overload dropout with no rate flip or rebuild.
        time += 0.250
        for _ in 0..<10 {
            invokeTapHandler(handler, samples: [Float](repeating: 0.1, count: 512), hostTime: hostTicks(seconds: time))
            time += step
        }

        delivery.finish()
        var totalFrames: Int64 = 0
        for try await chunk in delivery.stream() { totalFrames += Int64(chunk.samples.count) }

        let report = delivery.report(writtenFrames: totalFrames)
        XCTAssertEqual(Double(totalFrames) / 48_000.0, time, accuracy: 0.001)
        XCTAssertEqual(report.discontinuities?.count, 1)
        XCTAssertEqual(report.discontinuities?.first?.reason, .clockJump)
        XCTAssertEqual(Double(report.paddingFrames ?? 0) / 48_000.0, 0.250, accuracy: 0.001)
        XCTAssertFalse(report.requiresAttention)
    }

    func testArmedRebuildReasonTakesPrecedenceOverSimultaneousPerCallbackJump() async throws {
        let clock = makeClock()
        let tap = ProcessTapSource()
        tap.bindSessionClock(clock)
        let delivery = CaptureDeliveryBuffer(channel: .system)
        let asbd = monoFloat32ASBD(sampleRate: 48_000)
        let gen1 = tap.beginCaptureGeneration(reason: nil)
        let handler1 = tap.makeInputHandler(format: asbd, targetRate: 48_000, continuation: delivery, generation: gen1)
        invokeTapHandler(handler1, samples: [Float](repeating: 0.1, count: 512), hostTime: hostTicks(seconds: 0))

        // Arm .processJoined and advance hostTime by 300 ms (also exceeds jump threshold).
        let gen2 = tap.beginCaptureGeneration(reason: .processJoined)
        let handler2 = tap.makeInputHandler(format: asbd, targetRate: 48_000, continuation: delivery, generation: gen2)
        invokeTapHandler(
            handler2,
            samples: [Float](repeating: 0.1, count: 512),
            hostTime: hostTicks(seconds: (512.0 / 48_000.0) + 0.300))

        delivery.finish()
        var totalFrames: Int64 = 0
        for try await chunk in delivery.stream() { totalFrames += Int64(chunk.samples.count) }
        let report = delivery.report(writtenFrames: totalFrames)
        XCTAssertEqual(report.discontinuities?.count, 1)
        XCTAssertEqual(report.discontinuities?.first?.reason, .processJoined)
    }

    func testRepeatedLongOutagesOf5sAnd30sProduceZeroCumulativeDrift() async throws {
        let clock = makeClock()
        let mic = MicrophoneSource()
        mic.bindSessionClock(clock)
        let delivery = CaptureDeliveryBuffer(channel: .microphone)
        var gen = mic.beginCaptureGeneration(reason: nil)
        var tap = mic.makeInputTap(target: 48_000, continuation: delivery, generation: gen)
        let buf = try makeMonoPCMBuffer(sampleRate: 48_000, samples: [Float](repeating: 0.1, count: 4_800))

        var time: TimeInterval = 0
        for _ in 0..<5 {
            tap(buf, AVAudioTime(hostTime: hostTicks(seconds: time)))
            time += 0.1
        }
        // 5 s recovery outage.
        time += 5.0
        gen = mic.beginCaptureGeneration(reason: .recovery)
        tap = mic.makeInputTap(target: 48_000, continuation: delivery, generation: gen)
        for _ in 0..<5 {
            tap(buf, AVAudioTime(hostTime: hostTicks(seconds: time)))
            time += 0.1
        }
        // 30 s route outage.
        time += 30.0
        gen = mic.beginCaptureGeneration(reason: .routeChange)
        tap = mic.makeInputTap(target: 48_000, continuation: delivery, generation: gen)
        for _ in 0..<5 {
            tap(buf, AVAudioTime(hostTime: hostTicks(seconds: time)))
            time += 0.1
        }

        delivery.finish()
        var totalFrames: Int64 = 0
        for try await chunk in delivery.stream() { totalFrames += Int64(chunk.samples.count) }
        let report = delivery.report(writtenFrames: totalFrames)
        XCTAssertEqual(Double(totalFrames) / 48_000.0, time, accuracy: 1e-4)
        XCTAssertEqual(report.discontinuities?.map(\.reason), [.recovery, .routeChange])
        XCTAssertTrue(report.requiresAttention)
    }

    func testEarlierMicStartProcessedAfterSystemKeepsItsOffsetFromTheSessionAnchor() async throws {
        let clock = HostClock(anchorHostTime: hostTicks(seconds: 0)) { Double($0) / Self.ticksPerSecond }
        let mic = MicrophoneSource()
        let tap = ProcessTapSource()
        mic.bindSessionClock(clock)
        tap.bindSessionClock(clock)
        let micBuffer = CaptureDeliveryBuffer(channel: .microphone)
        let tapBuffer = CaptureDeliveryBuffer(channel: .system)
        let micTap = mic.makeInputTap(target: 48_000, continuation: micBuffer)
        let tapHandler = tap.makeInputHandler(
            format: monoFloat32ASBD(sampleRate: 48_000), targetRate: 48_000, continuation: tapBuffer)

        // The system IOProc runs first; the mic buffer that began earlier arrives after it.
        invokeTapHandler(tapHandler, samples: [Float](repeating: 0.3, count: 512), hostTime: hostTicks(seconds: 0.2))
        let micFrames = try makeMonoPCMBuffer(sampleRate: 48_000, samples: [Float](repeating: 0.2, count: 4_096))
        micTap(micFrames, AVAudioTime(hostTime: hostTicks(seconds: 0.1)))

        micBuffer.finish()
        tapBuffer.finish()
        for try await _ in micBuffer.stream() {}
        for try await _ in tapBuffer.stream() {}
        XCTAssertEqual(micBuffer.report().alignmentPaddingFrames, 4_800)
        XCTAssertEqual(tapBuffer.report().alignmentPaddingFrames, 9_600)
    }

    func testSessionAnchorsTheSharedClockBeforeAnySourceStarts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = ClockProbeSource()
        let session = RecordingSession(outputDirectory: root)
        try await session.start(sources: [source])
        _ = await session.stop()

        let (clock, startedAt) = try XCTUnwrap(source.observation)
        XCTAssertGreaterThan(clock.elapsed(hostTime: startedAt), 0)
    }

    func testFramesAcceptedAcrossARetiredGenerationStillAdvanceTheTimeline() throws {
        var state = DeliveryTimelineState()
        let generation = state.beginGeneration(discontinuityReason: nil)
        let prepared = try XCTUnwrap(state.prepare(.init(
            samples: [Float](repeating: 0.1, count: 512), nativeRate: 48_000, targetRate: 48_000,
            muted: false, hostTime: hostTicks(seconds: 0), clock: makeClock(),
            expectedGeneration: generation)))
        // A rebuild retires the generation while the buffer append is in flight.
        state.invalidateGeneration()
        _ = state.beginGeneration(discontinuityReason: .routeChange)
        state.commit(prepared, expectedGeneration: generation)
        XCTAssertEqual(state.samplesDelivered, 512)
    }

    func testSystemCaptureLivenessEmitsNeverStartedOnceWithoutRequestingRecovery() {
        var policy = SystemCaptureLivenessPolicy(configuration: .init(stallAfter: 8, retryEvery: 8))
        policy.markStarted(channels: [.microphone, .system], at: 100)

        XCTAssertEqual(policy.observe(channel: .microphone, at: 107.9), [])
        // At 8 s with zero system frames, emit observational .neverStarted once (no .recoveryDue).
        XCTAssertEqual(
            policy.observe(channel: .microphone, at: 108.0),
            [.neverStarted(channel: .system, secondsWaiting: 8)])
        // Subsequent mic frames do not spam .neverStarted or trigger recovery.
        XCTAssertEqual(policy.observe(channel: .microphone, at: 120.0), [])
        XCTAssertEqual(policy.observe(channel: .microphone, at: 199.9), [])
        // Once system delivers its first frame later, normal monitoring takes over cleanly.
        XCTAssertEqual(policy.observe(channel: .system, at: 200.0), [])
    }

    func testDiarizationWindowCutterConsumesContinuousFileTime() {
        // DiarizationWindowCutter emits windows anchored in exact CAF file time.
        var cutter = DiarizationWindowCutter()
        let oneSecond16k = [Float](repeating: 0.1, count: 16_000)
        var windows: [DiarizationWindowCutter.Window] = []
        for second in 0..<10 {
            windows += cutter.accept(oneSecond16k, at: 248.0 + Double(second), sourceDuration: 1.0)
        }
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows[0].start, 248.0, accuracy: 1e-6)
    }
}

private final class BrokenDiagnosticsSource: CaptureReportingSource, Sendable {
    let channel: AudioChannel
    init(channel: AudioChannel) { self.channel = channel }

    var captureReport: CaptureChannelReport {
        CaptureChannelReport(
            channel: channel,
            acceptedFrames: 480,
            paddingFrames: 0,
            rejectedFrames: 0,
            sampleRate: 48_000,
            // Deliberately invalid: 100-frame discontinuity does not match paddingFrames == 0.
            discontinuities: [CaptureDiscontinuity(startFrame: 0, frameCount: 100, reason: .clockJump)])
    }

    func setCaptureFailureHandler(_ handler: @escaping @Sendable () -> Void) {}

    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(AudioChunk(
                channel: channel,
                samples: [Float](repeating: 0.1, count: 480),
                sampleRate: 48_000,
                timestamp: 0))
            continuation.finish()
        }
    }

    func stop() async {}
}

private final class ClockProbeSource: SessionClockAwareAudioCaptureSource, Sendable {
    let channel: AudioChannel = .microphone
    private let state = OSAllocatedUnfairLock<(clock: HostClock?, startedAt: UInt64?)>(
        initialState: (nil, nil))

    var observation: (HostClock, UInt64)? {
        state.withLock { value in
            guard let clock = value.clock, let startedAt = value.startedAt else { return nil }
            return (clock, startedAt)
        }
    }

    func bindSessionClock(_ clock: HostClock) { state.withLock { $0.clock = clock } }

    func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        state.withLock { $0.startedAt = mach_absolute_time() }
        return AsyncThrowingStream { $0.finish() }
    }

    func stop() async {}
}
