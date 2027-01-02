import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit
import XCTest

@testable import PortavozCLIKit
@testable import portavoz_app

final class MeetingExportLanguageTests: XCTestCase {
    func testACorrectionKeepsTheLabelsOfAMeetingWithoutALanguageInTheSummaryLanguage() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000))
        let line = TranscriptSegment(
            meetingID: meeting.id, channel: .system, text: "Hola.", startTime: 0, endTime: 2, isFinal: true)
        try await store.save(meeting)
        try await store.save([line])
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: meeting.id, recipeID: Recipe.general.id, language: "es", markdown: "Viejo.",
            actionItems: []))
        _ = try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
            meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
            targetSegmentIDs: [line.id], kind: .replaceText(text: "Hola a todos.", language: nil),
            sourceDeviceID: UUID(), createdAt: Date(timeIntervalSince1970: 2_000)))

        let renderers: [any MeetingDocumentRendering] = [AppMeetingDocumentRenderer(), CLIMeetingDocumentRenderer()]
        for documents in renderers {
            func export(_ format: MeetingDocumentFormat) async throws -> String {
                let document = try await PrepareMeetingDocument(library: .local(store: store), documents: documents)
                    .execute(.init(
                        meetingID: meeting.id, format: format,
                        options: MeetingDocumentOptions(includeCorrectionProvenance: true)))
                return String(decoding: document.data, as: UTF8.self)
            }
            let markdown = try await export(.markdown)
            XCTAssertFalse(markdown.contains("Viejo."), "the summary predates the correction")
            XCTAssertTrue(markdown.contains("## Transcripción\n"), "\(documents): \(markdown)")
            let subtitles = try await export(.srt)
            XCTAssertTrue(subtitles.contains("[Corregido] Hola a todos."), "\(documents): \(subtitles)")
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = try await MarkdownVaultAutoSyncModel.exportCorrectedMeeting(meeting.id, store: store, to: folder)
        let text = try String(contentsOf: note.fileURL, encoding: .utf8)
        XCTAssertFalse(text.contains("Viejo."))
        XCTAssertTrue(text.contains("## Transcripción\n"), text)
    }
}
