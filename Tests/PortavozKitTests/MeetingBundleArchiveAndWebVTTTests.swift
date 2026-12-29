import ApplicationKit
import Foundation
@testable import IntegrationsKit
import PortavozCore
import StorageKit
import Synchronization
import XCTest

final class MeetingBundleArchiveAndWebVTTTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-bundle-v2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testWebVTTEscapesSpeakerNameAndCueTextWhileSRTStaysUnchanged() {
        let meetingID = MeetingID()
        let speaker = Speaker(meetingID: meetingID, label: "S1", displayName: "R&D <sales>")
        let segment = TranscriptSegment(
            meetingID: meetingID,
            speakerID: speaker.id,
            channel: .system,
            text: "Check A & B <x> > y",
            startTime: 1.0,
            endTime: 3.5,
            isFinal: true)

        let vtt = SubtitleExport.render(.vtt, segments: [segment], speakers: [speaker])
        XCTAssertTrue(vtt.contains("R&amp;D &lt;sales&gt;: Check A &amp; B &lt;x&gt; &gt; y"), vtt)
        XCTAssertFalse(vtt.contains("<sales>"), vtt)
        XCTAssertFalse(vtt.contains("<x>"), vtt)

        let srt = SubtitleExport.render(.srt, segments: [segment], speakers: [speaker])
        XCTAssertTrue(srt.contains("R&D <sales>: Check A & B <x> > y"), srt)
    }

    /// Regression from issue #434: a transcript that literally spells an
    /// entity (`&amp;`) must be escaped again in WebVTT so viewers see the
    /// original spelling instead of a decoded `&`. A cue-count or timing check
    /// alone cannot catch this, so the assertions pin the exact cue text.
    func testWebVTTEscapesLiteralEntityTextWhileSRTKeepsItVerbatim() {
        let segment = TranscriptSegment(
            meetingID: MeetingID(),
            channel: .system,
            text: "Type &amp; literally.",
            startTime: 1.0,
            endTime: 3.0,
            isFinal: true)

        let vtt = SubtitleExport.render(.vtt, segments: [segment], speakers: [])
        XCTAssertEqual(
            vtt,
            "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nType &amp;amp; literally.\n",
            vtt)

        let srt = SubtitleExport.render(.srt, segments: [segment], speakers: [])
        XCTAssertEqual(
            srt,
            "1\n00:00:01,000 --> 00:00:03,000\nType &amp; literally.\n",
            srt)
    }

    func testWebVTTEscapesLiteralEntityInSpeakerName() {
        let meetingID = MeetingID()
        let speaker = Speaker(meetingID: meetingID, label: "S1", displayName: "Q&amp;A host")
        let segment = TranscriptSegment(
            meetingID: meetingID,
            speakerID: speaker.id,
            channel: .system,
            text: "Welcome.",
            startTime: 1.0,
            endTime: 3.0,
            isFinal: true)

        let vtt = SubtitleExport.render(.vtt, segments: [segment], speakers: [speaker])
        XCTAssertTrue(vtt.contains("\nQ&amp;amp;A host: Welcome.\n"), vtt)

        let srt = SubtitleExport.render(.srt, segments: [segment], speakers: [speaker])
        XCTAssertTrue(srt.contains("\nQ&amp;A host: Welcome.\n"), srt)
    }

    func testV2ArchiveStreamsBinaryAudioWithoutBase64AndRoundTrips() throws {
        let systemAudio = directory.appendingPathComponent("system.caf")
        let micAudio = directory.appendingPathComponent("microphone.caf")
        // Larger than two 64 KB chunks to exercise multi-chunk streaming + CRC-32.
        let systemPayload = Data((0..<(150_000)).map { UInt8($0 & 0xFF) })
        let micPayload = Data((0..<(90_000)).map { UInt8(($0 * 7) & 0xFF) })
        try systemPayload.write(to: systemAudio)
        try micPayload.write(to: micAudio)

        let meeting = Meeting(title: "Quarterly Review", startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        let speaker = Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana")
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: "Let's ship v2.",
            startTime: 0,
            endTime: 2,
            isFinal: true)
        let bundle = MeetingBundle(meeting: meeting, speakers: [speaker], segments: [segment])

        let archiveURL = directory.appendingPathComponent("meeting.portavoz")
        try MeetingBundleArchive.writeV2(
            bundle: bundle,
            audioFiles: [
                .init(name: "system", fileExtension: "caf", sourceURL: systemAudio),
                .init(name: "microphone", fileExtension: "caf", sourceURL: micAudio),
            ],
            to: archiveURL)

        XCTAssertTrue(try MeetingBundleArchive.isV2Archive(at: archiveURL))
        // Store-mode ZIP carries raw bytes rather than +33% base64 JSON expansion.
        let archiveSize = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: archiveURL.path)[.size] as? NSNumber
        ).intValue
        XCTAssertLessThan(archiveSize, systemPayload.count + micPayload.count + 8_192)

        let extractDir = directory.appendingPathComponent("extracted", isDirectory: true)
        let readResult = try MeetingBundleArchive.readBundle(
            from: archiveURL,
            extractAudioTo: extractDir)

        XCTAssertEqual(readResult.bundle.formatVersion, 2)
        XCTAssertNil(readResult.bundle.audioFiles)
        XCTAssertEqual(readResult.bundle.audioManifest?.count, 2)
        XCTAssertEqual(readResult.bundle.meeting.title, "Quarterly Review")
        XCTAssertEqual(readResult.extractedAudio.count, 2)

        let extractedSystem = try XCTUnwrap(readResult.extractedAudio.first { $0.name == "system" })
        let extractedMic = try XCTUnwrap(readResult.extractedAudio.first { $0.name == "microphone" })
        XCTAssertEqual(try Data(contentsOf: extractedSystem.fileURL), systemPayload)
        XCTAssertEqual(try Data(contentsOf: extractedMic.fileURL), micPayload)
    }

    func testLegacyV1BundleStillDecodesAndOversizedLegacyV1IsRejected() throws {
        let meeting = Meeting(title: "Legacy Meeting", startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        let legacyBundle = MeetingBundle(
            meeting: meeting,
            speakers: [],
            segments: [],
            audioFiles: [
                MeetingBundle.AudioAttachment(
                    name: "microphone",
                    fileExtension: "caf",
                    data: Data(repeating: 0x2A, count: 512))
            ])
        let legacyURL = directory.appendingPathComponent("legacy.portavoz")
        try legacyBundle.encoded().write(to: legacyURL)

        XCTAssertFalse(try MeetingBundleArchive.isV2Archive(at: legacyURL))
        let loaded = try MeetingBundleArchive.readBundle(from: legacyURL)
        XCTAssertEqual(loaded.bundle.formatVersion, 1)
        XCTAssertEqual(loaded.bundle.meeting.title, "Legacy Meeting")
        XCTAssertEqual(loaded.bundle.audioFiles?.first?.data.count, 512)

        XCTAssertThrowsError(
            try MeetingBundleArchive.readBundle(from: legacyURL, maxLegacyBytes: 100)
        ) { error in
            guard case .legacyBundleTooLarge = error as? MeetingBundle.BundleError else {
                return XCTFail("expected legacyBundleTooLarge, got \(error)")
            }
        }
    }

    func testOversizedAudioIsRefusedWithItsOwnError() throws {
        let audio = directory.appendingPathComponent("system.caf")
        XCTAssertTrue(FileManager.default.createFile(atPath: audio.path, contents: nil))
        let handle = try FileHandle(forWritingTo: audio)
        // Sparse: no disk space is used.
        try handle.truncate(atOffset: UInt64(UInt32.max))
        try handle.close()
        let destination = directory.appendingPathComponent("big.portavoz")

        XCTAssertThrowsError(try MeetingBundleArchive.writeV2(
            bundle: MeetingBundle(
                meeting: Meeting(title: "Long", startedAt: Date()), speakers: [], segments: []),
            audioFiles: [.init(name: "system", fileExtension: "caf", sourceURL: audio)],
            to: destination)
        ) { XCTAssertEqual($0 as? MeetingBundle.BundleError, .audioTooLarge) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testOverwritingAnArchiveNeverLeavesItsPathEmpty() throws {
        let destination = directory.appendingPathComponent("meeting.portavoz")
        let bundle = MeetingBundle(
            meeting: Meeting(title: "Again", startedAt: Date()), speakers: [], segments: [])
        try MeetingBundleArchive.writeV2(bundle: bundle, audioFiles: [], to: destination)

        let finished = Mutex(false)
        let gaps = Mutex(0)
        let watcher = DispatchGroup()
        DispatchQueue.global().async(group: watcher) {
            while !finished.withLock({ $0 }) {
                if access(destination.path, F_OK) != 0 { gaps.withLock { $0 += 1 } }
            }
        }
        for _ in 0..<100 {
            try MeetingBundleArchive.writeV2(bundle: bundle, audioFiles: [], to: destination)
        }
        finished.withLock { $0 = true }
        watcher.wait()

        XCTAssertEqual(gaps.withLock { $0 }, 0)
        XCTAssertEqual(try MeetingBundleArchive.readBundle(from: destination).bundle.meeting.title, "Again")
    }

    func testReleasedBundlesAreBoundedOnlyByThisMacsMemory() {
        XCTAssertGreaterThan(MeetingBundleArchive.defaultLegacyMaxBytes, 2 << 30)
    }

    func testSystemUnzipAcceptsTheArchive() throws {
        let audio = directory.appendingPathComponent("system.caf")
        try Data(repeating: 7, count: 70_000).write(to: audio)
        let archive = directory.appendingPathComponent("meeting.portavoz")
        try MeetingBundleArchive.writeV2(
            bundle: MeetingBundle(
                meeting: Meeting(title: "Zip", startedAt: Date()), speakers: [], segments: []),
            audioFiles: [.init(name: "system", fileExtension: "caf", sourceURL: audio)],
            to: archive)

        let listing = Pipe()
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-lqq", archive.path]
        unzip.standardOutput = listing
        try unzip.run()
        let output = String(bytes: listing.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        XCTAssertTrue(output?.contains("1980") == true, output ?? "")
        XCTAssertTrue(output?.contains("audio/system.caf") == true, output ?? "")
    }

    func testExportArchiveReportsARecordingWhoseFilesAreMissing() async throws {
        let store = try MeetingStore.inMemory()
        var meeting = Meeting(title: "Unplugged", startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        meeting.audioDirectory = "Audio/\(meeting.id.rawValue.uuidString)"
        try await store.save(meeting)
        let useCase = ExportMeetingBundle(
            store: store, files: MissingExportFilesStub(), documents: CapturingArchiveDocumentsStub())
        let destination = directory.appendingPathComponent("out.portavoz")

        let withAudio = try await useCase.exportArchive(
            ExportMeetingBundleRequest(meetingID: meeting.id, includeAudio: true), to: destination)
        XCTAssertTrue(withAudio.omittedAudio)

        let textOnly = try await useCase.exportArchive(
            ExportMeetingBundleRequest(meetingID: meeting.id, includeAudio: false), to: destination)
        XCTAssertFalse(textOnly.omittedAudio)
    }

    func testExportHoldsAPlaybackLeaseWhileReadingAndWritingAudio() async throws {
        let store = try MeetingStore.inMemory()
        var meeting = Meeting(title: "Leased Export", startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        let directory = "Audio/\(meeting.id.rawValue.uuidString)"
        meeting.audioDirectory = directory
        try await store.save(meeting)
        let leases = MeetingAudioPlaybackLeaseRegistry()
        let probe = RemovalProbe(leases: leases, directory: directory)
        let useCase = ExportMeetingBundle(
            store: store, files: probe, documents: probe, playbackLeases: leases)

        _ = try await useCase.exportArchive(
            ExportMeetingBundleRequest(meetingID: meeting.id, includeAudio: true),
            to: self.directory.appendingPathComponent("out.portavoz"))
        _ = try await useCase.execute(ExportMeetingBundleRequest(meetingID: meeting.id, includeAudio: true))

        XCTAssertEqual(probe.removalAdmitted, [false, false, false], "scan, archive write and read hold the lease")
        XCTAssertTrue(leases.reserveForRemoval(directory), "the lease is released after export")

        let duringRemoval = try await useCase.exportArchive(
            ExportMeetingBundleRequest(meetingID: meeting.id, includeAudio: true),
            to: self.directory.appendingPathComponent("removing.portavoz"))
        leases.endRemoval(directory)
        XCTAssertTrue(duringRemoval.omittedAudio)
        XCTAssertEqual(probe.removalAdmitted.count, 4, "only the text archive is written while audio is removed")
    }

    func testExportArchiveReportsUnreadableChannelWithoutSilentlyDroppingIt() async throws {
        let store = try MeetingStore.inMemory()
        var meeting = Meeting(title: "Export Check", startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        meeting.audioDirectory = "Audio/\(meeting.id.rawValue.uuidString)"
        try await store.save(meeting)

        let filesStub = UnreadableChannelExportFilesStub()
        let docsStub = CapturingArchiveDocumentsStub()
        let useCase = ExportMeetingBundle(store: store, files: filesStub, documents: docsStub)
        let dest = directory.appendingPathComponent("out.portavoz")

        let outcome = try await useCase.exportArchive(
            ExportMeetingBundleRequest(meetingID: meeting.id, includeAudio: true),
            to: dest)

        XCTAssertEqual(outcome.fileURL, dest)
        XCTAssertEqual(outcome.skippedUnreadableChannels, [.system])
    }
}

private struct UnreadableChannelExportFilesStub: ExportMeetingBundleFiles {
    func readBundleAudio(from relativeDirectory: String) async -> [ExportMeetingBundleAttachment] {
        []
    }

    func scanBundleAudio(from relativeDirectory: String) async -> ExportMeetingBundleAudioScan {
        ExportMeetingBundleAudioScan(readableFiles: [], unreadableChannels: [.system])
    }
}

/// Records whether retention could reserve the folder at each audio touch point.
private final class RemovalProbe: ExportMeetingBundleFiles, ExportMeetingBundleDocuments {
    let leases: MeetingAudioPlaybackLeaseRegistry
    let directory: String
    private let admitted = Mutex<[Bool]>([])

    init(leases: MeetingAudioPlaybackLeaseRegistry, directory: String) {
        self.leases = leases
        self.directory = directory
    }

    var removalAdmitted: [Bool] { admitted.withLock { $0 } }

    private func probe() {
        let reserved = leases.reserveForRemoval(directory)
        if reserved { leases.endRemoval(directory) }
        admitted.withLock { $0.append(reserved) }
    }

    func readBundleAudio(from relativeDirectory: String) async -> [ExportMeetingBundleAttachment] {
        probe()
        return []
    }

    func scanBundleAudio(from relativeDirectory: String) async -> ExportMeetingBundleAudioScan {
        probe()
        return ExportMeetingBundleAudioScan()
    }

    func encodeMeetingBundle(_ document: ExportMeetingBundleDocument) async throws -> Data { Data() }

    func writeMeetingBundleArchive(
        content: ExportMeetingBundleContent,
        audioFiles: [ExportMeetingBundleFileAttachment],
        to destinationURL: URL
    ) async throws {
        probe()
    }
}

private struct MissingExportFilesStub: ExportMeetingBundleFiles {
    func readBundleAudio(from relativeDirectory: String) async -> [ExportMeetingBundleAttachment] {
        []
    }
}

private struct CapturingArchiveDocumentsStub: ExportMeetingBundleDocuments {
    func encodeMeetingBundle(_ document: ExportMeetingBundleDocument) async throws -> Data {
        Data()
    }

    func writeMeetingBundleArchive(
        content: ExportMeetingBundleContent,
        audioFiles: [ExportMeetingBundleFileAttachment],
        to destinationURL: URL
    ) async throws {
        _ = (content, audioFiles, destinationURL)
    }
}
