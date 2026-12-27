#if os(macOS)
import AudioToolbox
import AVFAudio
import CoreAudio
import Foundation
import PortavozCore
import os

/// Captures the audio *output* of specific processes (or all of them) via a
/// Core Audio process tap on a private aggregate device.
///
/// This is how Portavoz hears "the meeting" without a virtual driver: tap
/// only Zoom/Meet/Teams, so unrelated audio (music, notifications) never
/// contaminates the transcript. First use triggers the system's audio
/// recording permission prompt (`NSAudioCaptureUsageDescription` in app builds).
///
/// **Output-device changes mid-recording** (Mac speakers → headphones): the
/// tap/aggregate is bound to the default output at creation time and goes
/// silent when the user switches output. We listen for
/// `kAudioHardwarePropertyDefaultOutputDevice` and rebuild the graph on the
/// new output, keeping the SAME stream; the downtime is padded with silence
/// so the system channel stays aligned with the mic channel (mirrors
/// `MicrophoneSource`'s input-change resilience).
///
/// `@unchecked Sendable`: Core Audio object IDs are plain integers; mutable
/// state is owned by `start()`/`stop()` and the serialized IO/rebuild queues.
public final class ProcessTapSource: RecoverableAudioCaptureSource,
    CaptureReportingSource,
    SessionClockAwareAudioCaptureSource,
    @unchecked Sendable {
    public let channel: AudioChannel = .system

    private var processIDs: [pid_t]
    /// Read only before Start or from `rebuildQueue`.
    var capturedProcessIDs: [pid_t] { processIDs }
    private var excludedProcessIDs: [pid_t]
    private let processDiscovery: (@Sendable () -> [pid_t])?
    private let addedProcessIDsLock = OSAllocatedUnfairLock<[Int32]>(initialState: [])
    private let ioQueue = DispatchQueue(label: "app.portavoz.tap-io")
    private let rebuildQueue = DispatchQueue(label: "app.portavoz.tap-rebuild")
    private let sessionClock = OSAllocatedUnfairLock<HostClock>(initialState: HostClock())

    /// Process objects the tap holds or is being rebuilt to hold, so each one
    /// triggers at most one rebuild.
    private var tappedObjects: Set<AudioObjectID> = []
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let delivery = CaptureDeliveryBuffer(channel: .system)
    private var continuation: CaptureDeliveryBuffer?
    private let failureHandler = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    public var captureReport: CaptureChannelReport {
        let base = delivery.report()
        let added = addedProcessIDsLock.withLock { $0 }
        guard !added.isEmpty else { return base }
        return CaptureChannelReport(
            channel: base.channel,
            acceptedFrames: base.acceptedFrames,
            paddingFrames: base.paddingFrames,
            rejectedFrames: base.rejectedFrames,
            writtenFrames: base.writtenFrames,
            failure: base.failure,
            publicationFailed: base.publicationFailed,
            addedProcessIDs: added,
            sampleRate: base.sampleRate,
            alignmentPaddingFrames: base.alignmentPaddingFrames,
            discontinuities: base.discontinuities,
            discontinuitiesTruncated: base.discontinuitiesTruncated)
    }

    func bindSessionClock(_ clock: HostClock) {
        sessionClock.withLock { $0 = clock }
    }

    public func setCaptureFailureHandler(_ handler: @escaping @Sendable () -> Void) {
        failureHandler.withLock { $0 = handler }
    }

    private func observeDeliveryFailure() {
        delivery.setFailureHandler { [weak self] in
            guard let self else { return }
            self.failureHandler.withLock { $0 }?()
            // Never mutate the hardware graph from its realtime callback.
            self.rebuildQueue.async { [weak self] in self?.stopOnRebuildQueue() }
        }
    }
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var processPollTimer: DispatchSourceTimer?
    private var routeTransitions = AudioRouteTransitionGate()
    private var pendingRebuildReason: CaptureDiscontinuityReason?
    private var testRebuildScheduler: (@Sendable (@escaping @Sendable () -> Void) -> Void)?
    private var testRebuildHandler: (@Sendable (CaptureDiscontinuityReason?) -> Void)?
    /// Rate of the first graph; the stream promises this rate for its whole
    /// life, so a rebuild on a device with a different rate gets resampled.
    private var streamSampleRate: Double = 0
    /// Generation-fenced timeline and resampling state. Touched from the IO
    /// thread and rebuild queue; never held across delivery buffer append.
    private let deliveredLock = NSLock()
    private var timeline = DeliveryTimelineState()

    /// - Parameters:
    ///   - processIDs: PIDs whose output to capture. Empty captures every
    ///     process (global tap) — prefer per-app taps in product code.
    ///   - processDiscovery: the selected apps' processes registered with Core
    ///     Audio right now, so one that registers after Start can join.
    public init(
        processIDs: [pid_t] = [],
        processDiscovery: (@Sendable () -> [pid_t])? = nil
    ) {
        self.processIDs = processIDs
        excludedProcessIDs = []
        self.processDiscovery = processDiscovery
    }

    /// A global tap that leaves out `excludedProcessIDs` (for example chat
    /// apps that are not in a call). PIDs that have exited are skipped.
    public init(globalExcludingProcessIDs excludedProcessIDs: [pid_t]) {
        processIDs = []
        self.excludedProcessIDs = excludedProcessIDs
        processDiscovery = nil
    }

    public func start() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        try await withCheckedThrowingContinuation { completion in
            rebuildQueue.async { [self] in
                do {
                    completion.resume(returning: try startOnRebuildQueue())
                } catch {
                    completion.resume(throwing: error)
                }
            }
        }
    }

    /// Owns every mutable Core Audio graph identifier on `rebuildQueue`.
    private func startOnRebuildQueue() throws -> AsyncThrowingStream<AudioChunk, Error> {
        guard delivery.isAccepting, continuation == nil else {
            throw CaptureDeliveryFailure(cause: .sourceFailed)
        }
        observeDeliveryFailure()
        let stream = delivery.stream()
        let continuation = delivery
        self.continuation = continuation
        routeTransitions.activate()
        do {
            try buildGraph()
        } catch {
            // Core Audio setup is multi-step; any throw after creating a tap,
            // aggregate device, or IOProc must release the partial graph
            // before the caller retries.
            routeTransitions.deactivate()
            pendingRebuildReason = nil
            removeOutputDeviceListener()
            removeProcessListListener()
            destroyGraph()
            continuation.finish()
            self.continuation = nil
            throw error
        }
        installOutputDeviceListener()
        installProcessListListenerIfNeeded()
        // Catch helpers spawned between prepare() and listener installation.
        handleProcessListChanged()
        return stream
    }

    // Construye tap + aggregate device + IOProc de Core Audio; secuencia
    // long imperative sequence against the C API. Splitting remains technical debt.
    /// Creates the tap + aggregate + IOProc against the CURRENT default
    /// output and starts it, yielding into `self.continuation`. On the first
    /// build it pins `streamSampleRate`; later builds resample to it.
    private func buildGraph() throws {
        let reason = pendingRebuildReason
        let generation = beginCaptureGeneration(reason: reason)
        guard let continuation else { return }

        // Preserve explicit per-app isolation: if specific meeting PIDs were
        // requested and none resolve (e.g., the call app exited or restarted),
        // fail closed instead of silently widening into a global Mac tap.
        let objects = processIDs.compactMap(Self.processObject(for:))
        let description: CATapDescription
        switch try Self.resolveTapScope(
            requestedProcessIDs: processIDs,
            resolvedObjects: objects,
            excludedObjects: excludedProcessIDs.compactMap(Self.processObject(for:))) {
        case .global(let excluded):
            tappedObjects = []
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        case .processes(let resolved):
            tappedObjects = Set(resolved)
            description = CATapDescription(stereoMixdownOfProcesses: resolved)
        }
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "AudioHardwareCreateProcessTap")
        tapID = tap

        let format = try Self.tapStreamFormat(tapID: tap)
        guard CapturePCMGeometry.isUsable(sampleRate: format.mSampleRate), format.mChannelsPerFrame > 0 else {
            throw AudioCaptureError.unsupportedFormat
        }
        if streamSampleRate == 0 { streamSampleRate = format.mSampleRate }

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Portavoz Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        try check(
            AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregate),
            "AudioHardwareCreateAggregateDevice"
        )
        aggregateID = aggregate

        let targetRate = streamSampleRate
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(
            &procID, aggregate, ioQueue,
            makeInputHandler(
                format: format,
                targetRate: targetRate,
                continuation: continuation,
                generation: generation))
        try check(status, "AudioDeviceCreateIOProcIDWithBlock")
        ioProcID = procID
        try check(AudioDeviceStart(aggregate, procID), "AudioDeviceStart")
        pendingRebuildReason = nil
    }

    /// Rebuilds the tap graph on the new default output. Runs serialized so a
    /// burst of change notifications can't race; retries shortly if the new
    /// device isn't ready yet.
    private func requestRebuild(reason: CaptureDiscontinuityReason) {
        rebuildQueue.async { [weak self] in
            self?.requestRebuildOnRebuildQueue(reason: reason)
        }
    }

    private func scheduleRebuild(
        ticket: AudioRouteTransitionGate.Ticket,
        delay: TimeInterval
    ) {
        let work: @Sendable () -> Void = { [weak self] in
            guard
                let self,
                self.continuation != nil,
                self.routeTransitions.admits(ticket)
            else {
                return
            }
            if let testRebuildHandler = self.testRebuildHandler {
                let reason = self.pendingRebuildReason
                self.pendingRebuildReason = nil
                testRebuildHandler(reason)
                return
            }
            self.destroyGraph()
            do {
                try self.buildGraph()
            } catch {
                self.destroyGraph()
                if self.routeTransitions.recordRetry(for: ticket) {
                    self.scheduleRebuild(
                        ticket: ticket,
                        delay: AudioRouteTransitionTiming.retryDelay
                    )
                } else {
                    self.pendingRebuildReason = nil
                    self.continuation?.finish(failure: .sourceFailed)
                }
            }
        }
        if let testRebuildScheduler {
            testRebuildScheduler(work)
        } else {
            rebuildQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    enum TapScope: Equatable {
        case global(excluding: [AudioObjectID])
        case processes([AudioObjectID])
    }

    static func resolveTapScope(
        requestedProcessIDs: [pid_t],
        resolvedObjects: [AudioObjectID],
        excludedObjects: [AudioObjectID] = []
    ) throws -> TapScope {
        if requestedProcessIDs.isEmpty {
            return .global(excluding: excludedObjects)
        }
        guard !resolvedObjects.isEmpty else {
            throw AudioCaptureError.targetProcessesUnavailable
        }
        return .processes(resolvedObjects)
    }

    /// Best-effort recovery requested after the writer observes that this tap
    /// stopped delivering frames while the microphone remains alive. The
    /// serialized rebuild queue preserves the current stream and its timeline.
    public func requestRecovery() async {
        requestRebuild(reason: .recovery)
    }

    /// Switches a live per-process tap to global system capture, without
    /// `excluded`, and keeps the recording and the microphone running.
    public func switchToGlobalCapture(excluding excluded: [pid_t]) async {
        await withCheckedContinuation { done in
            rebuildQueue.async { [weak self] in
                guard let self else {
                    done.resume()
                    return
                }
                self.switchToGlobalCaptureOnRebuildQueue(excluding: excluded)
                done.resume()
            }
        }
    }

    func switchToGlobalCaptureOnRebuildQueue(excluding excluded: [pid_t]) {
        dispatchPrecondition(condition: .onQueue(rebuildQueue))
        processIDs = []
        excludedProcessIDs = excluded
        removeProcessListListener()
        if continuation != nil {
            requestRebuildOnRebuildQueue(reason: .globalSwitch)
        }
    }

    /// Makes `discovered` the captured set, which also forgets processes that
    /// exited before macOS reuses their PID. Returns, and records for the capture
    /// report, the ones missing from the live tap. Compares Core Audio objects,
    /// not PIDs: an app open at Start may register with Core Audio only later.
    func adoptDiscoveredProcesses(
        _ discovered: [pid_t],
        object: (pid_t) -> AudioObjectID?
    ) -> [pid_t] {
        let current = Set(discovered.filter { $0 > 0 }).sorted()
        // An empty set would mean a global tap.
        guard !processIDs.isEmpty, !current.isEmpty else { return [] }
        processIDs = current
        let added = current.filter { pid in
            object(pid).map { tappedObjects.insert($0).inserted } ?? false
        }
        addedProcessIDsLock.withLock { recorded in
            recorded += added.map { Int32($0) }.filter { !recorded.contains($0) }
        }
        return added
    }

    private func handleProcessListChanged() {
        handleProcessListChanged(object: Self.processObject(for:))
    }

    func handleProcessListChanged(object: (pid_t) -> AudioObjectID?) {
        dispatchPrecondition(condition: .onQueue(rebuildQueue))
        guard routeTransitions.isActive, let processDiscovery, !processIDs.isEmpty else { return }
        if !adoptDiscoveredProcesses(processDiscovery(), object: object).isEmpty {
            requestRebuildOnRebuildQueue(reason: .processJoined)
        }
    }

    private func installProcessListListenerIfNeeded() {
        guard processListListener == nil, processDiscovery != nil, !processIDs.isEmpty else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleProcessListChanged()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, rebuildQueue, listener)
        if status == noErr { processListListener = listener }
        startProcessPollTimerIfNeeded()
    }

    private func startProcessPollTimerIfNeeded() {
        guard processPollTimer == nil, processDiscovery != nil, !processIDs.isEmpty else { return }
        let timer = DispatchSource.makeTimerSource(queue: rebuildQueue)
        timer.schedule(deadline: .now() + .seconds(3), repeating: .seconds(3))
        timer.setEventHandler { [weak self] in
            self?.handleProcessListChanged()
        }
        timer.resume()
        processPollTimer = timer
    }

    private func removeProcessListListener() {
        processPollTimer?.cancel()
        processPollTimer = nil
        guard let listener = processListListener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, rebuildQueue, listener)
        processListListener = nil
    }

    private func installOutputDeviceListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.requestRebuildOnRebuildQueue(reason: .routeChange)
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, rebuildQueue, listener)
        if status == noErr { outputListener = listener }
    }

    private func removeOutputDeviceListener() {
        guard let outputListener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, rebuildQueue, outputListener)
        self.outputListener = nil
    }

    /// Tears down tap/aggregate/IOProc WITHOUT ending the stream — used
    /// between rebuilds so the consumer and file keep going.
    private func destroyGraph() {
        invalidateCaptureGeneration()
        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            if let procID = ioProcID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        ioProcID = nil
    }

    public func stop() async {
        await withCheckedContinuation { completion in
            rebuildQueue.async { [self] in
                stopOnRebuildQueue()
                completion.resume()
            }
        }
    }

    private func stopOnRebuildQueue() {
        routeTransitions.deactivate()
        pendingRebuildReason = nil
        removeOutputDeviceListener()
        removeProcessListListener()
        destroyGraph()
        continuation?.finish()
        continuation = nil
        failureHandler.withLock { $0 = nil }
    }
}

// MARK: - Rebuild policy & testing hooks

extension ProcessTapSource {
    static func rebuildPriority(for reason: CaptureDiscontinuityReason) -> Int {
        switch reason {
        case .recovery: 4
        case .globalSwitch: 3
        case .routeChange: 2
        case .processJoined: 1
        case .initialOffset, .clockJump, .unknown: 0
        }
    }

    static func mergedRebuildReason(
        current: CaptureDiscontinuityReason?,
        incoming: CaptureDiscontinuityReason
    ) -> CaptureDiscontinuityReason {
        guard let current else { return incoming }
        return rebuildPriority(for: current) > rebuildPriority(for: incoming) ? current : incoming
    }

    static func shouldRescheduleRebuild(
        current: CaptureDiscontinuityReason?,
        incoming: CaptureDiscontinuityReason
    ) -> Bool {
        !(incoming == .processJoined
            && current.map { rebuildPriority(for: $0) > rebuildPriority(for: .processJoined) } ?? false)
    }

    static func rebuildDelay(for reason: CaptureDiscontinuityReason) -> TimeInterval {
        reason == .processJoined
            ? AudioRouteTransitionTiming.processJoinSettleDelay
            : AudioRouteTransitionTiming.settleDelay
    }

    func requestRebuildOnRebuildQueue(reason: CaptureDiscontinuityReason) {
        dispatchPrecondition(condition: .onQueue(rebuildQueue))
        guard Self.shouldRescheduleRebuild(
            current: pendingRebuildReason,
            incoming: reason
        ) else {
            return
        }
        guard let ticket = routeTransitions.request() else {
            return
        }
        pendingRebuildReason = Self.mergedRebuildReason(
            current: pendingRebuildReason,
            incoming: reason)
        scheduleRebuild(
            ticket: ticket,
            delay: Self.rebuildDelay(for: reason)
        )
    }

    func runOnRebuildQueueForTesting(
        scheduler: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
        onRebuild: @escaping @Sendable (CaptureDiscontinuityReason?) -> Void,
        body: () -> Void
    ) {
        rebuildQueue.sync {
            continuation = delivery
            routeTransitions.activate()
            testRebuildScheduler = scheduler
            testRebuildHandler = onRebuild
            body()
        }
    }

    func enqueueOnRebuildQueueForTesting(_ block: @escaping @Sendable () -> Void) {
        rebuildQueue.async(execute: block)
    }

    func drainRebuildQueueForTesting() {
        rebuildQueue.sync {}
    }
}

// MARK: - Core Audio plumbing

extension ProcessTapSource {
    @discardableResult
    func beginCaptureGeneration(reason: CaptureDiscontinuityReason?) -> UInt64 {
        deliveredLock.lock()
        defer { deliveredLock.unlock() }
        return timeline.beginGeneration(discontinuityReason: reason)
    }

    /// Exact Core Audio IOProc callback extracted for deterministic testing
    /// without hardware tap permissions.
    func makeInputHandler(
        format: AudioStreamBasicDescription,
        targetRate: Double,
        continuation: CaptureDeliveryBuffer,
        generation: UInt64? = nil
    ) -> AudioDeviceIOBlock {
        let nativeRate = format.mSampleRate
        let clock = sessionClock.withLock { $0 }
        let callbackGeneration: UInt64
        if let generation {
            callbackGeneration = generation
        } else {
            deliveredLock.lock()
            callbackGeneration = timeline.generation
            deliveredLock.unlock()
        }
        return { [weak self] _, inputData, inputTime, _, _ in
            guard let self, continuation.isAccepting else { return }
            let prepared: DeliveryTimelineState.PreparedDelivery?
            do {
                let samples = try Downmix.mono(fromBufferList: inputData, format: format) { frames in
                    try continuation.admitNativeFrames(frames, sourceRate: nativeRate, targetRate: targetRate)
                }
                guard !samples.isEmpty else { return }
                let stamp = inputTime.pointee
                let validHostTime: UInt64? = (stamp.mFlags.contains(.hostTimeValid) && stamp.mHostTime > 0)
                    ? stamp.mHostTime : nil
                prepared = try self.prepareDelivery(.init(
                    samples: samples,
                    nativeRate: nativeRate,
                    targetRate: targetRate,
                    muted: false,
                    hostTime: validHostTime,
                    clock: clock,
                    expectedGeneration: callbackGeneration))
            } catch Downmix.InputError.unavailable {
                // Disabled native input keeps its stream/route recovery alive.
                return
            } catch let failure as CaptureDeliveryFailure {
                continuation.finish(failure: failure.cause)
                return
            } catch {
                continuation.finish(failure: .invalidFormat)
                return
            }
            guard let prepared else { return }
            if continuation.append(
                samples: prepared.samples,
                rate: targetRate,
                plan: prepared.plan,
                discontinuityReason: prepared.reason
            ) {
                self.commitDelivery(prepared, generation: callbackGeneration)
            }
        }
    }
}

private extension ProcessTapSource {
    func invalidateCaptureGeneration() {
        deliveredLock.lock()
        timeline.invalidateGeneration()
        deliveredLock.unlock()
    }

    func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw AudioCaptureError.coreAudioError(operation: operation, status: status)
        }
    }

    func prepareDelivery(
        _ callback: DeliveryTimelineState.IncomingCallback
    ) throws -> DeliveryTimelineState.PreparedDelivery? {
        deliveredLock.lock()
        defer { deliveredLock.unlock() }
        return try timeline.prepare(callback)
    }

    func commitDelivery(
        _ prepared: DeliveryTimelineState.PreparedDelivery,
        generation: UInt64
    ) {
        deliveredLock.lock()
        timeline.commit(prepared, expectedGeneration: generation)
        deliveredLock.unlock()
    }

    /// Translates a POSIX PID into the Core Audio process object that taps target.
    static func processObject(for pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &qualifier) { qualifierPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<pid_t>.size),
                qualifierPointer,
                &size,
                &object
            )
        }
        guard status == noErr, object != AudioObjectID(kAudioObjectUnknown) else {
            return nil
        }
        return object
    }

    static func tapStreamFormat(tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else {
            throw AudioCaptureError.coreAudioError(operation: "kAudioTapPropertyFormat", status: status)
        }
        return format
    }
}
#endif
