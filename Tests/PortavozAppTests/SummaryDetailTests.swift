import ApplicationKit
@testable import IntelligenceKit
import PortavozCore
import XCTest
@testable import portavoz_app

final class SummaryFailureCopyTests: XCTestCase {
    func testAFailedLocalRunSaysItCouldNotFinishInsteadOfAskingForSetup() {
        XCTAssertEqual(SummarySetupIssue.localEngineFailed.title, "Summary couldn’t finish")
        XCTAssertTrue(SummarySetupIssue.localEngineFailed.message.contains("shorter detail level"))
        XCTAssertEqual(SummarySetupIssue.mlxModelNotDownloaded.title, "Summary needs setup")
    }

    func testACloudOllamaModelIsNamedBeforeAndAfterTheRequest() {
        let listed = [
            LocalSummaryModel(name: "notes:latest", parameterSize: "", bytes: 0, isRemote: true),
            LocalSummaryModel(name: "llama3.2:latest", parameterSize: "3.2B", bytes: 1)
        ]
        XCTAssertTrue(SummaryEngineCapabilityNotice.runsInCloud("gemma4:cloud", listed: []))
        XCTAssertTrue(SummaryEngineCapabilityNotice.runsInCloud("notes:latest", listed: listed))
        XCTAssertTrue(SummaryEngineCapabilityNotice.runsInCloud("notes", listed: listed))
        XCTAssertTrue(SummaryEngineCapabilityNotice.runsInCloud("library/notes", listed: listed))
        XCTAssertFalse(SummaryEngineCapabilityNotice.runsInCloud("llama3.2:latest", listed: listed))
        XCTAssertFalse(SummaryEngineCapabilityNotice.runsInCloud("", listed: listed))
        XCTAssertEqual(SummarySetupIssue.ollamaModelInCloud.title, "Summary needs setup")
        XCTAssertTrue(SummarySetupIssue.ollamaModelInCloud.message.contains("sent nothing"))
    }

    func testDetailedAsksToStopInsteadOfEnumerating() throws {
        let directive = try XCTUnwrap(SummaryDetail.detailed.summaryDirective)
        XCTAssertTrue(directive.contains("Never repeat a point"))
        XCTAssertTrue(directive.contains("stop once the material is covered"))
    }

    func testSummaryWithoutTheActionItemsKeyStillParses() throws {
        let summary = try OpenAICompatibleSummaryProvider.parseStructured(
            #"{"overview": "Ship it.", "sections": [{"heading": "Decisions", "bullets": ["Ship Friday"]}]}"#)

        XCTAssertEqual(summary.overview, "Ship it.")
        XCTAssertEqual(summary.sections.first?.bullets, ["Ship Friday"])
        XCTAssertTrue(summary.actionItems.isEmpty)
    }
}

final class SummaryDetailTests: XCTestCase {
    func testStandardKeepsTheHistoricalPrompts() {
        let historical = PromptFactory.summaryInstructions(
            recipe: .general, targetLanguage: "en", glossary: [])
        XCTAssertEqual(
            PromptFactory.summaryInstructions(
                recipe: .general, targetLanguage: "en", glossary: [], detail: .standard),
            historical)
        XCTAssertTrue(
            PromptFactory.notesInstructions(targetLanguage: "en", glossary: [])
                .contains("at most \(SummaryDetail.standard.noteBullets) terse bullet points"))
    }

    func testBriefAndDetailedAddTheirDirective() throws {
        for level in [SummaryDetail.brief, .detailed] {
            let directive = try XCTUnwrap(level.summaryDirective)
            XCTAssertTrue(
                PromptFactory.summaryInstructions(
                    recipe: .general, targetLanguage: "es", glossary: [], detail: level)
                    .contains(directive))
        }
        XCTAssertGreaterThan(SummaryDetail.detailed.noteBullets, SummaryDetail.standard.noteBullets)
        XCTAssertTrue(
            PromptFactory.notesInstructions(targetLanguage: "en", glossary: [], detail: .detailed)
                .contains("at most \(SummaryDetail.detailed.noteBullets) terse bullet points"))
    }

    func testOnlyNonStandardDetailChangesTheFingerprint() {
        let meetingID = MeetingID()
        let speaker = Speaker(meetingID: meetingID, label: "S1")
        let segment = TranscriptSegment(
            meetingID: meetingID, speakerID: speaker.id, channel: .system,
            text: "Ship on Friday", language: "en", startTime: 0, endTime: 2, isFinal: true)
        func fingerprint(_ detail: SummaryDetail?) -> String {
            var request = SummaryRequest(
                meetingID: meetingID, segments: [segment], speakers: [speaker], recipe: .general)
            if let detail { request.detail = detail }
            return SummaryFingerprint.compute(request: request, providerID: "fm")
        }

        XCTAssertEqual(fingerprint(nil), fingerprint(.standard))
        XCTAssertEqual(Set(SummaryDetail.allCases.map(fingerprint)).count, SummaryDetail.allCases.count)
    }
}
