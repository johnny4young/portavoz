import DiarizationKit
import Foundation
import PortavozCore
import StorageKit

public enum StartRecordingCaptureMode: String, Sendable {
    case automatic
    case meetingApps
    case system
}

/// Platform preferences sampled once before a recording attempt begins.
public struct StartRecordingPreferencesSnapshot: Sendable {
    public let titleTemplate: String
    public let titleLocaleIdentifier: String
    public let transcriptLanguage: TranscriptLanguagePolicy
    public let vocabulary: [String]
    public let preferredInputDeviceID: String?
    public let captureMode: StartRecordingCaptureMode

    public init(
        titleTemplate: String,
        titleLocaleIdentifier: String,
        transcriptLanguage: TranscriptLanguagePolicy,
        vocabulary: [String],
        preferredInputDeviceID: String?,
        captureMode: StartRecordingCaptureMode
    ) {
        self.titleTemplate = titleTemplate
        self.titleLocaleIdentifier = titleLocaleIdentifier
        self.transcriptLanguage = transcriptLanguage
        self.vocabulary = vocabulary
        self.preferredInputDeviceID = preferredInputDeviceID
        self.captureMode = captureMode
    }
}

public protocol StartRecordingPreferences: Sendable {
    func startRecordingPreferences() async -> StartRecordingPreferencesSnapshot
}

public typealias StartRecordingCaptionHandler =
    @Sendable (TranscriptSegment) async -> Void
public typealias StartRecordingChunkHandler =
    @Sendable (AudioChunk) -> Void
public typealias StartRecordingLevelHandler =
    @Sendable (PersistedAudioLevel) -> Void
public typealias StartRecordingHealthHandler =
    @Sendable (RecordingCaptureHealthEvent) -> Void

/// Dynamic availability of the active recording's live caption lanes. Audio
/// capture never waits for these states: durable post-capture transcription
/// remains the recovery authority for any audio recorded before attachment.
public enum StartRecordingLiveTranscriptionEvent: Equatable, Sendable {
    case preparing
    case available
    case failed
}

public typealias StartRecordingLiveTranscriptionHandler =
    @Sendable (StartRecordingLiveTranscriptionEvent) -> Void

/// Live callbacks stay presentation-owned while the runtime owns stream
/// setup and teardown. ApplicationKit never receives a concrete audio source.
public struct StartRecordingLiveCallbacks: Sendable {
    public let caption: StartRecordingCaptionHandler
    public let chunk: StartRecordingChunkHandler
    public let level: StartRecordingLevelHandler
    public let health: StartRecordingHealthHandler
    public let liveTranscription: StartRecordingLiveTranscriptionHandler

    public init(
        caption: @escaping StartRecordingCaptionHandler = { _ in },
        chunk: @escaping StartRecordingChunkHandler = { _ in },
        level: @escaping StartRecordingLevelHandler = { _ in },
        health: @escaping StartRecordingHealthHandler = { _ in },
        liveTranscription: @escaping StartRecordingLiveTranscriptionHandler = { _ in }
    ) {
        self.caption = caption
        self.chunk = chunk
        self.level = level
        self.health = health
        self.liveTranscription = liveTranscription
    }
}

/// The microphone a recording opened, as the live stage names it. The
/// session reports the name once capture runs and after every device change.
public struct StartRecordingMicrophone: Equatable, Sendable {
    public let name: String?
    /// Raw capture that leaves voice processing to the meeting app.
    public let isCallSafe: Bool

    public init(name: String? = nil, isCallSafe: Bool) {
        self.name = name
        self.isCallSafe = isCallSafe
    }
}

/// Structural sources selected by the platform runtime after mic preparation.
/// Model readiness is evidence, never a gate for starting audio capture.
public struct StartRecordingPreparedRuntime: Sendable {
    public let channels: [AudioChannel]
    public let tappedMeetingApps: [String]
    public let liveTranscriptionAvailable: Bool
    public let microphone: StartRecordingMicrophone?

    public init(
        channels: [AudioChannel],
        tappedMeetingApps: [String] = [],
        liveTranscriptionAvailable: Bool = true,
        microphone: StartRecordingMicrophone? = nil
    ) {
        self.channels = channels
        self.tappedMeetingApps = tappedMeetingApps
        self.liveTranscriptionAvailable = liveTranscriptionAvailable
        self.microphone = microphone
    }
}

public struct StartRecordingCaptureRequest: Sendable {
    public let meetingID: MeetingID
    public let audioDirectory: String
    public let languageHint: String?
    public let vocabulary: [String]
    public let callbacks: StartRecordingLiveCallbacks

    public init(
        meetingID: MeetingID,
        audioDirectory: String,
        languageHint: String?,
        vocabulary: [String],
        callbacks: StartRecordingLiveCallbacks
    ) {
        self.meetingID = meetingID
        self.audioDirectory = audioDirectory
        self.languageHint = languageHint
        self.vocabulary = vocabulary
        self.callbacks = callbacks
    }
}

/// Opaque active capture returned to presentation. Its implementation owns
/// the concrete session, transcription feeds, microphone, and one voiceprint
/// future shared by live diarization and durable Stop.
public protocol StartRecordingSession: Sendable {
    func stop() async -> StopRecordingCapture
    func voiceprint() async -> Voiceprint?
    func cancelVoiceprintRead() async
    func setMicrophoneMuted(_ value: Bool)
    /// Names the input the capture has open now and after each device change.
    func setMicrophoneNameHandler(_ handler: @escaping @Sendable (String?) -> Void)
    /// Reports the display names of tapped meeting apps as late-opening call apps join.
    func setTappedMeetingAppsHandler(_ handler: @escaping @Sendable ([String]) -> Void)
    /// Switches a per-process system tap to global capture without stopping.
    func switchSystemCaptureToGlobal() async
}

extension StartRecordingSession {
    /// Sessions without a live device keep the name they started with.
    public func setMicrophoneNameHandler(_ handler: @escaping @Sendable (String?) -> Void) {}
    public func setTappedMeetingAppsHandler(_ handler: @escaping @Sendable ([String]) -> Void) {}
    public func switchSystemCaptureToGlobal() async {}
}

/// Concrete capture/model ownership remains in the app composition adapter.
public protocol StartRecordingRuntime: Sendable {
    func prepare(
        preferences: StartRecordingPreferencesSnapshot
    ) async throws -> StartRecordingPreparedRuntime
    func startCapture(
        _ request: StartRecordingCaptureRequest
    ) async throws -> any StartRecordingSession
    func cancelPreparation() async
    func scheduleIdleRelease() async
}

public protocol StartRecordingAudioFiles: Sendable {
    func captureFileExists(relativePath: String) async -> Bool
    func removeEmptyAudioDirectory(_ relativePath: String) async
}

public extension StartRecordingAudioFiles {
    func removeEmptyAudioDirectory(_ relativePath: String) async {}
}

/// Narrow persistence boundary for reservation and D37 reconciliation.
public protocol StartRecordingStore: Sendable {
    func startedMeetingCount(on date: Date, calendar: Calendar) async -> Int
    func reserveRecording(
        _ meeting: Meeting, assets: [AudioAsset], calendarEventID: String?
    ) async throws
    func discardFailedRecordingStart(_ meetingID: MeetingID) async throws -> Bool
    func markRecordingStartNeedsAttention(
        _ meetingID: MeetingID,
        endedAt: Date,
        at timestamp: Date
    ) async throws -> Meeting
}

extension MeetingStore: StartRecordingStore {
    public func startedMeetingCount(on date: Date, calendar: Calendar) async -> Int {
        // The daily title sequence only needs a count. Materializing every
        // meeting to filter one day grew with the library on every Start.
        let dayStart = calendar.startOfDay(for: date)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
        else { return 0 }
        return (try? await liveMeetingCount(startedIn: dayStart..<dayEnd)) ?? 0
    }

    public func reserveRecording(
        _ meeting: Meeting, assets: [AudioAsset], calendarEventID: String?
    ) async throws {
        try await beginRecording(meeting, assets: assets, calendarEventID: calendarEventID)
    }

    public func discardFailedRecordingStart(_ meetingID: MeetingID) async throws -> Bool {
        try await discardUnstartedRecording(meetingID)
    }

    public func markRecordingStartNeedsAttention(
        _ meetingID: MeetingID,
        endedAt: Date,
        at timestamp: Date
    ) async throws -> Meeting {
        try await markMeetingNeedsAttention(
            meetingID,
            errorCode: "capture.start.failed",
            endedAt: endedAt,
            at: timestamp)
    }
}

public enum StartRecordingRuntimeError: Error, Equatable, LocalizedError, Sendable {
    case preparationUnavailable

    public var errorDescription: String? {
        switch self {
        case .preparationUnavailable:
            "The prepared recording runtime is no longer available."
        }
    }
}

public struct StartRecordingRequest: Sendable {
    /// The calendar event the recording starts from: it titles the meeting
    /// and links it, so the event's next occurrence finds it.
    public let event: UpcomingEvent?
    public let callbacks: StartRecordingLiveCallbacks

    public init(
        event: UpcomingEvent? = nil,
        callbacks: StartRecordingLiveCallbacks = StartRecordingLiveCallbacks()
    ) {
        self.event = event
        self.callbacks = callbacks
    }
}

/// Durable reservation projection retained by the controller and later Stop.
public struct StartRecordingReservation: Sendable {
    public let meeting: Meeting
    public let assets: [AudioAsset]

    public init(meeting: Meeting, assets: [AudioAsset]) {
        self.meeting = meeting
        self.assets = assets
    }
}

public struct StartRecordingCommit: Sendable {
    public let reservation: StartRecordingReservation
    public let session: any StartRecordingSession
    public let tappedMeetingApps: [String]
    public let liveTranscriptionAvailable: Bool
    public let microphone: StartRecordingMicrophone?
    /// The speech-recognition policy this capture was started with.
    public let transcriptLanguage: TranscriptLanguagePolicy

    public init(
        reservation: StartRecordingReservation,
        session: any StartRecordingSession,
        tappedMeetingApps: [String],
        liveTranscriptionAvailable: Bool = true,
        microphone: StartRecordingMicrophone? = nil,
        transcriptLanguage: TranscriptLanguagePolicy = .automatic
    ) {
        self.reservation = reservation
        self.session = session
        self.tappedMeetingApps = tappedMeetingApps
        self.liveTranscriptionAvailable = liveTranscriptionAvailable
        self.microphone = microphone
        self.transcriptLanguage = transcriptLanguage
    }
}

/// Stable recording-start failures. Dependency-localized descriptions never
/// cross this boundary; the app maps each case to localized recovery copy.
public enum StartRecordingFailure: Error, Equatable, CodedFailure, Sendable {
    case preparationUnavailable
    case reservationUnavailable
    case captureUnavailable
    case captureRecoveryPreserved
    case captureRecoveryFailed

    public var code: String {
        switch self {
        case .preparationUnavailable:
            "recording.start.preparation.unavailable"
        case .reservationUnavailable:
            "recording.start.reservation.failed"
        case .captureUnavailable:
            "recording.start.capture.failed"
        case .captureRecoveryPreserved:
            "recording.start.capture.recovery.preserved"
        case .captureRecoveryFailed:
            "recording.start.capture.recovery.failed"
        }
    }

    public var category: FailureCategory {
        switch self {
        case .preparationUnavailable, .reservationUnavailable, .captureUnavailable:
            .recoverable
        case .captureRecoveryPreserved, .captureRecoveryFailed:
            .critical
        }
    }
}

/// Typed outcomes keep localized copy and broad view invalidation outside the
/// workflow while preserving the released failure distinctions.
public enum StartRecordingResult: Sendable {
    case started(StartRecordingCommit)
    case preparationFailed(StartRecordingFailure)
    case captureFailed(
        failure: StartRecordingFailure,
        reservation: StartRecordingReservation?,
        libraryInvalidations: Int
    )
}

extension StartRecordingResult {
    /// A failed Start is a failed recording-critical workload, not a completed
    /// one; the ledger must be able to tell them apart.
    var workloadOutcome: ResourceWorkloadOutcome {
        switch self {
        case .started: .completed
        case .preparationFailed, .captureFailed: .failed
        }
    }
}

/// Prepares the platform runtime, reserves the discoverable aggregate before
/// any source starts, and reconciles a failed source start against filesystem
/// evidence. Live UI policy remains in the controller.
public struct StartRecording: ApplicationUseCase {
    private let preferences: any StartRecordingPreferences
    private let audioFiles: any StartRecordingAudioFiles
    private let store: any StartRecordingStore
    private let runtime: any StartRecordingRuntime
    private let makeMeetingID: @Sendable () -> MeetingID
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let telemetry: ResourceWorkloadTelemetry

    public init(
        preferences: any StartRecordingPreferences,
        audioFiles: any StartRecordingAudioFiles,
        store: any StartRecordingStore,
        runtime: any StartRecordingRuntime,
        makeMeetingID: @escaping @Sendable () -> MeetingID = { MeetingID() },
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current,
        telemetry: ResourceWorkloadTelemetry = .disabled
    ) {
        self.preferences = preferences
        self.audioFiles = audioFiles
        self.store = store
        self.runtime = runtime
        self.makeMeetingID = makeMeetingID
        self.now = now
        self.calendar = calendar
        self.telemetry = telemetry
    }

    public func execute(_ request: StartRecordingRequest) async -> StartRecordingResult {
        let span = telemetry.begin(ResourceWorkloadDescriptor(
            workloadClass: .recordingCritical,
            kind: .audioCapture,
            operation: .execute))
        let sampledPreferences = await preferences.startRecordingPreferences()
        let result: StartRecordingResult
        switch await prepareRuntime(sampledPreferences) {
        case .failed(let result):
            self.telemetry.finish(span, outcome: result.workloadOutcome)
            return result
        case .ready(let prepared):
            result = await reserveAndStart(
                request,
                preferences: sampledPreferences,
                prepared: prepared)
        }
        telemetry.finish(span, outcome: result.workloadOutcome)
        return result
    }

    private func prepareRuntime(
        _ preferences: StartRecordingPreferencesSnapshot
    ) async -> StartRecordingPreparation {
        do {
            return .ready(try await runtime.prepare(preferences: preferences))
        } catch {
            await runtime.cancelPreparation()
            await runtime.scheduleIdleRelease()
            return .failed(.preparationFailed(.preparationUnavailable))
        }
    }

    private func reserveAndStart(
        _ request: StartRecordingRequest,
        preferences: StartRecordingPreferencesSnapshot,
        prepared: StartRecordingPreparedRuntime
    ) async -> StartRecordingResult {
        let reservation = await makeReservation(
            eventTitle: request.event?.title,
            preferences: preferences,
            channels: prepared.channels)
        do {
            try await store.reserveRecording(
                reservation.meeting,
                assets: reservation.assets,
                calendarEventID: request.event?.id)
        } catch {
            await runtime.cancelPreparation()
            await runtime.scheduleIdleRelease()
            return .captureFailed(
                failure: .reservationUnavailable,
                reservation: nil,
                libraryInvalidations: 0)
        }

        do {
            let session = try await runtime.startCapture(StartRecordingCaptureRequest(
                meetingID: reservation.meeting.id,
                audioDirectory: reservation.meeting.audioDirectory ?? "",
                languageHint: preferences.transcriptLanguage.languageHint,
                vocabulary: preferences.vocabulary,
                callbacks: request.callbacks))
            return .started(StartRecordingCommit(
                reservation: reservation,
                session: session,
                tappedMeetingApps: prepared.tappedMeetingApps,
                liveTranscriptionAvailable: prepared.liveTranscriptionAvailable,
                microphone: prepared.microphone,
                transcriptLanguage: preferences.transcriptLanguage))
        } catch {
            await runtime.cancelPreparation()
            let reconciliation = await reconcileFailedStart(
                reservation,
                timestamp: now())
            await runtime.scheduleIdleRelease()
            return .captureFailed(
                failure: reconciliation.failure ?? .captureUnavailable,
                reservation: reconciliation.reservation,
                libraryInvalidations: reconciliation.libraryInvalidations)
        }
    }

    private func makeReservation(
        eventTitle: String?,
        preferences: StartRecordingPreferencesSnapshot,
        channels: [AudioChannel]
    ) async -> StartRecordingReservation {
        let startedAt = now()
        let meetingID = makeMeetingID()
        let audioDirectory = "Audio/\(meetingID.rawValue.uuidString)"
        let todayCount = await store.startedMeetingCount(
            on: startedAt,
            calendar: calendar)
        let title = eventTitle.map {
            TitleTemplate.eventTitle($0, date: startedAt)
        } ?? TitleTemplate.render(
            preferences.titleTemplate,
            date: startedAt,
            sequence: todayCount + 1,
            locale: Locale(identifier: preferences.titleLocaleIdentifier))
        let meeting = Meeting(
            id: meetingID,
            title: title,
            startedAt: startedAt,
            audioDirectory: audioDirectory,
            retention: .keep,
            lifecycleState: .recording)
        let assets = channels.map {
            AudioAsset.pendingCapture(
                meetingID: meetingID,
                channel: $0,
                relativePath: AudioCapturePath.stagingRelativePath(
                    directory: audioDirectory,
                    channel: $0),
                at: startedAt)
        }
        return StartRecordingReservation(meeting: meeting, assets: assets)
    }

    private func reconcileFailedStart(
        _ reservation: StartRecordingReservation,
        timestamp: Date
    ) async -> StartRecordingReconciliation {
        if await hasCaptureFile(for: reservation) {
            do {
                let meeting = try await store.markRecordingStartNeedsAttention(
                    reservation.meeting.id,
                    endedAt: timestamp,
                    at: timestamp)
                return StartRecordingReconciliation(
                    reservation: StartRecordingReservation(
                        meeting: meeting,
                        assets: reservation.assets),
                    libraryInvalidations: 2,
                    failure: .captureRecoveryPreserved)
            } catch {
                return StartRecordingReconciliation(
                    reservation: reservation,
                    libraryInvalidations: 1,
                    failure: .captureRecoveryFailed)
            }
        }

        do {
            guard try await store.discardFailedRecordingStart(reservation.meeting.id) else {
                return StartRecordingReconciliation(
                    reservation: reservation,
                    libraryInvalidations: 1,
                    failure: .captureRecoveryFailed)
            }
            if let directory = reservation.meeting.audioDirectory {
                await audioFiles.removeEmptyAudioDirectory(directory)
            }
            return StartRecordingReconciliation(
                reservation: nil,
                libraryInvalidations: 2)
        } catch {
            return StartRecordingReconciliation(
                reservation: reservation,
                libraryInvalidations: 1,
                failure: .captureRecoveryFailed)
        }
    }

    private func hasCaptureFile(for reservation: StartRecordingReservation) async -> Bool {
        guard let directory = reservation.meeting.audioDirectory else { return false }
        let audioFiles = self.audioFiles
        return await anyCaptureFileExists(for: reservation.assets, directory: directory) {
            await audioFiles.captureFileExists(relativePath: $0)
        }
    }
}

/// True when any reservation left a file at its staging or published path;
/// Start and Stop both decide between discard and preservation on it.
func anyCaptureFileExists(
    for assets: [AudioAsset],
    directory: String,
    exists: (String) async -> Bool
) async -> Bool {
    for asset in assets {
        if await exists(asset.relativePath) { return true }
        let published = AudioCapturePath.publishedRelativePath(
            directory: directory,
            channel: asset.channel)
        if await exists(published) { return true }
    }
    return false
}

private struct StartRecordingReconciliation: Sendable {
    let reservation: StartRecordingReservation?
    let libraryInvalidations: Int
    let failure: StartRecordingFailure?

    init(
        reservation: StartRecordingReservation?,
        libraryInvalidations: Int,
        failure: StartRecordingFailure? = nil
    ) {
        self.reservation = reservation
        self.libraryInvalidations = libraryInvalidations
        self.failure = failure
    }
}

private enum StartRecordingPreparation: Sendable {
    case ready(StartRecordingPreparedRuntime)
    case failed(StartRecordingResult)
}
