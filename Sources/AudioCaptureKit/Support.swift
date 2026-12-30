import AVFAudio
import Foundation
import PortavozCore
import Synchronization

public enum AudioCaptureError: Error, Sendable {
    case noInputDevice
    case targetProcessesUnavailable
    case coreAudioError(operation: String, status: Int32)
    case unsupportedFormat
    case invalidCaptureFile(String)
    case captureDestinationExists(String)
    case nonAtomicCapturePublication(String)
    case captureWriterClosed
}

enum AudioRouteTransitionTiming {
    /// Leaves AVFAudio/Core Audio's internal route callback and lets the new
    /// hardware route settle before constructing its replacement graph.
    static let settleDelay: TimeInterval = 0.15

    /// An app that opens mid-recording registers several processes in a row;
    /// waiting for them costs one gap instead of one each.
    static let processJoinSettleDelay: TimeInterval = 0.5

    /// Keeps the capture stream alive while a transient route has no usable
    /// input/output yet, without spinning on the graph queue.
    static let retryDelay: TimeInterval = 0.5

    /// Bounds consecutive route-recovery retries (~5 s) so a revoked permission
    /// or vanished device surfaces a channel failure instead of spinning silently.
    static let maxRetries = 10
}

/// Invalidates stale audio-graph work when route notifications arrive in
/// bursts or after capture has stopped.
///
/// The owner serializes mutations on its graph queue. Every new request gets a
/// later ticket; delayed work may proceed only while its ticket is still the
/// newest request in the active capture generation.
struct AudioRouteTransitionGate: Sendable {
    struct Ticket: Equatable, Sendable {
        fileprivate let generation: UInt64
    }

    private var generation: UInt64 = 0
    private var retries = 0
    private(set) var isActive = false

    mutating func activate() {
        generation &+= 1
        retries = 0
        isActive = true
    }

    mutating func request() -> Ticket? {
        guard isActive else { return nil }
        generation &+= 1
        retries = 0
        return Ticket(generation: generation)
    }

    func admits(_ ticket: Ticket) -> Bool {
        isActive && ticket.generation == generation
    }

    /// Consumes one retry slot for `ticket`. Returns `false` once the bounded
    /// limit is exhausted so callers terminate the failed stream explicitly.
    mutating func recordRetry(
        for ticket: Ticket,
        maxRetries: Int = AudioRouteTransitionTiming.maxRetries
    ) -> Bool {
        guard admits(ticket), retries < maxRetries else { return false }
        retries += 1
        return true
    }

    mutating func deactivate() {
        generation &+= 1
        retries = 0
        isActive = false
    }
}

/// Converts Core Audio host times into seconds elapsed since the anchor:
/// the given host time, or else the first valid callback. `RecordingSession`
/// anchors before any source starts, so a channel whose callback lands late
/// but whose audio started earlier still keeps its true offset.
final class HostClock: Sendable {
    private let start: Mutex<UInt64>
    private let toSeconds: @Sendable (UInt64) -> TimeInterval

    init(
        anchorHostTime: UInt64 = 0,
        hostTimeToSeconds: @escaping @Sendable (UInt64) -> TimeInterval = {
            AVAudioTime.seconds(forHostTime: $0)
        }
    ) {
        start = Mutex(anchorHostTime)
        toSeconds = hostTimeToSeconds
    }

    func elapsed(hostTime: UInt64) -> TimeInterval {
        guard hostTime > 0 else { return 0 }
        let anchor = start.withLock { current -> UInt64 in
            if current == 0 { current = hostTime }
            return current
        }
        guard hostTime >= anchor else { return 0 }
        // Subtract integer ticks before converting to Double to avoid
        // mantissa loss after long Mac uptime.
        return toSeconds(hostTime - anchor)
    }
}

/// Generation-fenced timeline and resampling state shared by capture sources
/// behind their per-source lock. Never held across `CaptureDeliveryBuffer.append`.
struct DeliveryTimelineState {
    struct IncomingCallback {
        let samples: [Float]
        let nativeRate: Double
        let targetRate: Double
        let muted: Bool
        let hostTime: UInt64?
        let clock: HostClock
        let expectedGeneration: UInt64
    }

    struct PreparedDelivery {
        let samples: [Float]
        let plan: CapturePCMGeometry.Delivery
        let reason: CaptureDiscontinuityReason?
        let hasValidHostTime: Bool
        let callbackEndSeconds: TimeInterval
        let nativeRate: Double
        let nativeDuration: TimeInterval
    }

    var generation: UInt64 = 0
    var samplesDelivered = 0
    var resampler = LinearResampler()
    var pendingDiscontinuity: CaptureDiscontinuityReason?
    var lastNativeRate: Double?
    var lastCallbackEndSeconds: TimeInterval?
    var lastNativeDuration: TimeInterval = 0

    mutating func invalidateGeneration() {
        generation &+= 1
    }

    mutating func beginGeneration(discontinuityReason: CaptureDiscontinuityReason?) -> UInt64 {
        generation &+= 1
        resampler.reset()
        if samplesDelivered > 0, let discontinuityReason {
            armDiscontinuity(discontinuityReason)
        }
        return generation
    }

    mutating func armDiscontinuity(_ reason: CaptureDiscontinuityReason) {
        if pendingDiscontinuity == .recovery { return }
        pendingDiscontinuity = reason
    }

    mutating func prepare(_ callback: IncomingCallback) throws -> PreparedDelivery? {
        guard generation == callback.expectedGeneration else { return nil }
        let nativeDuration = Double(callback.samples.count) / callback.nativeRate
        let hasValidHostTime = callback.hostTime != nil
        let elapsed: TimeInterval
        if let hostTime = callback.hostTime {
            elapsed = callback.clock.elapsed(hostTime: hostTime)
        } else {
            elapsed = lastCallbackEndSeconds ?? (Double(samplesDelivered) / callback.targetRate)
        }
        let (mode, reason) = reconcilePolicy(
            hasValidHostTime: hasValidHostTime,
            elapsed: elapsed,
            nativeRate: callback.nativeRate)
        if callback.muted { resampler.discardCarriedSample() }
        let resampled = try resampler.resample(
            callback.samples, from: callback.nativeRate, to: callback.targetRate)
        let geometryElapsed = hasValidHostTime ? elapsed : (Double(samplesDelivered) / callback.targetRate)
        let plan = try CapturePCMGeometry.delivery(
            elapsed: geometryElapsed,
            sampleRate: callback.targetRate,
            delivered: samplesDelivered,
            incoming: resampled.count,
            mode: mode)
        return PreparedDelivery(
            samples: resampled,
            plan: plan,
            reason: plan.paddingFrameCount > 0 ? reason : nil,
            hasValidHostTime: hasValidHostTime,
            callbackEndSeconds: elapsed + nativeDuration,
            nativeRate: callback.nativeRate,
            nativeDuration: nativeDuration)
    }

    mutating func commit(_ prepared: PreparedDelivery, expectedGeneration: UInt64) {
        // The buffer already holds these frames, even when a rebuild retired
        // their generation between prepare and commit.
        samplesDelivered += prepared.plan.paddingFrameCount + prepared.samples.count
        guard generation == expectedGeneration else { return }
        if prepared.hasValidHostTime {
            pendingDiscontinuity = nil
        }
        lastNativeRate = prepared.nativeRate
        lastCallbackEndSeconds = prepared.callbackEndSeconds
        lastNativeDuration = prepared.nativeDuration
    }

    private func reconcilePolicy(
        hasValidHostTime: Bool,
        elapsed: TimeInterval,
        nativeRate: Double
    ) -> (CapturePCMGeometry.ReconcileMode, CaptureDiscontinuityReason?) {
        guard hasValidHostTime else { return (.steadyState, nil) }
        if samplesDelivered == 0 {
            return (.initialAlignment(toleranceSeconds: 0.02), .initialOffset)
        }
        if let armed = pendingDiscontinuity {
            return (.afterDiscontinuity(toleranceSeconds: 0.02), armed)
        }
        if let lastNativeRate, lastNativeRate != nativeRate {
            return (.afterDiscontinuity(toleranceSeconds: 0.02), .routeChange)
        }
        if let lastCallbackEndSeconds,
           elapsed - lastCallbackEndSeconds > max(0.02, 2.0 * lastNativeDuration) {
            return (.afterDiscontinuity(toleranceSeconds: 0.02), .clockJump)
        }
        return (.steadyState, .clockJump)
    }
}

/// Linear resampling that keeps its fractional position across buffers.
///
/// Flooring each callback's output count independently drops the remainder
/// every time: 4096 frames at 44.1 kHz into 48 kHz should yield about 4458.23 and
/// yields 4458, accumulating drift. Delivery accounting eventually injects
/// a half-second silence pad to catch up. This
/// carries the phase — and the previous buffer's last sample, so interpolation
/// spans the boundary — which keeps the output aligned with the host clock.
///
/// Not thread-safe: each capture source owns one behind its own lock.
struct LinearResampler {
    private var converter = StreamingLinearResampler()

    mutating func reset() {
        converter.reset()
    }

    /// Mute must discard prior voice without changing the timeline's phase.
    mutating func discardCarriedSample() {
        converter.discardCarriedSample()
    }

    mutating func resample(
        _ samples: [Float],
        from source: Double,
        to target: Double
    ) throws -> [Float] {
        let geometry = try CapturePCMGeometry.resampling(
            inputCount: samples.count, source: source, target: target)
        guard !samples.isEmpty else { return [] }
        let output: [Float]
        do {
            output = try converter.resample(
                samples, from: source, to: target,
                maximumOutputSamples: geometry.frameCount
                    + CaptureDeliveryBuffer.streamingCarryFrames)
        } catch {
            throw AudioCaptureError.unsupportedFormat
        }
        _ = try CapturePCMGeometry.nativeFrameCount(output.count)
        return output
    }
}
