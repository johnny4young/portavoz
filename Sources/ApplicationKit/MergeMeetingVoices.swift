import Foundation
import PortavozCore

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

        let history = try await repository.transcriptCorrectionHistory(for: request.meetingID)
        let revision = detail.meeting.transcriptRevision
        let lanes = try MeetingVoiceMerges.terminalLanes(
            history: history, meetingID: request.meetingID, revision: revision)
        let timestamp = now()
        var events: [TranscriptCorrectionEvent] = []
        for segment in detail.segments {
            let terminal = lanes[segment.id] ?? [:]
            if let structural = terminal[.structure], structural.kind != .restore { continue }
            let speakerEvent = terminal[.speaker]
            let current = MeetingVoiceMerges.speaker(of: segment, terminal: speakerEvent)
            let kind: TranscriptCorrectionKind
            switch request.action {
            case .merge(let voice, let into):
                guard current == voice else { continue }
                kind = segment.speakerID == into ? .restore : .changeSpeaker(into)
            case .separate(let voice, let from):
                guard segment.speakerID == voice, current == from else { continue }
                kind = .restore
            }
            let minimum = speakerEvent.map { $0.createdAt.addingTimeInterval(0.001) } ?? .distantPast
            events.append(TranscriptCorrectionEvent(
                meetingID: request.meetingID,
                baseTranscriptRevision: revision,
                targetSegmentIDs: [segment.id],
                kind: kind,
                sourceDeviceID: sourceDeviceID,
                createdAt: max(timestamp, minimum),
                supersedesCorrectionID: speakerEvent?.id))
        }
        guard !events.isEmpty else { return 0 }
        return try await repository.appendTranscriptCorrections(events).count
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

    /// Applies active speaker-lane corrections for `revision` onto `segments`
    /// without mutating text or timings, so post-capture summarization sees
    /// merged speakers consistently with the composed transcript.
    public static func applySpeakerCorrections(
        to segments: [TranscriptSegment],
        corrections: [TranscriptCorrectionEvent],
        meetingID: MeetingID,
        revision: Int
    ) throws -> [TranscriptSegment] {
        try TranscriptCorrectionPolicy.applyingSpeakerCorrections(
            to: segments,
            corrections: corrections,
            meetingID: meetingID,
            baseTranscriptRevision: revision)
    }

    /// True if any non-deleted speaker-domain correction (including a prior
    /// "Separate" restore) exists on any transcript revision of the meeting.
    /// Fails closed (returns `true`) if correction history fails validation.
    public static func hasAnySpeakerCorrection(
        in history: [TranscriptCorrectionEvent],
        meetingID: MeetingID
    ) -> Bool {
        guard !history.isEmpty else { return false }
        do {
            try TranscriptCorrectionPolicy.validateHistory(history, meetingID: meetingID)
            let index = TranscriptCorrectionDomainIndex(history: history)
            for event in history where event.deletedAt == nil {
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
