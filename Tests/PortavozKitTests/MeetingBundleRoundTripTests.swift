import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit
import XCTest

/// Exports a meeting from one real store through the production `.portavoz`
/// codec and imports it into a second, empty store.
final class MeetingBundleRoundTripTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-bundle-roundtrip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testAnExportedBundleImportsIntoAnEmptyStoreWithEveryChildIntact() async throws {
        let source = try MeetingStore.inMemory()
        let original = RoundTripMeeting()
        try await original.seed(source)
        let audio = try XCTUnwrap(ExportMeetingBundleAttachment(
            channel: .system, fileExtension: "m4a", data: Data([0x01, 0x02, 0x03])))

        let data = try await ExportMeetingBundle(
            store: source,
            files: RoundTripBundleAudio(attachments: [audio]),
            documents: RoundTripBundleCodec()
        ).execute(ExportMeetingBundleRequest(meetingID: original.meeting.id, includeAudio: true))
        let file = directory.appendingPathComponent("meeting.portavoz")
        try data.write(to: file)

        let destination = try MeetingStore.inMemory()
        let audioRoot = directory.appendingPathComponent("library", isDirectory: true)
        let importedID = try await ImportMeetingBundle(
            documents: RoundTripBundleCodec(),
            files: RoundTripBundleStaging(root: audioRoot),
            store: destination,
            now: { Date(timeIntervalSince1970: 1_790_000_000) }
        ).execute(ImportMeetingBundleRequest(sourceURL: file))

        XCTAssertNotEqual(importedID, original.meeting.id, "an import mints a fresh identity")
        let storedDetail = try await destination.detail(importedID)
        let detail = try XCTUnwrap(storedDetail)
        let meeting = detail.meeting
        XCTAssertEqual(meeting.title, original.meeting.title)
        XCTAssertEqual(meeting.startedAt, original.meeting.startedAt)
        XCTAssertEqual(meeting.endedAt, original.meeting.endedAt)
        XCTAssertEqual(meeting.language, original.meeting.language)
        XCTAssertEqual(meeting.lifecycleState, .ready)
        XCTAssertEqual(meeting.audioDirectory, "Audio/\(importedID.rawValue.uuidString)")
        let stagedAudio = try Data(contentsOf: audioRoot
            .appendingPathComponent("Audio/\(importedID.rawValue.uuidString)/system.m4a"))
        XCTAssertEqual(stagedAudio, audio.data)

        XCTAssertEqual(detail.speakers.map(\.label), ["Me", "S1"])
        XCTAssertEqual(detail.speakers.map(\.displayName), [nil, "Ana"])
        XCTAssertEqual(detail.speakers.map(\.isMe), [true, false])
        XCTAssertTrue(detail.speakers.allSatisfy { $0.meetingID == importedID })
        let labelByID = Dictionary(uniqueKeysWithValues: detail.speakers.map { ($0.id, $0.label) })
        XCTAssertEqual(detail.segments.map(\.text), original.segments.map(\.text))
        XCTAssertEqual(detail.segments.map(\.channel), original.segments.map(\.channel))
        XCTAssertEqual(detail.segments.map(\.language), original.segments.map(\.language))
        XCTAssertEqual(detail.segments.map(\.startTime), original.segments.map(\.startTime))
        XCTAssertEqual(detail.segments.map(\.endTime), original.segments.map(\.endTime))
        XCTAssertEqual(detail.segments.map(\.confidence), original.segments.map(\.confidence))
        XCTAssertEqual(detail.segments.map { $0.speakerID.flatMap { labelByID[$0] } }, ["Me", "S1"])
        XCTAssertTrue(Set(detail.segments.map(\.id)).isDisjoint(with: original.segments.map(\.id)))

        let storedSummary = try await destination.summary(importedID)
        let summary = try XCTUnwrap(storedSummary)
        let anaID = try XCTUnwrap(detail.speakers.first { $0.label == "S1" }?.id)
        XCTAssertEqual(summary.version, 1)
        XCTAssertEqual(summary.draft.meetingID, importedID)
        XCTAssertEqual(summary.draft.markdown, original.summary.markdown)
        XCTAssertEqual(summary.draft.language, "es")
        XCTAssertEqual(summary.draft.actionItems.map(\.text), ["Enviar el presupuesto"])
        XCTAssertEqual(summary.draft.actionItems.map(\.ownerSpeakerID), [anaID])
        XCTAssertEqual(summary.draft.actionItems.map(\.deadlineText), ["viernes"])
        XCTAssertEqual(summary.draft.actionItems.map(\.isDone), [true])
        XCTAssertEqual(summary.draft.claims.map(\.evidenceSegmentIDs), [[detail.segments[1].id]])
        XCTAssertEqual(summary.draft.claims.first?.feedback?.correctionText, "El viernes, no el jueves.")

        let notes = try await destination.contextItems(for: importedID)
        XCTAssertEqual(notes.map(\.kind), [.note])
        XCTAssertEqual(notes.map(\.content), ["Revisar con finanzas"])
        XCTAssertEqual(notes.map(\.timestamp), [6])
        let cards = try await destination.companionCards(for: importedID)
        XCTAssertEqual(cards.map(\.question), ["¿Cuándo llega el presupuesto?"])
        XCTAssertEqual(cards.map(\.answer), ["El viernes"])
        XCTAssertEqual(cards.map(\.directed), [true])
        XCTAssertEqual(cards.map(\.askedAt), [7])
        XCTAssertEqual(cards.first?.evidence?.questionSegmentIDs, [detail.segments[1].id])
        XCTAssertEqual(cards.first?.evidence?.answerSegmentIDs, [detail.segments[1].id])

        let sourceMeetings = try await source.meetings()
        let importedMeetings = try await destination.meetings()
        XCTAssertEqual(sourceMeetings.map(\.id), [original.meeting.id], "export never mutates the source")
        XCTAssertEqual(importedMeetings.map(\.id), [importedID])
    }
}

/// A finished meeting with every child the bundle format carries.
private struct RoundTripMeeting {
    let meeting: Meeting
    let me: Speaker
    let ana: Speaker
    let segments: [TranscriptSegment]
    let summary: SummaryDraft
    let note: ContextItem
    let card: CompanionCard

    init() {
        let meeting = Meeting(
            title: "Presupuesto trimestral",
            startedAt: Date(timeIntervalSince1970: 1_789_000_000),
            endedAt: Date(timeIntervalSince1970: 1_789_001_800),
            language: "es",
            audioDirectory: "Audio/round-trip",
            lifecycleState: .ready)
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let ana = Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana")
        let segments = [
            TranscriptSegment(
                meetingID: meeting.id, speakerID: me.id, channel: .microphone,
                text: "¿Cuándo llega el presupuesto?", language: "es",
                startTime: 1, endTime: 3, confidence: 0.91, isFinal: true),
            TranscriptSegment(
                meetingID: meeting.id, speakerID: ana.id, channel: .system,
                text: "Lo envío el viernes.", language: "es",
                startTime: 4, endTime: 6, confidence: 0.88, isFinal: true),
        ]
        let cardID = UUID()
        self.meeting = meeting
        self.me = me
        self.ana = ana
        self.segments = segments
        summary = SummaryDraft(
            meetingID: meeting.id,
            recipeID: Recipe.general.id,
            language: "es",
            markdown: "## Resumen\n\nAna envía el presupuesto el viernes.",
            actionItems: [ActionItem(
                text: "Enviar el presupuesto", ownerSpeakerID: ana.id,
                deadlineText: "viernes", isDone: true)],
            claims: [SummaryClaim(kind: .overview, evidenceSegmentIDs: [segments[1].id])])
        note = ContextItem(meetingID: meeting.id, kind: .note, content: "Revisar con finanzas", timestamp: 6)
        card = CompanionCard(
            id: cardID,
            question: "¿Cuándo llega el presupuesto?",
            answer: "El viernes",
            kind: .context,
            source: "on-device",
            directed: true,
            askedAt: 7,
            evidence: CompanionCardEvidence(
                cardID: cardID,
                questionSegmentIDs: [segments[1].id],
                answerSegmentIDs: [segments[1].id]))
    }

    /// Writes through the store's ordinary entry points, not the import path.
    func seed(_ store: MeetingStore) async throws {
        try await store.save(meeting)
        try await store.save([me, ana])
        try await store.save(segments)
        _ = try await store.saveSummary(summary)
        let storedSummary = try await store.summary(meeting.id)
        let claim = try XCTUnwrap(storedSummary?.draft.claims.first)
        try await store.setSummaryClaimFeedback(
            SummaryClaimFeedback.correction("El viernes, no el jueves."),
            for: claim.id,
            meetingID: meeting.id)
        try await store.save([note])
        try await store.save([card], for: meeting.id)
    }
}

/// The app's bundle adapters, over the same public `MeetingBundle` codec.
private struct RoundTripBundleCodec: ExportMeetingBundleDocuments, ImportMeetingBundleDocuments {
    func encodeMeetingBundle(_ document: ExportMeetingBundleDocument) throws -> Data {
        let audioFiles = document.attachments.map {
            MeetingBundle.AudioAttachment(name: $0.channel.rawValue, fileExtension: $0.fileExtension, data: $0.data)
        }
        return try MeetingBundle(
            meeting: document.meeting,
            speakers: document.speakers,
            segments: document.segments,
            summary: document.summary,
            contextItems: document.contextItems,
            companionCards: document.companionCards,
            audioFiles: audioFiles.isEmpty ? nil : audioFiles
        ).encoded()
    }

    func readRemappedBundle(from source: URL) throws -> ImportedMeetingBundleDocument {
        let bundle = try MeetingBundle.decode(Data(contentsOf: source)).remappedForImport()
        return try ImportedMeetingBundleDocument(
            meeting: bundle.meeting,
            speakers: bundle.speakers,
            segments: bundle.segments,
            summary: bundle.summary,
            contextItems: bundle.contextItems,
            companionCards: bundle.companionCards ?? [],
            attachments: (bundle.audioFiles ?? []).map {
                try ImportedMeetingBundleAttachment(name: $0.name, fileExtension: $0.fileExtension, data: $0.data)
            })
    }
}

private struct RoundTripBundleAudio: ExportMeetingBundleFiles {
    let attachments: [ExportMeetingBundleAttachment]

    func readBundleAudio(from relativeDirectory: String) -> [ExportMeetingBundleAttachment] {
        attachments
    }
}

private struct RoundTripBundleStaging: ImportMeetingBundleFiles {
    let root: URL

    func stageBundleAudio(
        _ attachments: [ImportedMeetingBundleAttachment],
        meetingID: MeetingID
    ) throws -> ImportedMeetingBundleAudio {
        let relativeDirectory = "Audio/\(meetingID.rawValue.uuidString)"
        let directory = root.appendingPathComponent(relativeDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for attachment in attachments {
            try attachment.data.write(
                to: directory.appendingPathComponent("\(attachment.channel.rawValue).\(attachment.fileExtension)"))
        }
        return ImportedMeetingBundleAudio(relativeDirectory: relativeDirectory)
    }

    func discardBundleAudio(_ audio: ImportedMeetingBundleAudio) throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent(audio.relativeDirectory))
    }
}
