import Foundation
import PortavozCore

/// The `.portavoz` interchange file (M15 L0): one meeting — transcript,
/// cast, latest summary, co-authoring notes, and Companion cards — as one
/// versioned JSON document another Mac can import. Audio is OPTIONAL (an additive field,
/// so no version bump: readers without it import the text and ignore the
/// audio) — a text-only file stays mail-sized, a with-audio file carries
/// the recording itself. The format is additive: readers accept any file
/// whose `formatVersion` they know, and unknown FUTURE fields are ignored
/// by Codable.
public struct MeetingBundle: Codable, Sendable {
    /// JSON interchange format version (v1).
    public static let currentFormatVersion = 1
    /// Streaming store-mode ZIP archive format version (v2).
    public static let archiveFormatVersion = 2
    public static let fileExtension = "portavoz"
    /// Exported UTI (declared in the app's Info.plist).
    public static let typeIdentifier = "app.portavoz.meeting-bundle"

    public var formatVersion: Int
    public var exportedAt: Date
    public var meeting: Meeting
    public var speakers: [Speaker]
    public var segments: [TranscriptSegment]
    public var summary: SummaryDraft?
    public var contextItems: [ContextItem]
    /// Saved Companion answers/pings. Optional so bundles written before the
    /// field existed keep decoding as format v1; nil and empty are equivalent.
    public var companionCards: [CompanionCard]?
    /// Legacy v1 inline base64 audio attachments. Nil in v2 streaming archives.
    public var audioFiles: [AudioAttachment]?
    /// v2 archive audio manifest pointing to binary entries inside the container.
    public var audioManifest: [AudioManifestEntry]?

    public struct AudioAttachment: Codable, Sendable {
        /// Channel name without extension ("system", "microphone").
        public let name: String
        public let fileExtension: String
        public let data: Data

        public init(name: String, fileExtension: String, data: Data) {
            self.name = name
            self.fileExtension = fileExtension
            self.data = data
        }
    }

    public struct AudioManifestEntry: Codable, Equatable, Sendable {
        public let name: String
        public let fileExtension: String
        public let entryPath: String
        public let byteCount: UInt64

        public init(name: String, fileExtension: String, entryPath: String, byteCount: UInt64) {
            self.name = name
            self.fileExtension = fileExtension
            self.entryPath = entryPath
            self.byteCount = byteCount
        }
    }

    public init(
        meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        summary: SummaryDraft? = nil,
        contextItems: [ContextItem] = [],
        companionCards: [CompanionCard] = [],
        audioFiles: [AudioAttachment]? = nil,
        audioManifest: [AudioManifestEntry]? = nil,
        exportedAt: Date = Date()
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.exportedAt = exportedAt
        var shared = meeting
        // Paths are machine-local (D4); optional audio travels as attachments.
        shared.audioDirectory = nil
        self.meeting = shared
        // Canonical people are private library memory, not interchange data.
        // Keep the meeting-local name while stripping every cross-meeting link.
        self.speakers = speakers.map { speaker in
            Speaker(
                id: speaker.id,
                meetingID: speaker.meetingID,
                label: speaker.label,
                displayName: speaker.displayName,
                isMe: speaker.isMe,
                personID: nil)
        }
        self.segments = segments
        self.summary = summary
        self.contextItems = contextItems
        self.companionCards = companionCards.isEmpty ? nil : companionCards
        self.audioFiles = audioFiles
        self.audioManifest = audioManifest
    }

    public enum BundleError: Error, LocalizedError, Equatable {
        case unsupportedVersion(Int)
        case legacyBundleTooLarge(bytes: UInt64, limit: UInt64)
        case audioTooLarge
        case unreadableArchive(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedVersion(let version):
                return "this .portavoz file uses format v\(version) — update Portavoz to open it"
            case .legacyBundleTooLarge(let bytes, let limit):
                let actualMB = bytes / (1024 * 1024)
                let limitMB = limit / (1024 * 1024)
                return "this .portavoz file is \(actualMB) MB, and this Mac can open older ones up to \(limitMB) MB"
            case .audioTooLarge:
                return "the audio exceeds the 4 GiB limit of a .portavoz file"
            case .unreadableArchive(let reason):
                return "could not read .portavoz archive: \(reason)"
            }
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> MeetingBundle {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(MeetingBundle.self, from: data)
        guard bundle.formatVersion <= archiveFormatVersion else {
            throw BundleError.unsupportedVersion(bundle.formatVersion)
        }
        return bundle
    }

    /// A copy with FRESH identifiers throughout (meeting, speakers,
    /// segments, action items, notes, Companion cards) with every relation
    /// preserved — importing can never collide with existing rows, and
    /// importing the same file twice yields two independent meetings.
    public func remappedForImport() -> MeetingBundle {
        var copy = self
        let newMeetingID = MeetingID()
        var speakerMap: [SpeakerID: SpeakerID] = [:]
        var segmentMap: [UUID: UUID] = [:]

        copy.meeting.id = newMeetingID
        copy.speakers = speakers.map { speaker in
            let newID = SpeakerID()
            speakerMap[speaker.id] = newID
            return Speaker(
                id: newID,
                meetingID: newMeetingID,
                label: speaker.label,
                displayName: speaker.displayName,
                isMe: speaker.isMe,
                personID: nil)
        }
        copy.segments = segments.map { segment in
            let newID = UUID()
            segmentMap[segment.id] = newID
            return TranscriptSegment(
                id: newID,
                meetingID: newMeetingID,
                speakerID: segment.speakerID.flatMap { speakerMap[$0] },
                channel: segment.channel,
                text: segment.text,
                language: segment.language,
                startTime: segment.startTime,
                endTime: segment.endTime,
                confidence: segment.confidence,
                isFinal: segment.isFinal)
        }
        copy.summary = remappedSummary(
            meetingID: newMeetingID,
            speakerMap: speakerMap,
            segmentMap: segmentMap)
        copy.contextItems = contextItems.map { item in
            ContextItem(
                id: UUID(),
                meetingID: newMeetingID,
                kind: item.kind,
                content: item.content,
                timestamp: item.timestamp)
        }
        copy.companionCards = companionCards?.map {
            remappedCompanionCard($0, segmentMap: segmentMap)
        }
        return copy
    }

    private func remappedCompanionCard(
        _ card: CompanionCard,
        segmentMap: [UUID: UUID]
    ) -> CompanionCard {
        let cardID = UUID()
        let evidence = card.evidence.flatMap { source -> CompanionCardEvidence? in
            let questions = source.questionSegmentIDs.compactMap { segmentMap[$0] }
            let answers = source.answerSegmentIDs.compactMap { segmentMap[$0] }
            guard source.cardID == card.id,
                  source.unavailableQuestionCount == 0,
                  source.unavailableAnswerCount == 0,
                  questions.count == source.questionSegmentIDs.count,
                  answers.count == source.answerSegmentIDs.count
            else { return nil }
            return CompanionCardEvidence(
                cardID: cardID,
                sourceTranscriptRevision: nil,
                questionSegmentIDs: questions,
                answerSegmentIDs: answers)
        }
        return CompanionCard(
            id: cardID,
            question: card.question,
            answer: card.answer,
            kind: card.kind,
            source: card.source,
            directed: card.directed,
            askedAt: card.askedAt,
            evidence: evidence)
    }

    private func remappedSummary(
        meetingID: MeetingID,
        speakerMap: [SpeakerID: SpeakerID],
        segmentMap: [UUID: UUID]
    ) -> SummaryDraft? {
        guard let summary else { return nil }
        let sourceActionItemIDs = summary.actionItems.map(\.id)
        guard Set(sourceActionItemIDs).count == sourceActionItemIDs.count else { return nil }
        let remappedActionItems = summary.actionItems.map { item in
            (source: item, importedID: UUID())
        }
        let actionItemMap = Dictionary(uniqueKeysWithValues: remappedActionItems.map {
            ($0.source.id, $0.importedID)
        })
        return SummaryDraft(
            meetingID: meetingID,
            recipeID: summary.recipeID,
            language: summary.language,
            markdown: summary.markdown,
            actionItems: remappedActionItems.map { item in
                ActionItem(
                    id: item.importedID,
                    text: item.source.text,
                    ownerSpeakerID: item.source.ownerSpeakerID.flatMap { speakerMap[$0] },
                    ownerHint: item.source.ownerHint,
                    deadlineText: item.source.deadlineText,
                    suggestedDueDate: item.source.suggestedDueDate,
                    isDone: item.source.isDone)
            },
            fingerprint: summary.fingerprint,
            claims: Self.remapClaims(summary.claims, segmentMap: segmentMap),
            decisionEvidence: summary.decisionEvidence.compactMap { decision in
                let evidenceIDs = decision.evidenceSegmentIDs.compactMap { segmentMap[$0] }
                guard evidenceIDs.count == decision.evidenceSegmentIDs.count,
                      decision.unavailableEvidenceCount == 0
                else { return nil }
                return SummaryDecisionEvidence(
                    sectionOrdinal: decision.sectionOrdinal,
                    bulletOrdinal: decision.bulletOrdinal,
                    sourceTranscriptRevision: nil,
                    evidenceSegmentIDs: evidenceIDs)
            },
            sectionEvidence: Self.remapSectionEvidence(summary.sectionEvidence, segmentMap: segmentMap),
            actionItemEvidence: Self.remapActionItemEvidence(
                summary.actionItemEvidence,
                actionItemMap: actionItemMap,
                segmentMap: segmentMap))
    }

    private static func remapClaims(
        _ entries: [SummaryClaim],
        segmentMap: [UUID: UUID]
    ) -> [SummaryClaim] {
        entries.compactMap { claim in
            let evidenceIDs = claim.evidenceSegmentIDs.compactMap { segmentMap[$0] }
            guard evidenceIDs.count == claim.evidenceSegmentIDs.count,
                  claim.unavailableEvidenceCount == 0
            else { return nil }
            return SummaryClaim(
                kind: claim.kind,
                sourceTranscriptRevision: nil,
                evidenceSegmentIDs: evidenceIDs,
                feedback: claim.feedback)
        }
    }

    private static func remapActionItemEvidence(
        _ entries: [SummaryActionItemEvidence],
        actionItemMap: [UUID: UUID],
        segmentMap: [UUID: UUID]
    ) -> [SummaryActionItemEvidence] {
        entries.compactMap { evidence in
            let evidenceIDs = evidence.evidenceSegmentIDs.compactMap { segmentMap[$0] }
            guard let actionItemID = actionItemMap[evidence.actionItemID],
                  evidenceIDs.count == evidence.evidenceSegmentIDs.count,
                  evidence.unavailableEvidenceCount == 0
            else { return nil }
            return SummaryActionItemEvidence(
                actionItemID: actionItemID,
                sourceTranscriptRevision: nil,
                evidenceSegmentIDs: evidenceIDs)
        }
    }

    private static func remapSectionEvidence(
        _ entries: [SummarySectionEvidence],
        segmentMap: [UUID: UUID]
    ) -> [SummarySectionEvidence] {
        entries.compactMap { entry in
            let evidenceIDs = entry.evidenceSegmentIDs.compactMap { segmentMap[$0] }
            guard evidenceIDs.count == entry.evidenceSegmentIDs.count,
                  entry.unavailableEvidenceCount == 0
            else { return nil }
            return SummarySectionEvidence(
                sectionOrdinal: entry.sectionOrdinal,
                bulletOrdinal: entry.bulletOrdinal,
                sourceTranscriptRevision: nil,
                evidenceSegmentIDs: evidenceIDs)
        }
    }
}
