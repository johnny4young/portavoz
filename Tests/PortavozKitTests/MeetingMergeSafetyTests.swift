import AVFoundation
import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import Testing
import os
import TranscriptionKit

@testable import AudioPlaybackKit
@testable import StorageKit

/// A merge later deletes the original audio, so these cases must refuse,
/// protect or carry over what the user would otherwise lose.
@Suite
struct MeetingMergeSafetyTests {
    @Test
    func refusesWhenTheRecordingsFolderOrTheAudioIsMissing() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()

        await #expect(throws: MergeMeetingsError.audioUnavailable) {
            try await fixture.merge(earlier, later, rootAvailable: false)
        }
        try FileManager.default.removeItem(at: fixture.url(later))
        await #expect(throws: MergeMeetingsError.audioUnavailable) {
            try await fixture.merge(earlier, later)
        }
        #expect(try await fixture.store.liveMeeting(later.id) != nil)
        #expect(try await fixture.store.liveMeeting(earlier.id)?.audioDirectory == earlier.audioDirectory)
        #expect(try fixture.audioFolders() == [fixture.url(earlier).lastPathComponent])
    }

    @Test
    func refusesAnInterruptedCaptureAndAFullDiskBeforeWritingAudio() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()
        let before = try fixture.audioFolders()

        await #expect(throws: MergeMeetingsError.notEnoughSpace) {
            try await fixture.merge(earlier, later, availableBytes: 1_000)
        }
        try await fixture.store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET lifecycleState = 'needsAttention', "
                    + "lastProcessingError = 'capture.publication.failed' WHERE id = ?",
                arguments: [earlier.id.rawValue.uuidString])
        }
        await #expect(throws: MergeMeetingsError.captureUnfinished) {
            try await fixture.merge(earlier, later)
        }
        #expect(try fixture.audioFolders() == before)
        #expect(try await fixture.store.liveMeeting(later.id) != nil)
    }

    @Test
    func syncTurnedOnWhileTheAudioIsJoinedStopsTheMerge() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (first, second) = try await fixture.pair()
        let folders = try fixture.audioFolders()
        let reads = OSAllocatedUnfairLock(initialState: 0)

        await #expect(throws: MergeMeetingsError.mayBeSynced) {
            _ = try await fixture.merge(first, second, syncExposure: {
                reads.withLock { $0 += 1; return $0 } == 1 ? .meetings([]) : .everyMeeting
            })
        }

        #expect(reads.withLock { $0 } == 2)
        #expect(try fixture.audioFolders() == folders)
        #expect(try await fixture.store.liveMeeting(second.id) != nil)
    }

    @Test
    func keepsTheSupersededFolderFromCleanupAndDeletesItWithTheMeeting() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()
        let result = try await fixture.merge(earlier, later)
        let superseded = try #require(earlier.audioDirectory)

        #expect(try await fixture.store.referencedAudioDirectories().contains(superseded))
        #expect(try fixture.audioFolders().count == 3)

        try await fixture.store.delete(earlier.id)
        let purged = try await PurgeMeeting(store: fixture.store, audioFiles: fixture)(
            PurgeMeetingRequest(meetingID: earlier.id))
        #expect(purged.audioRemovalSucceeded)
        #expect(result.newAudioDirectory != nil)
        #expect(try fixture.audioFolders() == [fixture.url(later).lastPathComponent])
    }

    @Test
    func aPrivateLaterMeetingKeepsTheMergedOneOutOfSpotlight() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()
        try await fixture.store.setExcludeFromSystemIndex(true, for: later.id)

        _ = try await fixture.merge(earlier, later)

        #expect(try await fixture.store.spotlightDocuments().isEmpty)
    }

    @Test
    func spentRenameReadmissionsDoNotBlockTheMergedSummary() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()
        try await fixture.store.database.write { db in
            try db.execute(
                sql: "INSERT INTO summaryNameReadmission (meetingID, readmissions, updatedAt) VALUES (?, 3, ?)",
                arguments: [earlier.id.rawValue.uuidString, earlier.startedAt])
        }
        _ = try await fixture.merge(earlier, later)
        #expect(try await fixture.store.requeueSummaryJob(
            for: earlier.id, request: ProcessingJobRequest(kind: .summary, inputFingerprint: "merged")) != nil)
    }

    @Test
    func theMergedAudioCanBeTranscribedAgain() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()
        _ = try fixture.writeAudio(folder: earlier.audioDirectory!, seconds: 2, rate: 16_000, toneIn: 0)
        _ = try await fixture.merge(earlier, later)
        let assets = try await fixture.store.audioAssets(for: earlier.id)
        #expect(assets.count == 1)
        // Transcription binds to the exact file; without its digest it can never start.
        #expect(InitialTranscriptionOperationFingerprint.compute(
            meetingID: earlier.id, transcriptRevision: 2, assets: assets) != nil)
    }

    @Test
    func aChannelSilentInBothPartsStaysSilent() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (first, second) = try await fixture.pair()
        let merged = try await fixture.merge(first, second)
        #expect(try await fixture.store.audioAssets(for: merged.targetMeetingID).map(\.healthStatus) == [.silent])

        // The lower rate goes through the converter.
        for (index, rate) in [16_000.0, 8_000].enumerated() {
            let quiet = try await fixture.meeting(at: 1_000 * Double(index + 1), seconds: 2, audioSeconds: 2)
            let heard = try await fixture.meeting(at: 1_000 * Double(index + 1) + 60, seconds: 2, audioSeconds: nil)
            var spoken = heard
            spoken.audioDirectory = "Audio/\(heard.id.rawValue.uuidString)"
            _ = try fixture.writeAudio(folder: spoken.audioDirectory!, seconds: 2, rate: rate, toneIn: 0)
            try await fixture.store.save(spoken)
            let result = try await fixture.merge(quiet, spoken)
            #expect(try await fixture.store.audioAssets(for: result.targetMeetingID).map(\.healthStatus) == [.healthy])
        }
    }

    @Test
    func theHigherSampleRateOfTheTwoIsKept() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let low = try fixture.writeAudio(folder: "low", seconds: 1, rate: 16_000)
        let high = try fixture.writeAudio(folder: "high", seconds: 1, rate: 48_000)
        for (index, files) in [(low, high), (high, low)].enumerated() {
            let output = try #require(try await AudioChannelConcatenator.concatenateChannel(
                earlier: files.0, later: files.1, padEarlierTo: 1,
                outputDirectory: fixture.root.appendingPathComponent("out-\(index)"), channelName: "microphone"))
            #expect(output.sampleRate == 48_000)
            let estimate = try AudioChannelConcatenator.estimatedByteCount(
                earlier: files.0, later: files.1, padEarlierTo: 1)
            #expect(estimate == 2 * 48_000 * 2)
        }
    }

    @Test
    func everyChannelOfAMultichannelImportSurvives() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let wide = try fixture.writeAudio(folder: "wide", seconds: 1, rate: 16_000, channels: 4, toneIn: 2)
        let mono = try fixture.writeAudio(folder: "mono", seconds: 1, rate: 16_000, toneIn: 0)
        let output = try #require(try await AudioChannelConcatenator.concatenateChannel(
            earlier: wide, later: mono, padEarlierTo: 1,
            outputDirectory: fixture.root.appendingPathComponent("out"), channelName: "microphone"))

        #expect(output.channelCount == 4)
        #expect(try fixture.peak(of: output.url, channel: 2, from: 0) > 0.3)
        #expect(try (0..<4).map { try fixture.peak(of: output.url, channel: $0, from: 16_000) }.max() ?? 0 > 0.3)
    }

    @Test
    func aMergeLeavesTheSpaceARecordingNeedsToStart() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()
        await #expect(throws: MergeMeetingsError.notEnoughSpace) {
            try await fixture.merge(earlier, later, availableBytes: 10_000_000)
        }
        _ = try await fixture.merge(earlier, later, availableBytes: 100_000_000_000)
    }

    @Test
    func addedAudioIsNotHeardYetAndThePositionStays() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()
        try await fixture.store.savePlaybackPosition(MeetingPlaybackPosition(
            meetingID: earlier.id, seconds: 1.5, isHeard: true, updatedAt: earlier.startedAt))

        _ = try await fixture.merge(earlier, later)

        let position = try #require(try await fixture.store.playbackPositions(for: [earlier.id])[earlier.id])
        #expect(!position.isHeard)
        #expect(position.seconds == 1.5)
    }

    @Test
    func mergedAudioAgesFromTheMergeEvenWhenBothPartsAreOld() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()
        try await fixture.store.database.write { db in
            try db.execute(sql: "UPDATE meeting SET createdAt = ?", arguments: [earlier.startedAt])
        }
        func isExpired(at cutoff: Date) async throws -> Bool {
            try await !fixture.store.audioRetentionCandidates(olderThan: cutoff).isEmpty
        }
        let afterBoth = later.startedAt.addingTimeInterval(3_600)
        #expect(try await isExpired(at: afterBoth))

        _ = try await fixture.merge(earlier, later)

        #expect(try await !isExpired(at: afterBoth))
        let afterMerge = Date().addingTimeInterval(60)
        #expect(try await isExpired(at: afterMerge))

        let directory = try #require(try await fixture.store.liveMeeting(earlier.id)?.audioDirectory)
        try await fixture.store.recordCompressedAudioAssets(
            [CompressedAudioAssetMetadata(
                channel: .microphone, relativePath: "\(directory)/microphone.m4a", sampleRate: 16_000, channelCount: 1,
                durationSeconds: 63, byteCount: 1_000, sha256: String(repeating: "a", count: 64))],
            forRelativeAudioDirectory: directory, at: afterMerge.addingTimeInterval(86_400))
        #expect(try await isExpired(at: afterMerge))
    }

    @Test
    func theLaterTranscriptStartsAfterTheEarlierOneAndSetsTheDuration() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let earlier = try await fixture.meeting(at: 0, seconds: 2, audioSeconds: 2, lastSegmentEnd: 5)
        let later = try await fixture.meeting(at: 60, seconds: 40, audioSeconds: nil, lastSegmentEnd: 30)

        let result = try await fixture.merge(earlier, later, note: "Pausa de prueba")

        #expect(result.offsetSeconds == 5)
        let detail = try #require(try await fixture.store.detail(earlier.id))
        #expect(detail.segments.map(\.endTime).max() == 35)
        #expect(detail.meeting.endedAt?.timeIntervalSince(detail.meeting.startedAt) == 45)
        let notes = try await fixture.store.contextItems(for: earlier.id)
        #expect(notes.map(\.content) == ["Pausa de prueba"])
    }

    @Test
    func mergedAudioOfAnImportCanStillBeCompressed() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let (earlier, later) = try await fixture.pair()
        try await fixture.markAsImported(earlier)

        let result = try await fixture.merge(earlier, later)

        let directory = try #require(result.newAudioDirectory)
        #expect(try await fixture.store.canCompressMeetingAudio(relativeAudioDirectory: directory))
    }

    @Test
    func aMissingOrFailedConversionNeverPassesAsMergedAudio() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let earlier = try fixture.writeAudio(folder: "a", seconds: 2, rate: 16_000)
        let later = try fixture.writeAudio(folder: "b", seconds: 4, rate: 48_000)
        let output = fixture.root.appendingPathComponent("out", isDirectory: true)
        func merged(
            _ step: @escaping AudioChannelConcatenator.ConvertStep
        ) async throws -> ConcatenatedChannelOutput? {
            try await AudioChannelConcatenator.concatenateChannel(
                earlier: earlier, later: later, padEarlierTo: 2,
                outputDirectory: output, channelName: "microphone", convertStep: step)
        }

        let whole = try #require(try await merged(AudioChannelConcatenator.convert))
        #expect(abs(whole.durationSeconds - 6) < 0.05)

        let failure = NSError(domain: "test", code: 7)
        await #expect(throws: failure) {
            _ = try await merged { _, _, _ in (.error, failure) }
        }
        // The earlier part is the converted one here; the silence that pads it
        // to the offset must not stand in for audio that was never written.
        await #expect(throws: AudioChannelConcatenatorError.verificationFailed("microphone.caf")) {
            _ = try await merged { _, _, _ in (.endOfStream, nil) }
        }
    }

    @Test
    func sixteenBitCapturesStaySixteenBitAndTheEstimateCoversThem() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let earlier = try fixture.writeAudio(folder: "a", seconds: 2, rate: 16_000)
        let later = try fixture.writeAudio(folder: "b", seconds: 3, rate: 16_000)
        let output = try #require(try await AudioChannelConcatenator.concatenateChannel(
            earlier: earlier, later: later, padEarlierTo: 4,
            outputDirectory: fixture.root.appendingPathComponent("out"), channelName: "system"))

        let file = try AVAudioFile(forReading: output.url)
        #expect(file.fileFormat.streamDescription.pointee.mBitsPerChannel == 16)
        let estimate = try AudioChannelConcatenator.estimatedByteCount(
            earlier: earlier, later: later, padEarlierTo: 4)
        #expect(estimate == 7 * 16_000 * 2)
        #expect(abs(output.byteCount - estimate) < 16_384)
    }

    @Test
    func unrelatedDefaultTitlesAreNotOfferedAsTheSameEvent() {
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        func input(_ title: String, at offset: TimeInterval) -> MeetingMergeCandidateInput {
            MeetingMergeCandidateInput(
                id: MeetingID(), title: title, startedAt: base.addingTimeInterval(offset),
                endedAt: base.addingTimeInterval(offset + 600), lifecycleState: .ready,
                audioDirectory: nil, segmentCount: 1, calendarEventID: nil, hadInterruptionOrCrash: false)
        }
        func suggestion(_ first: String, _ second: String) -> MeetingMergeCandidate? {
            MeetingMergeCandidatePolicy.suggestedCandidate(
                for: input(first, at: 0), from: [input(second, at: 900)], dismissedPairKeys: [])
        }
        #expect(suggestion("2026-12-22 10.00 Meeting", "2026-12-22 10.15 Meeting") == nil)
        #expect(suggestion("2026-12-22 Demo Aurora", "2026-12-22 demo  aurora") != nil)
    }

    @Test
    func anOverlapFoundByThePreflightUsesTheMergeError() async throws {
        let fixture = try MergeFixture()
        defer { fixture.remove() }
        let first = try await fixture.meeting(at: 0, seconds: 100, audioSeconds: nil)
        let second = try await fixture.meeting(at: 50, seconds: 100, audioSeconds: nil)
        do {
            _ = try await fixture.store.mergePreflightSummary(
                firstID: first.id, secondID: second.id, syncExposure: .meetings([]))
            Issue.record("Expected an overlap")
        } catch {
            #expect(MergeMeetings.mapStorageError(error) as? MergeMeetingsError == .overlappingMeetings)
        }
    }
}

struct MergeFixture: MeetingAudioFiles, MeetingAudioChannelResolving, MeetingMergeAudioRootResolving {
    let store: MeetingStore
    let root: URL
    var rootAvailable = true
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    init() throws {
        store = try MeetingStore.inMemory()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-merge-safety-\(UUID().uuidString)", isDirectory: true)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func url(_ meeting: Meeting) -> URL {
        root.appendingPathComponent(meeting.audioDirectory ?? "", isDirectory: true)
    }

    func audioFolders() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Audio").path).sorted()
    }

    func pair() async throws -> (Meeting, Meeting) {
        (try await meeting(at: 0, seconds: 2, audioSeconds: 2),
         try await meeting(at: 60, seconds: 3, audioSeconds: 3))
    }

    func meeting(
        at offset: TimeInterval,
        seconds: TimeInterval,
        audioSeconds: TimeInterval?,
        lastSegmentEnd: TimeInterval = 1
    ) async throws -> Meeting {
        let id = MeetingID()
        let directory = audioSeconds.map { _ in "Audio/\(id.rawValue.uuidString)" }
        if let audioSeconds, let directory {
            _ = try writeAudio(folder: directory, seconds: audioSeconds, rate: 16_000)
        }
        let meeting = Meeting(
            id: id, title: "Sync", startedAt: base.addingTimeInterval(offset),
            endedAt: base.addingTimeInterval(offset + seconds), audioDirectory: directory,
            lifecycleState: .ready, transcriptRevision: 1)
        try await store.save(meeting)
        if directory == nil { try await store.recordRemovedAudio(of: meeting) }
        try await store.save([TranscriptSegment(
            meetingID: id, speakerID: nil, channel: .microphone, text: "Texto de prueba",
            startTime: 0, endTime: lastSegmentEnd, isFinal: true)])
        return meeting
    }

    func writeAudio(
        folder: String, seconds: TimeInterval, rate: Double, channels: UInt32 = 1, toneIn tone: Int? = nil
    ) throws -> URL {
        let directory = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("microphone.caf")
        let layout = try #require(AVAudioChannelLayout(
            layoutTag: channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_DiscreteInOrder | channels))
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        if let tone, let samples = buffer.floatChannelData?[tone] {
            for frame in 0..<Int(frames) { samples[frame] = 0.5 * sin(Float(frame) * 0.2) }
        }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVChannelLayoutKey: Data(bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size)
        ])
        try file.write(from: buffer)
        return url
    }

    func peak(of url: URL, channel: Int, from start: AVAudioFramePosition) throws -> Float {
        let file = try AVAudioFile(forReading: url)
        file.framePosition = start
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_000))
        try file.read(into: buffer, frameCount: 8_000)
        let samples = try #require(buffer.floatChannelData)[channel]
        return (0..<Int(buffer.frameLength)).map { abs(samples[$0]) }.max() ?? 0
    }

    func merge(
        _ first: Meeting,
        _ second: Meeting,
        rootAvailable: Bool = true,
        availableBytes: UInt64? = nil,
        note: String = "Gap",
        syncExposure: @escaping @Sendable () async -> MeetingSyncExposure = { .meetings([]) }
    ) async throws -> MeetingMergeResult {
        var root = self
        root.rootAvailable = rootAvailable
        return try await MergeMeetings(
            store: store,
            resolver: self,
            audioRoot: root,
            playbackLeases: MeetingAudioPlaybackLeaseRegistry(),
            directoryLock: MeetingAudioDirectoryLock(),
            storageMutex: RecordingStorageOperationMutex(),
            syncExposure: syncExposure,
            continuityNote: { _ in note },
            availableBytes: { _ in availableBytes }
        )(MergeMeetingsRequest(firstMeetingID: first.id, secondMeetingID: second.id))
    }

    /// Moves the meeting to what a finished import leaves: a succeeded job and its verified copy.
    func markAsImported(_ meeting: Meeting) async throws {
        var request = AudioImportRequest(
            meetingID: meeting.id, copyID: UUID(), title: meeting.title, fileExtension: "caf",
            sourceByteCount: 64_000, sourceModifiedAt: base, sourceBookmark: Data("bookmark".utf8),
            preferences: ImportMeetingPreferencesSnapshot(
                transcriptLanguage: .automatic, summaryLanguage: .followSpokenLanguage,
                summaryFallbackLanguage: .english, vocabulary: []))
        var input = try AudioImportInputRecord.admission(request)
        let jobID = UUID().uuidString
        input.jobID = jobID
        let imported = request.copyDirectory
        request.sourceBookmark = nil
        request.copiedAudioDirectory = imported
        request.copiedAudioDigest = String(repeating: "a", count: 64)
        try input.replacePayload(request)
        let record = input
        let started = base
        _ = try writeAudio(folder: imported, seconds: 2, rate: 16_000)
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET audioDirectory = ? WHERE id = ?",
                arguments: [imported, meeting.id.rawValue.uuidString])
            try db.execute(
                sql: """
                    INSERT INTO processingJob (
                        id, meetingID, kind, state, priority, progress, attempt, maxAttempts,
                        inputFingerprint, createdAt, updatedAt, startedAt, finishedAt
                    ) VALUES (?, ?, ?, 'succeeded', 0, 1, 1, 3, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    jobID, meeting.id.rawValue.uuidString, ProcessingJobKind.audioImport.rawValue,
                    record.inputFingerprint,
                    started, started, started, started
                ])
            try record.insert(db)
        }
    }

    func availableAudioRoot() -> URL? { rootAvailable ? root : nil }

    func removeAudioDirectory(_ relativePath: String) async throws {
        try RecordingsLocation.removeAudioDirectory(relativePath, in: [root])
    }

    func resolve(relativeAudioDirectory: String) throws -> MeetingAudioChannels {
        let directory = root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
        return MeetingAudioChannels(
            system: MeetingAudioLayout.channelFile(named: "system", in: directory),
            microphone: MeetingAudioLayout.channelFile(named: "microphone", in: directory))
    }

    func resolveDirectory(relativeAudioDirectory: String) throws -> URL? {
        root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
    }
}
