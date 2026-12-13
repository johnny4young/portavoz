import ApplicationKit
import DiarizationKit
import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit
import TranscriptionKit
import XCTest

/// Drives the shipped use cases end to end over one real store: stop →
/// recovery transcription → diarization and attribution → naming → summary
/// → Markdown export. Only the engines and the summary model are fakes.
final class PostCaptureChainIntegrationTests: XCTestCase {
    func testAStoppedMeetingReachesAMarkdownExportWithSpeakersAndSummary() async throws {
        let fixture = StopRecordingFixture()
        let store = try MeetingStore.inMemory()
        let lifecycle = StopRecordingDependencies(shell: fixture.shell)
        let reserved = fixture.assets
        try await store.beginRecording(fixture.shell, assets: reserved)

        // No live captions: the stop admits a durable transcription from both published channels.
        let stopped = await StopRecording(
            audioFiles: lifecycle, store: store, lifecycle: lifecycle, now: { fixture.now }
        ).execute(fixture.request(
            assets: reserved,
            captions: [],
            capture: StopRecordingCapture(publishedFiles: [
                .system: fixture.publishedFile(), .microphone: fixture.publishedFile(),
            ])))
        guard case .completed(let commit) = stopped else {
            return XCTFail("stop should commit the captured meeting: \(stopped)")
        }
        XCTAssertEqual(commit.meeting.lifecycleState, .processing)
        let queued = try await store.processingJobs(for: fixture.meetingID)
        XCTAssertEqual(queued.map(\.kind), [.transcription])

        let remote = fixture.segment(
            channel: .system, text: "Hola, el presupuesto llega el viernes.", language: "es", start: 0)
        let mine = fixture.segment(
            channel: .microphone, text: "Perfecto, lo reviso el lunes.", language: "es", start: 4)
        let provider = RecordingSummaryProvider(providerID: "chain-test")
        let capabilities = WorkflowCapabilitiesFake(
            transcriptions: [
                .system: FileTranscription(
                    text: remote.text, segments: [remote], audioDuration: 60, processingTime: 1),
                .microphone: FileTranscription(
                    text: mine.text, segments: [mine], audioDuration: 60, processingTime: 1),
            ],
            provider: PostCaptureSummaryProviderSelection(
                provider: provider, providerID: "chain-test", modelID: "test-model", modelRevision: nil),
            preferences: PostCaptureSummaryPreferences(outputLanguage: "es", vocabulary: []),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 3)])
        let naming = NameSpeakersBeforeSummary(
            library: .local(store: store), voices: nil,
            candidates: OneOnOneCalendarFake(), proposer: nil, proposals: store,
            ownerName: { nil }, now: { fixture.now })

        let processed = await ProcessPostCaptureJobs(
            store: store, capabilities: capabilities, naming: naming,
            heartbeatInterval: .seconds(3_600), now: { fixture.now }
        ).execute(.init(owner: "chain-owner"))

        XCTAssertTrue(processed.issues.isEmpty, "\(processed.issues)")
        let jobs = try await store.processingJobs(for: fixture.meetingID)
        func states(_ kind: ProcessingJobKind) -> [ProcessingJobState] {
            jobs.filter { $0.kind == kind }.map(\.state)
        }
        XCTAssertEqual(jobs.count, 4)
        XCTAssertEqual(states(.transcription), [.succeeded])
        XCTAssertEqual(states(.diarization), [.succeeded])
        // Naming supersedes the label-cast summary; the lane re-admits it for the named cast.
        XCTAssertEqual(Set(states(.summary)), [.cancelled, .succeeded])
        let storedDetail = try await store.detail(fixture.meetingID)
        let detail = try XCTUnwrap(storedDetail)
        XCTAssertEqual(detail.meeting.lifecycleState, .ready)
        XCTAssertEqual(detail.meeting.language, "es")
        let nameByID = Dictionary(uniqueKeysWithValues: detail.speakers.map {
            ($0.id, $0.displayName ?? $0.label)
        })
        XCTAssertEqual(detail.segments.map(\.text), [remote.text, mine.text])
        XCTAssertEqual(detail.segments.map { $0.speakerID.flatMap { nameByID[$0] } }, ["Ana", "Me"])

        let requests = await provider.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.speakers.compactMap(\.displayName), ["Ana"],
                       "the summary is built after naming")
        let storedSummary = try await store.summary(fixture.meetingID)
        XCTAssertEqual(storedSummary?.draft.markdown, "Summary in es")
        let actions = await capabilities.actionMeetingIDs()
        XCTAssertEqual(actions, [fixture.meetingID])
        let notes = try await store.contextItems(for: fixture.meetingID)
        XCTAssertEqual(notes.map(\.content), ["Ship locally"], "notes taken while recording survive the chain")

        let exported = try await ExportMeetingDocument(
            library: .local(store: store), documents: MarkdownDocumentRenderer()
        ).execute(ExportMeetingDocumentRequest(meetingID: fixture.meetingID, format: .markdown))
        guard case .markdown(let markdown) = exported else {
            return XCTFail("a Markdown export without a destination returns the text: \(exported)")
        }
        XCTAssertTrue(markdown.hasPrefix("# \(fixture.shell.title)\n"), markdown)
        XCTAssertTrue(markdown.contains("## Summary (v1 · es)\n\nSummary in es"), markdown)
        XCTAssertTrue(markdown.contains("- **[00:00] Ana:** \(remote.text)"), markdown)
        XCTAssertTrue(markdown.contains("- **[00:04] Me:** \(mine.text)"), markdown)
    }
}

/// The app's Markdown renderer is the public `MeetingExporter`; other
/// formats are outside this chain.
private struct MarkdownDocumentRenderer: MeetingDocumentRendering {
    struct Unsupported: Error {}

    func markdown(from content: MeetingDocumentContent) -> String {
        MeetingExporter.markdown(
            meeting: content.meeting,
            speakers: content.speakers,
            segments: content.segments,
            summary: content.summary,
            summaryVersion: content.summaryVersion,
            correctionProvenance: content.correctionProvenance,
            translationLanguage: content.translationLanguage)
    }

    func pdf(fromMarkdown markdown: String) throws -> Data { throw Unsupported() }

    func subtitles(from content: MeetingDocumentContent, format: MeetingSubtitleFormat) throws -> String {
        throw Unsupported()
    }
}

