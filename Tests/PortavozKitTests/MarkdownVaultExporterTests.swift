import Foundation
import IntegrationsKit
import PortavozCore
import XCTest

final class MarkdownVaultExporterTests: XCTestCase {
    func testExportCreatesYAMLFrontmatterManagedBlockAndPreservesUserNotesOnResync() throws {
        let vault = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-vault-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vault) }

        let startedAt = Date(timeIntervalSince1970: 1_760_000_000)
        var meeting = Meeting(title: "Q4 Architecture: \"WAL\" Review", startedAt: startedAt)
        meeting.endedAt = startedAt.addingTimeInterval(1_800)
        meeting.lifecycleState = .ready
        let speaker = Speaker(id: SpeakerID(), meetingID: meeting.id, label: "S1", displayName: "Carlos")
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .microphone,
            text: "We will enable WAL mode before Friday.",
            startTime: 12,
            endTime: 17,
            isFinal: true)
        let action = ActionItem(
            text: "Enable WAL mode",
            ownerSpeakerID: speaker.id,
            deadlineText: "Friday")
        let summary = SummaryDraft(
            meetingID: meeting.id,
            recipeID: Recipe.designReview.id,
            language: "en",
            markdown: "Agreed to enable WAL pooling.\n\n## Decisions\n- Adopt DatabasePool.",
            actionItems: [action])
        let first = try MarkdownVaultExporter.export(
            meeting: meeting, speakers: [speaker], segments: [segment], summary: summary, to: vault)
        XCTAssertTrue(first.created)
        let initialContent = try String(contentsOf: first.fileURL, encoding: .utf8)
        XCTAssertTrue(initialContent.contains("template: \"design-review\""))
        XCTAssertTrue(initialContent.contains("duration_minutes: 30"))
        XCTAssertTrue(initialContent.contains(MarkdownVaultExporter.managedStartMarker))
        XCTAssertTrue(initialContent.contains(MarkdownVaultExporter.managedEndMarker))
        XCTAssertTrue(initialContent.contains("- [ ] Enable WAL mode — *Carlos* (due: Friday)"))
        XCTAssertTrue(initialContent.contains("**[00:12] Carlos:** We will enable WAL mode before Friday."))

        // Simulate user adding Obsidian links and reflections outside the managed markers.
        let editedByUser = initialContent.replacingOccurrences(
            of: MarkdownVaultExporter.managedStartMarker,
            with: "[[Projects/Portavoz]]\n\n\(MarkdownVaultExporter.managedStartMarker)"
        ) + "\n## My private follow-up\nCheck latency graph tomorrow.\n"
        try editedByUser.write(to: first.fileURL, atomically: true, encoding: .utf8)

        let second = try MarkdownVaultExporter.export(
            meeting: meeting, speakers: [speaker], segments: [segment], summary: summary, to: vault)
        XCTAssertFalse(second.created)
        XCTAssertEqual(second.fileURL, first.fileURL)
        let updatedContent = try String(contentsOf: second.fileURL, encoding: .utf8)
        XCTAssertTrue(updatedContent.contains("[[Projects/Portavoz]]"), "user notes above start marker must be preserved")
        XCTAssertTrue(
            updatedContent.contains("## My private follow-up\nCheck latency graph tomorrow."),
            "user notes below end marker must be preserved")
    }

    func testMergeAppendsManagedBlockWhenExistingFileHasNoMarkers() throws {
        let merged = try MarkdownVaultExporter.merge(
            existing: "# My Existing Note\nDo not erase this.",
            frontmatter: "---\ntitle: \"Test\"\n---",
            managedBlock: "\(MarkdownVaultExporter.managedStartMarker)\n# Test\n\(MarkdownVaultExporter.managedEndMarker)")
        XCTAssertTrue(merged.contains("# My Existing Note\nDo not erase this."))
        XCTAssertTrue(merged.contains(MarkdownVaultExporter.managedStartMarker))
        XCTAssertTrue(merged.contains(MarkdownVaultExporter.managedEndMarker))
    }

    func testUnreadableExistingFileIsNeverOverwrittenAndMarkerInjectionIsNeutralized() throws {
        let vault = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-vault-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vault) }

        let meeting = Meeting(title: "Safety <!-- portavoz:end --> Test", startedAt: Date())
        let targetFile = vault.appendingPathComponent(MarkdownVaultExporter.fileName(for: meeting))
        // Invalid UTF-8 bytes must cause export to abort instead of clobbering the file.
        let invalidUTF8 = Data([0xFF, 0xFE, 0x00, 0x41])
        try invalidUTF8.write(to: targetFile)
        XCTAssertThrowsError(
            try MarkdownVaultExporter.export(
                meeting: meeting, speakers: [], segments: [], summary: nil, to: vault)
        ) { error in
            XCTAssertEqual(error as? MarkdownVaultExportError, .unreadableExistingFile)
        }
        XCTAssertEqual(try Data(contentsOf: targetFile), invalidUTF8, "existing unreadable file must stay untouched")

        try FileManager.default.removeItem(at: targetFile)
        let injected = TranscriptSegment(
            meetingID: meeting.id,
            channel: .microphone,
            text: "Injected <!-- portavoz:end --> payload",
            startTime: 5,
            endTime: 10,
            isFinal: true)
        let first = try MarkdownVaultExporter.export(
            meeting: meeting, speakers: [], segments: [injected], summary: nil, to: vault)
        let second = try MarkdownVaultExporter.export(
            meeting: meeting, speakers: [], segments: [injected], summary: nil, to: vault)
        XCTAssertFalse(second.wroteChanges, "resync with identical content must be a no-op")
        let content = try String(contentsOf: first.fileURL, encoding: .utf8)
        XCTAssertEqual(
            content.components(separatedBy: MarkdownVaultExporter.managedEndMarker).count - 1,
            1,
            "injected end markers in content must be neutralized")

        // Rename updates the existing file (reusing *-shortID.md) and refreshes frontmatter.
        var renamed = meeting
        renamed.title = "Renamed Safety Check"
        let third = try MarkdownVaultExporter.export(
            meeting: renamed, speakers: [], segments: [injected], summary: nil, to: vault)
        XCTAssertEqual(third.fileURL, first.fileURL, "renaming a meeting must reuse existing *-shortID.md file")
        let renamedContent = try String(contentsOf: third.fileURL, encoding: .utf8)
        XCTAssertTrue(renamedContent.contains("title: \"Renamed Safety Check\""))
    }

    func testCRLFNoteKeepsUserLineEndingsAndResyncIsANoOp() throws {
        let vault = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-vault-crlf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vault) }

        let meeting = Meeting(title: "CRLF Check", startedAt: Date())
        let segment = TranscriptSegment(
            meetingID: meeting.id, channel: .microphone, text: "Hello there.",
            startTime: 1, endTime: 2, isFinal: true)
        let first = try MarkdownVaultExporter.export(
            meeting: meeting, speakers: [], segments: [segment], summary: nil, to: vault)
        let generated = try String(contentsOf: first.fileURL, encoding: .utf8)
        let userPrefix = "My Windows note\r\nSecond line\r\n\r\n"
        let crlfFile = generated
            .replacingOccurrences(
                of: MarkdownVaultExporter.managedStartMarker,
                with: userPrefix + MarkdownVaultExporter.managedStartMarker)
            .replacingOccurrences(of: "\n", with: "\r\n")
            .replacingOccurrences(of: "\r\r\n", with: "\r\n")
        try Data(crlfFile.utf8).write(to: first.fileURL)

        let second = try MarkdownVaultExporter.export(
            meeting: meeting, speakers: [], segments: [segment], summary: nil, to: vault)

        XCTAssertFalse(second.wroteChanges)
        let content = try String(contentsOf: first.fileURL, encoding: .utf8)
        XCTAssertEqual(content, crlfFile)
        XCTAssertTrue(content.contains(userPrefix))
    }

    func testDanglingSymlinkDestinationIsRejected() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-vault-dangling-\(UUID().uuidString)", isDirectory: true)
        let vault = base.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let meeting = Meeting(title: "Dangling Check", startedAt: Date())
        let danglingTarget = vault.appendingPathComponent(MarkdownVaultExporter.fileName(for: meeting))
        let nonexistentOutside = base.appendingPathComponent("does-not-exist.md")
        try FileManager.default.createSymbolicLink(at: danglingTarget, withDestinationURL: nonexistentOutside)

        XCTAssertThrowsError(
            try MarkdownVaultExporter.export(
                meeting: meeting, speakers: [], segments: [], summary: nil, to: vault)
        ) { error in
            XCTAssertEqual(error as? MarkdownVaultExportError, .symlinkNotAllowed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: nonexistentOutside.path))
    }

    func testExportRejectsSymlinkVaultAndSymlinkDestination() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-vault-symlink-\(UUID().uuidString)", isDirectory: true)
        let realVault = base.appendingPathComponent("real", isDirectory: true)
        let linkedVault = base.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: realVault, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedVault, withDestinationURL: realVault)
        defer { try? FileManager.default.removeItem(at: base) }

        let meeting = Meeting(title: "Security Check", startedAt: Date())
        XCTAssertThrowsError(
            try MarkdownVaultExporter.export(
                meeting: meeting, speakers: [], segments: [], summary: nil, to: linkedVault)
        ) { error in
            XCTAssertEqual(error as? MarkdownVaultExportError, .symlinkNotAllowed)
        }

        let targetFile = realVault.appendingPathComponent(MarkdownVaultExporter.fileName(for: meeting))
        let outsideFile = base.appendingPathComponent("outside.md")
        try "secret".write(to: outsideFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: targetFile, withDestinationURL: outsideFile)

        XCTAssertThrowsError(
            try MarkdownVaultExporter.export(
                meeting: meeting, speakers: [], segments: [], summary: nil, to: realVault)
        ) { error in
            XCTAssertEqual(error as? MarkdownVaultExportError, .symlinkNotAllowed)
        }
        XCTAssertEqual(try String(contentsOf: outsideFile, encoding: .utf8), "secret")
    }

    func testExportStripsCanonicalActionItemsHeadingFromSummaryBeforeAppendingLiveItems() {
        let meeting = Meeting(title: "Dedup Check", startedAt: Date(timeIntervalSince1970: 1_760_000_000))
        let speaker = Speaker(id: SpeakerID(), meetingID: meeting.id, label: "S1", displayName: "Ana")
        let item = ActionItem(
            text: "Ship vault dedup",
            ownerSpeakerID: speaker.id,
            deadlineText: "Monday",
            isDone: true)
        let englishSummary = SummaryDraft(
            meetingID: meeting.id,
            recipeID: Recipe.general.id,
            language: "en",
            markdown: "Overview.\n\n## Decisions\n- Keep one list.\n\n## Action Items\n- [ ] Ship vault dedup — S1",
            actionItems: [item])
        let englishBlock = MarkdownVaultExporter.renderManagedBlock(
            meeting: meeting,
            speakers: [speaker],
            transcriptLines: [],
            summary: englishSummary)
        XCTAssertEqual(
            englishBlock.components(separatedBy: "## Action Items").count - 1,
            1,
            "vault export must not emit duplicate Action Items headings")
        XCTAssertTrue(englishBlock.contains("- [x] Ship vault dedup — *Ana* (due: Monday)"))

        let spanishSummary = SummaryDraft(
            meetingID: meeting.id,
            recipeID: Recipe.general.id,
            language: "es",
            markdown: "Resumen.\n\n## Pendientes\n- [ ] Ship vault dedup — S1",
            actionItems: [item])
        let spanishBlock = MarkdownVaultExporter.renderManagedBlock(
            meeting: meeting,
            speakers: [speaker],
            transcriptLines: [],
            summary: spanishSummary)
        XCTAssertFalse(spanishBlock.contains("## Action Items"))
        XCTAssertEqual(spanishBlock.components(separatedBy: "## Pendientes").count - 1, 1)
        XCTAssertTrue(spanishBlock.contains("- [x] Ship vault dedup — *Ana* (Monday)"))
        XCTAssertFalse(spanishBlock.contains("due:"))
    }

    func testTranscriptHeadingFollowsSummaryThenMeetingLanguage() {
        let spanishMeeting = Meeting(
            title: "Planificación",
            startedAt: Date(timeIntervalSince1970: 1_760_000_000),
            language: "es")
        let englishMeeting = Meeting(
            title: "Planning",
            startedAt: Date(timeIntervalSince1970: 1_760_000_000),
            language: "en")
        let line = MarkdownVaultTranscriptLine(
            startTime: 12,
            speaker: "Ana",
            text: "Listo.")

        let spanishFromMeeting = MarkdownVaultExporter.renderManagedBlock(
            meeting: spanishMeeting,
            speakers: [],
            transcriptLines: [line],
            summary: nil)
        XCTAssertTrue(spanishFromMeeting.contains("## Transcripción"))
        XCTAssertFalse(spanishFromMeeting.contains("## Transcript"))

        let spanishSummary = SummaryDraft(
            meetingID: englishMeeting.id,
            recipeID: Recipe.general.id,
            language: "es-CO",
            markdown: "Resumen.",
            actionItems: [])
        let spanishFromSummary = MarkdownVaultExporter.renderManagedBlock(
            meeting: englishMeeting,
            speakers: [],
            transcriptLines: [line],
            summary: spanishSummary)
        XCTAssertTrue(spanishFromSummary.contains("## Transcripción"))
        XCTAssertFalse(spanishFromSummary.contains("## Transcript"))

        let englishBlock = MarkdownVaultExporter.renderManagedBlock(
            meeting: englishMeeting,
            speakers: [],
            transcriptLines: [line],
            summary: nil)
        XCTAssertTrue(englishBlock.contains("## Transcript"))
        XCTAssertFalse(englishBlock.contains("## Transcripción"))

        let item = ActionItem(text: "Enviar", deadlineText: "Lunes")
        let blankOnSpanish = SummaryDraft(
            meetingID: spanishMeeting.id,
            recipeID: Recipe.general.id,
            language: "und",
            markdown: "Resumen.",
            actionItems: [item])
        let blankBlock = MarkdownVaultExporter.renderManagedBlock(
            meeting: spanishMeeting,
            speakers: [],
            transcriptLines: [line],
            summary: blankOnSpanish)
        XCTAssertTrue(blankBlock.contains("## Pendientes"))
        XCTAssertTrue(blankBlock.contains("## Transcripción"))
        XCTAssertFalse(blankBlock.contains("due:"))

        let untrimmedSpanish = SummaryDraft(
            meetingID: englishMeeting.id,
            recipeID: Recipe.general.id,
            language: "  es-CO",
            markdown: "Resumen.",
            actionItems: [item])
        let untrimmedBlock = MarkdownVaultExporter.renderManagedBlock(
            meeting: englishMeeting,
            speakers: [],
            transcriptLines: [line],
            summary: untrimmedSpanish)
        XCTAssertTrue(untrimmedBlock.contains("## Pendientes"))
        XCTAssertTrue(untrimmedBlock.contains("## Transcripción"))
        XCTAssertFalse(untrimmedBlock.contains("due:"))

        let estonianSummary = SummaryDraft(
            meetingID: englishMeeting.id,
            recipeID: Recipe.general.id,
            language: "est",
            markdown: "Kokkuvõte.",
            actionItems: [item])
        let estonianBlock = MarkdownVaultExporter.renderManagedBlock(
            meeting: englishMeeting,
            speakers: [],
            transcriptLines: [line],
            summary: estonianSummary)
        XCTAssertTrue(estonianBlock.contains("## Action Items"))
        XCTAssertTrue(estonianBlock.contains("(due: Lunes)"))
        XCTAssertFalse(estonianBlock.contains("## Pendientes"))
    }
}
