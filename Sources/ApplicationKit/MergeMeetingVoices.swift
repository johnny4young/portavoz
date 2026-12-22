import Foundation
import PortavozCore
import StorageKit

/// A voice whose lines were reassigned to another voice; "Separate" undoes it.
public struct MergedMeetingVoice: Equatable, Sendable {
    public let voiceID: SpeakerID
    public let intoID: SpeakerID

    public init(voiceID: SpeakerID, intoID: SpeakerID) {
        self.voiceID = voiceID
        self.intoID = intoID
    }
}

public enum MergeMeetingVoicesAction: Equatable, Sendable {
    case merge(voice: SpeakerID, into: SpeakerID)
    case separate(voice: SpeakerID, from: SpeakerID)
}

public struct MergeMeetingVoicesRequest: Equatable, Sendable {
    public let meetingID: MeetingID
    public let action: MergeMeetingVoicesAction

    public init(meetingID: MeetingID, action: MergeMeetingVoicesAction) {
        self.meetingID = meetingID
        self.action = action
    }
}

public enum MergeMeetingVoicesError: Error, Equatable, LocalizedError, Sendable {
    case meetingNotFound
    case invalidVoices

    public var errorDescription: String? {
        switch self {
        case .meetingNotFound: "The meeting no longer exists."
        case .invalidVoices: "Choose two different voices from this meeting."
        }
    }
}

/// Folds one voice's lines into another through ordinary speaker
/// corrections, so the original attribution stays in history and
/// `separate` restores it at any time. Lines under a structural edit
/// keep their speaker.
public struct MergeMeetingVoices: ApplicationUseCase {
    private let library: QueryMeetingLibrary
    private let repository: any TranscriptCorrectionRepository
    private let sourceDeviceID: UUID
    private let now: @Sendable () -> Date

    public init(
        library: QueryMeetingLibrary,
        repository: any TranscriptCorrectionRepository,
        sourceDeviceID: UUID,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.library = library
        self.repository = repository
        self.sourceDeviceID = sourceDeviceID
        self.now = now
    }

    /// Returns how many lines changed voice.
    public func execute(_ request: MergeMeetingVoicesRequest) async throws -> Int {
        guard let detail = try await library.detail(request.meetingID) else {
            throw MergeMeetingVoicesError.meetingNotFound
        }
        let (voice, other) = switch request.action {
        case .merge(let voice, let into): (voice, into)
        case .separate(let voice, let from): (voice, from)
        }
        let cast = Dictionary(detail.speakers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard voice != other, let voiceSpeaker = cast[voice], let otherSpeaker = cast[other],
              !voiceSpeaker.isMe, !otherSpeaker.isMe
        else { throw MergeMeetingVoicesError.invalidVoices }

        let events = try Self.corrections(
            for: request.action, in: detail,
            history: try await repository.transcriptCorrectionHistory(for: request.meetingID),
            sourceDeviceID: sourceDeviceID, at: now())
        guard !events.isEmpty else { return 0 }
        return try await repository.appendTranscriptCorrections(events).count
    }

    static func corrections(
        for action: MergeMeetingVoicesAction,
        in detail: MeetingLibraryDetail,
        history: [TranscriptCorrectionEvent],
        sourceDeviceID: UUID,
        at timestamp: Date
    ) throws -> [TranscriptCorrectionEvent] {
        let revision = detail.meeting.transcriptRevision
        let lanes = try MeetingVoiceMerges.terminalLanes(
            history: history, meetingID: detail.meeting.id, revision: revision)
        var events: [TranscriptCorrectionEvent] = []
        for segment in detail.segments {
            let terminal = lanes[segment.id] ?? [:]
            if let structural = terminal[.structure], structural.kind != .restore { continue }
            let speakerEvent = terminal[.speaker]
            let current = MeetingVoiceMerges.speaker(of: segment, terminal: speakerEvent)
            let kind: TranscriptCorrectionKind
            switch action {
            case .merge(let voice, let into):
                guard current == voice else { continue }
                kind = segment.speakerID == into ? .restore : .changeSpeaker(into)
            case .separate(let voice, let from):
                guard segment.speakerID == voice, current == from else { continue }
                kind = .restore
            }
            let minimum = speakerEvent.map { $0.createdAt.addingTimeInterval(0.001) } ?? .distantPast
            events.append(TranscriptCorrectionEvent(
                meetingID: detail.meeting.id,
                baseTranscriptRevision: revision,
                targetSegmentIDs: [segment.id],
                kind: kind,
                sourceDeviceID: sourceDeviceID,
                createdAt: max(timestamp, minimum),
                supersedesCorrectionID: speakerEvent?.id))
        }
        return events
    }
}

/// Folds the fragments of one voice together and records that the app did it,
/// all or nothing: a half-folded 1:1 would read as a call with an extra person.
public struct AutoMergeMeetingVoices: Sendable {
    private let store: MeetingStore
    private let sourceDeviceID: UUID
    private let now: @Sendable () -> Date

    public init(store: MeetingStore, sourceDeviceID: UUID, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.sourceDeviceID = sourceDeviceID
        self.now = now
    }

    /// Returns how many voices were folded.
    public func execute(
        _ voices: [SpeakerID],
        into target: SpeakerID,
        in meetingID: MeetingID
    ) async throws -> Int {
        guard let detail = try await QueryMeetingLibrary.local(store: store).detail(meetingID) else {
            throw MergeMeetingVoicesError.meetingNotFound
        }
        let remote = Set(detail.speakers.filter { !$0.isMe }.map(\.id))
        guard !voices.contains(target), remote.isSuperset(of: voices + [target]) else {
            throw MergeMeetingVoicesError.invalidVoices
        }
        let timestamp = now()
        let folds = try voices.map { voice in
            (voice, try MergeMeetingVoices.corrections(
                for: .merge(voice: voice, into: target), in: detail, history: detail.corrections,
                sourceDeviceID: sourceDeviceID, at: timestamp))
        }.filter { !$0.1.isEmpty }
        guard !folds.isEmpty else { return 0 }
        try await store.appendAutomaticVoiceMerge(
            folds.flatMap(\.1), voiceIDs: folds.map(\.0), into: target, at: timestamp)
        return folds.count
    }
}

/// Pure reading of which voices are currently folded into another.
public enum MeetingVoiceMerges {
    public static func merged(
        segments: [TranscriptSegment],
        corrections: [TranscriptCorrectionEvent],
        meetingID: MeetingID,
        revision: Int,
        speakers: [Speaker] = []
    ) -> [MergedMeetingVoice] {
        guard let lanes = try? terminalLanes(history: corrections, meetingID: meetingID, revision: revision)
        else { return [] }
        let meIDs = Set(speakers.filter(\.isMe).map(\.id))
        var order: [SpeakerID] = []
        var liveTargetsByOriginal: [SpeakerID: Set<SpeakerID?>] = [:]
        for segment in segments {
            let terminal = lanes[segment.id] ?? [:]
            if let structural = terminal[.structure], structural.kind != .restore { continue }
            guard let original = segment.speakerID, !meIDs.contains(original) else { continue }
            if liveTargetsByOriginal[original] == nil {
                order.append(original)
            }
            let current = speaker(of: segment, terminal: terminal[.speaker])
            liveTargetsByOriginal[original, default: []].insert(current)
        }
        var result: [MergedMeetingVoice] = []
        for original in order {
            guard let targets = liveTargetsByOriginal[original],
                  targets.count == 1,
                  let into = targets.first.flatMap({ $0 }),
                  into != original,
                  !meIDs.contains(into)
            else { continue }
            result.append(MergedMeetingVoice(voiceID: original, intoID: into))
        }
        return result
    }

    /// True if the user made any non-deleted speaker-domain correction (including
    /// a prior "Separate" restore) on any transcript revision of the meeting.
    /// Fails closed (returns `true`) if correction history fails validation.
    public static func hasUserSpeakerCorrection(
        in history: [TranscriptCorrectionEvent],
        automaticIDs: Set<UUID>,
        meetingID: MeetingID
    ) -> Bool {
        guard !history.isEmpty else { return false }
        do {
            try TranscriptCorrectionPolicy.validateHistory(history, meetingID: meetingID)
            let index = TranscriptCorrectionDomainIndex(history: history)
            for event in history where event.deletedAt == nil && !automaticIDs.contains(event.id) {
                if try index.domain(of: event) == .speaker {
                    return true
                }
            }
            return false
        } catch {
            return true
        }
    }

    static func speaker(of segment: TranscriptSegment, terminal: TranscriptCorrectionEvent?) -> SpeakerID? {
        if case .changeSpeaker(let speaker) = terminal?.kind { return speaker }
        return segment.speakerID
    }

    /// The live terminal event of each lane, per target segment.
    static func terminalLanes(
        history: [TranscriptCorrectionEvent],
        meetingID: MeetingID,
        revision: Int
    ) throws -> [UUID: [TranscriptCorrectionDomain: TranscriptCorrectionEvent]] {
        try TranscriptCorrectionPolicy.validateHistory(history, meetingID: meetingID)
        let superseded = Set(history.compactMap(\.supersedesCorrectionID))
        let index = TranscriptCorrectionDomainIndex(history: history)
        var lanes: [UUID: [TranscriptCorrectionDomain: TranscriptCorrectionEvent]] = [:]
        for event in history.sorted(by: TranscriptCorrectionPolicy.precedes)
        where event.baseTranscriptRevision == revision && event.deletedAt == nil && !superseded.contains(event.id) {
            let domain = try index.domain(of: event)
            for target in event.targetSegmentIDs {
                lanes[target, default: [:]][domain] = event
            }
        }
        return lanes
    }
}
