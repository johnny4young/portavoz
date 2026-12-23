import AVFoundation
import ApplicationKit
import Foundation
import PortavozCore
import XCTest
@testable import portavoz_app
@testable import PortavozTestSupport

final class AudioImportBatchIntegrationTests: XCTestCase {
    func testNativeBatchPublishesEveryPageWithoutDiarizerAssets() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let processor = try XCTUnwrap(AudioImportUITestFixture.makeIfRequested(arguments: [
            "-use-temp-store", "-audio-import-ui-fixture", "-audio-import-diarizer-unavailable"
        ]))
        let sources = try makeAudioSelection(in: fixture.directory)
        let originals = try sources.map { try Data(contentsOf: $0) }
        var inputs: [AudioImportRequest] = []
        for (index, source) in sources.enumerated() {
            inputs.append(try await fixture.files.prepareSelection(
                source, meetingID: MeetingID(), title: "Synthetic audio \(index)",
                preferences: .init(transcriptLanguage: .automatic,
                                   summaryLanguage: .followSpokenLanguage,
                                   summaryFallbackLanguage: .english, vocabulary: [])))
        }
        _ = try await fixture.store.enqueueAudioImports(inputs)
        let worker = ProcessAudioImports(store: fixture.store, files: fixture.files,
                                        makeProcessor: { processor }, summaries: processor)
        let processed = try await worker.execute(.init())
        XCTAssertEqual(processed, 21)
        let first = try await fixture.store.audioImportQueuePage()
        let last = try await fixture.store.audioImportQueuePage(offset: 20)
        XCTAssertEqual(first.total, 21)
        XCTAssertEqual(first.unfinished, 0)
        XCTAssertEqual(first.entries.count, 20)
        XCTAssertEqual(last.entries.count, 1)
        XCTAssertFalse(last.hasNext)
        XCTAssertEqual(Set((first.entries + last.entries).map(\.id)), Set(inputs.map(\.meetingID)))
        for (index, input) in inputs.enumerated() {
            let loaded = try await fixture.store.detail(input.meetingID)
            let detail = try XCTUnwrap(loaded)
            XCTAssertEqual(detail.meeting.lifecycleState, .ready)
            XCTAssertEqual(detail.segments.map(\.text), ["No envíes 2. Don’t send 2."])
            XCTAssertTrue(detail.speakers.isEmpty)
            let job = try XCTUnwrap((first.entries + last.entries).first { $0.id == input.meetingID })
            XCTAssertEqual(job.job.state, .succeeded)
            let copy = fixture.root.appendingPathComponent(input.copyDirectory + "/system.wav")
            XCTAssertEqual(try Data(contentsOf: copy), originals[index])
            XCTAssertEqual(try Data(contentsOf: sources[index]), originals[index])
        }
    }

    @MainActor
    func testEveryWayAnImportComesBackWakesTheSummaryItOwes() async throws {
        let wakes: [(String, @MainActor (AppServices, MeetingID) async throws -> Void)] = [
            ("settled", { $0.audioImportCompleted($1) }),
            ("drained", { services, _ in services.audioImportWorkFinished() }),
            ("restored", { services, id in
                try await services.store.delete(id)
                try await services.restoreLibraryMeeting(id)
            })
        ]
        for (name, wake) in wakes { try await assertWakesSummary(name, wake) }
    }

    @MainActor
    func testAWaitingImportResumesWhenTheRecordingOrTheOtherModelEnds() async throws {
        for modelEnds in [false, true] {
            let fixture = try ImportQueueFixture()
            defer { fixture.remove() }
            let services = try AppServices(arguments: ["-use-temp-store"], environment: [:])
            defer { services.recordingPhaseDidChange(.idle) }
            services.startResourcePressureMonitoring()
            services.recordingPhaseDidChange(.recording)
            let ledger = services.modelResidencyLedger
            let load = try XCTUnwrap(ledger.beginLoad(.languageIntelligence))
            XCTAssertTrue(ledger.finishLoad(load, measuredFootprintBytes: nil))
            let use = try XCTUnwrap(ledger.beginUse(.languageIntelligence))
            services.audioImports.showPage(0)
            try FileManager.default.removeItem(at: fixture.source)
            let input = AudioImportRequest(
                meetingID: MeetingID(), copyID: UUID(), title: "Waiting", fileExtension: "wav",
                sourceByteCount: 1_024, sourceModifiedAt: Date(), sourceBookmark: Data([1]),
                preferences: .init(
                    transcriptLanguage: .automatic, summaryLanguage: .followSpokenLanguage,
                    summaryFallbackLanguage: .english, vocabulary: []))
            _ = try await services.store.enqueueAudioImports([input])
            let shown = await TestPolling.until { services.audioImports.page.unfinished == 1 }
            XCTAssertTrue(shown)

            if modelEnds { ledger.finishUse(use) } else { services.recordingPhaseDidChange(.idle) }

            // The file is gone, so being claimed at all ends the wait as a failure.
            let claimed = await TestPolling.untilAsync {
                (try? await services.store.processingJobs(for: input.meetingID).map(\.state)) == [.failed]
            }
            XCTAssertTrue(claimed, "model ended: \(modelEnds)")
            await services.audioImports.suspend()
        }
    }

    @MainActor
    private func assertWakesSummary(
        _ name: String, _ wake: @MainActor (AppServices, MeetingID) async throws -> Void
    ) async throws {
        let services = try AppServices(arguments: ["-use-temp-store"], environment: [:])
        let meeting = Meeting(title: "Imported", startedAt: Date(), endedAt: Date(), lifecycleState: .captured)
        try await services.store.save(meeting)
        // Without a transcript the attempt ends before any engine is asked.
        _ = try await services.store.enqueueProcessingJobs(
            for: meeting.id,
            requests: [ProcessingJobRequest(kind: .summary, inputFingerprint: "owed", maxAttempts: 3)])

        try await wake(services, meeting.id)

        let attempted = await TestPolling.untilAsync {
            (try? await services.store.processingJobs(for: meeting.id).map(\.attempt)) == [1]
        }
        XCTAssertTrue(attempted, name)
    }

    private func makeAudioSelection(in directory: URL) throws -> [URL] {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600))
        buffer.frameLength = 1_600
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        return try (0..<21).map { index in
            // Distinct PCM makes swapped copies observable; the first is silent.
            for sample in 0..<1_600 {
                samples[sample] = Float(index) / 64 * (sample.isMultiple(of: 2) ? 1 : -1)
            }
            let url = directory.appendingPathComponent("Audio \(index).wav")
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
            return url
        }
    }
}
