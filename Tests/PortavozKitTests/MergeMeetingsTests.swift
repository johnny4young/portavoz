import ApplicationKit
import AudioPlaybackKit
import AVFoundation
import Foundation
import PortavozCore
import XCTest

@testable import StorageKit

final class MergeMeetingsTests: XCTestCase {
    private let deviceID = UUID(uuidString: "A1B2C3D4-0000-4000-8000-000000000001")!

    func testCandidatePolicySuggestsSameCalendarEventWithin30MinAndRespectsBoundariesAndDismissal() throws {
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        let first = MeetingMergeCandidateInput(
            id: MeetingID(),
            title: "2026-12-21 DSM - Platform",
            startedAt: base,
            endedAt: base.addingTimeInterval(300),
            lifecycleState: .needsAttention,
            audioDirectory: "Audio/first",
            segmentCount: 10,
            calendarEventID: "cal-evt-1",
            hadInterruptionOrCrash: true)
        let resumed = MeetingMergeCandidateInput(
            id: MeetingID(),
            title: "10.56 DSM - Platform",
            startedAt: base.addingTimeInterval(300 + 370), // 6 min 10 s gap
            endedAt: base.addingTimeInterval(300 + 370 + 780),
            lifecycleState: .ready,
            audioDirectory: "Audio/second",
            segmentCount: 25,
            calendarEventID: "cal-evt-1",
            hadInterruptionOrCrash: false)
        let tooFar = MeetingMergeCandidateInput(
            id: MeetingID(),
            title: "DSM - Platform",
            startedAt: base.addingTimeInterval(300 + 31 * 60),
            endedAt: base.addingTimeInterval(300 + 31 * 60 + 600),
            lifecycleState: .ready,
            audioDirectory: "Audio/third",
            segmentCount: 12,
            calendarEventID: "cal-evt-1",
            hadInterruptionOrCrash: false)
        let nextDay = MeetingMergeCandidateInput(
            id: MeetingID(),
            title: "DSM - Platform",
            startedAt: base.addingTimeInterval(24 * 3_600),
            endedAt: base.addingTimeInterval(24 * 3_600 + 900),
            lifecycleState: .ready,
            audioDirectory: "Audio/nextday",
            segmentCount: 20,
            calendarEventID: "cal-evt-1",
            hadInterruptionOrCrash: false)

        let suggested = MeetingMergeCandidatePolicy.suggestedCandidate(
            for: resumed,
            from: [first, tooFar, nextDay],
            dismissedPairKeys: [])
        XCTAssertEqual(suggested?.targetID, first.id)
        XCTAssertEqual(suggested?.sourceID, resumed.id)
        XCTAssertEqual(suggested?.confidence, .high)
        XCTAssertEqual(suggested?.matchReason, .sameCalendarEvent)
        XCTAssertEqual(suggested?.gapSeconds ?? -1, 370, accuracy: 0.1)

        // Too-far (>30m) and different-day recurring instances never match.
        XCTAssertNil(MeetingMergeCandidatePolicy.suggestedCandidate(
            for: first, from: [tooFar, nextDay], dismissedPairKeys: []))

        // Dismissed pair is never suggested again.
        let dismissedKey = MeetingMergeCandidatePolicy.pairKey(first.id, resumed.id)
        XCTAssertNil(MeetingMergeCandidatePolicy.suggestedCandidate(
            for: resumed, from: [first], dismissedPairKeys: [dismissedKey]))
    }

    func testMergeMeetingsConcatenatesMismatchedChannelsWithSilencePaddingShiftsWordsAndHoldsOldDir() async throws {
        let store = try MeetingStore.inMemory()
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-merge-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dir1 = "Audio/\(UUID().uuidString)"
        let dir2 = "Audio/\(UUID().uuidString)"
        let absDir1 = tempRoot.appendingPathComponent(dir1, isDirectory: true)
        let absDir2 = tempRoot.appendingPathComponent(dir2, isDirectory: true)
        try FileManager.default.createDirectory(at: absDir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: absDir2, withIntermediateDirectories: true)

        // Earlier meeting has mismatched channels: mic = 3.0s, system = 2.0s -> delta = 3.0s.
        try writeSineCAF(to: absDir1.appendingPathComponent("microphone.caf"), duration: 3.0, sampleRate: 16_000)
        try writeSineCAF(to: absDir1.appendingPathComponent("system.caf"), duration: 2.0, sampleRate: 16_000)
        // Later meeting: mic = 2.5s CAF, system = 2.5s M4A (tests mixed .caf + .m4a!).
        try writeSineCAF(to: absDir2.appendingPathComponent("microphone.caf"), duration: 2.5, sampleRate: 16_000)
        let tempSysCAF = absDir2.appendingPathComponent("system-src.caf")
        try writeSineCAF(to: tempSysCAF, duration: 2.5, sampleRate: 16_000)
        try await transcodeCAFToM4A(from: tempSysCAF, to: absDir2.appendingPathComponent("system.m4a"))
        try FileManager.default.removeItem(at: tempSysCAF)

        let base = Date(timeIntervalSince1970: 1_790_000_000)
        let person = Person(preferredName: "Alejo")
        try await store.database.write { db in
            try PersonRecord(person, createdAt: base, updatedAt: base).insert(db)
        }

        var earlier = Meeting(
            title: "DSM - Platform",
            startedAt: base,
            endedAt: base.addingTimeInterval(3.0),
            audioDirectory: dir1,
            lifecycleState: .needsAttention,
            lastProcessingError: "transcription.empty")
        let later = Meeting(
            title: "DSM - Platform",
            startedAt: base.addingTimeInterval(180),
            endedAt: base.addingTimeInterval(182.5),
            audioDirectory: dir2,
            lifecycleState: .ready)
        earlier.transcriptRevision = 1
        try await store.save(earlier)
        try await store.save(later)

        let me1 = Speaker(meetingID: earlier.id, label: "Me", isMe: true)
        let alejo1 = Speaker(meetingID: earlier.id, label: "S1", displayName: "Alejo", isMe: false, personID: person.id)
        try await store.save([me1, alejo1])

        let me2 = Speaker(meetingID: later.id, label: "Me", isMe: true)
        let alejo2 = Speaker(meetingID: later.id, label: "S1", displayName: "Alejo", isMe: false, personID: person.id)
        let anon2 = Speaker(meetingID: later.id, label: "S2", displayName: nil, isMe: false)
        try await store.save([me2, alejo2, anon2])

        let seg1 = TranscriptSegment(
            meetingID: earlier.id, speakerID: me1.id, channel: .microphone,
            text: "First part", startTime: 0.5, endTime: 1.5, isFinal: true)
        let seg2 = TranscriptSegment(
            meetingID: later.id, speakerID: anon2.id, channel: .system,
            text: "Second part", startTime: 0.2, endTime: 1.2, isFinal: true)
        try await store.save([seg1, seg2])

        // Persist word timings on seg2 to verify SegmentWordsCodec shift by +delta.
        let words2 = [
            TimedWord(text: "Second", startTime: 0.2, endTime: 0.6, hasLeadingSpace: false),
            TimedWord(text: "part", startTime: 0.7, endTime: 1.2, hasLeadingSpace: true),
        ]
        let encodedWords = try XCTUnwrap(SegmentWordsCodec.encode(words2, for: seg2))
        try await store.database.write { db in
            try db.execute(
                sql: "INSERT INTO segmentWords (segmentID, data) VALUES (?, ?)",
                arguments: [seg2.id.uuidString, encodedWords])
        }

        let leases = MeetingAudioPlaybackLeaseRegistry()
        let mutex = RecordingStorageOperationMutex()
        let lock = MeetingAudioDirectoryLock()
        let mergeNow = base.addingTimeInterval(600)

        let useCase = MergeMeetings(
            store: store,
            resolver: TestAudioResolver(root: tempRoot),
            audioRoot: TestAudioRoot(root: tempRoot),
            playbackLeases: leases,
            directoryLock: lock,
            storageMutex: mutex,
            audioDirectoryHoldDuration: 3_600,
            now: { mergeNow })

        // Pass in reverse order (later first, earlier second) to prove canonical chronological ordering.
        let result = try await useCase.execute(
            MergeMeetingsRequest(firstMeetingID: later.id, secondMeetingID: earlier.id))

        XCTAssertEqual(result.targetMeetingID, earlier.id)
        XCTAssertEqual(result.sourceMeetingID, later.id)
        XCTAssertEqual(result.offsetSeconds, 3.0, accuracy: 0.05)
        let mergedDuration = try XCTUnwrap(result.mergedAudioDuration)
        XCTAssertEqual(mergedDuration, 5.5, accuracy: 0.2)

        let newRelDir = try XCTUnwrap(result.newAudioDirectory)
        XCTAssertTrue(newRelDir.hasPrefix("Audio/"))
        XCTAssertNotEqual(newRelDir, dir1)
        XCTAssertNotEqual(newRelDir, dir2)

        // Both merged channels must be ~5.5s (proving earlier.system 2.0s was padded +1.0s to delta=3.0s).
        let newAbsDir = tempRoot.appendingPathComponent(newRelDir, isDirectory: true)
        let micDur = try XCTUnwrap(AudioChannelConcatenator.maxChannelDuration(
            microphone: newAbsDir.appendingPathComponent("microphone.caf"), system: nil))
        let sysDur = try XCTUnwrap(AudioChannelConcatenator.maxChannelDuration(
            microphone: nil, system: newAbsDir.appendingPathComponent("system.caf")))
        XCTAssertEqual(micDur, 5.5, accuracy: 0.15)
        XCTAssertEqual(sysDur, 5.5, accuracy: 0.2)

        // Verify DB state of target (cleared needsAttention, summary job queued -> .processing) and tombstoned source.
        let loadedDetail = try await store.detail(earlier.id)
        let detail = try XCTUnwrap(loadedDetail)
        XCTAssertEqual(detail.meeting.lifecycleState, .processing)
        XCTAssertNil(detail.meeting.lastProcessingError)
        let queuedJobs = try await store.processingJobs(for: earlier.id)
        XCTAssertTrue(queuedJobs.contains { $0.kind == .summary && $0.state == .pending })
        XCTAssertEqual(detail.meeting.transcriptRevision, 2)
        XCTAssertEqual(detail.meeting.endedAt!.timeIntervalSince(detail.meeting.startedAt), mergedDuration, accuracy: 0.01)
        let liveSource = try await store.liveMeeting(later.id)
        XCTAssertNil(liveSource, "source meeting must be tombstoned")

        // Speakers: Me unified, Alejo unified, anonymous S2 copied with fresh UUID.
        XCTAssertEqual(detail.speakers.count, 3)
        XCTAssertFalse(detail.speakers.map(\.id).contains(anon2.id), "anonymous speaker must mint a fresh UUID")

        // Segments: copied segment has fresh UUID and timestamps shifted by +3.0s, with shifted SegmentWordsCodec.
        XCTAssertEqual(detail.segments.count, 2)
        let copiedSeg = try XCTUnwrap(detail.segments.first { $0.text == "Second part" })
        XCTAssertNotEqual(copiedSeg.id, seg2.id)
        XCTAssertEqual(copiedSeg.startTime, 3.2, accuracy: 0.05)
        XCTAssertEqual(copiedSeg.endTime, 4.2, accuracy: 0.05)

        let shiftedWordsBlob: Data? = try await store.database.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT data FROM segmentWords WHERE segmentID = ?",
                arguments: [copiedSeg.id.uuidString])
        }
        let decodedShifted = try XCTUnwrap(shiftedWordsBlob.flatMap { SegmentWordsCodec.decode($0, for: copiedSeg) })
        XCTAssertEqual(decodedShifted.first?.startTime ?? 0, 3.2, accuracy: 0.05)
        XCTAssertEqual(decodedShifted.last?.endTime ?? 0, 4.2, accuracy: 0.05)

        // Continuity context note inserted at delta.
        let contextItems = try await store.contextItems(for: earlier.id)
        XCTAssertTrue(contextItems.contains { $0.content.contains("Session resumed after") })

        // audioDirectoryHold protects old dir1 before expiry and releases it after expiry.
        let referencedBefore = try await store.referencedAudioDirectories(at: mergeNow.addingTimeInterval(600))
        XCTAssertTrue(referencedBefore.contains(dir1))
        XCTAssertTrue(referencedBefore.contains(newRelDir))
        let expiredBefore = try await store.expiredAudioDirectoryHolds(at: mergeNow.addingTimeInterval(600))
        XCTAssertTrue(expiredBefore.isEmpty)

        let referencedAfter = try await store.referencedAudioDirectories(at: mergeNow.addingTimeInterval(4_000))
        XCTAssertFalse(referencedAfter.contains(dir1))
        let expiredAfter = try await store.expiredAudioDirectoryHolds(at: mergeNow.addingTimeInterval(4_000))
        XCTAssertEqual(expiredAfter, [dir1])
    }

    func testMergeMeetingsHandlesTextOnlyRejectsOverlapsAndEnforcesPlaybackLease() async throws {
        let store = try MeetingStore.inMemory()
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-merge-edge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let base = Date(timeIntervalSince1970: 1_790_000_000)
        let m1 = Meeting(title: "Sync", startedAt: base, endedAt: base.addingTimeInterval(120))
        let m2 = Meeting(title: "Sync", startedAt: base.addingTimeInterval(300), endedAt: base.addingTimeInterval(600))
        let overlap = Meeting(title: "Sync", startedAt: base.addingTimeInterval(60), endedAt: base.addingTimeInterval(200))
        try await store.save(m1)
        try await store.save(m2)
        try await store.save(overlap)

        let leases = MeetingAudioPlaybackLeaseRegistry()
        let mutex = RecordingStorageOperationMutex()
        let useCase = MergeMeetings(
            store: store,
            resolver: TestAudioResolver(root: tempRoot),
            audioRoot: TestAudioRoot(root: tempRoot),
            playbackLeases: leases,
            storageMutex: mutex)

        // Overlap rejected.
        do {
            _ = try await useCase.execute(MergeMeetingsRequest(firstMeetingID: m1.id, secondMeetingID: overlap.id))
            XCTFail("Expected overlappingMeetings")
        } catch let error as MergeMeetingsError {
            XCTAssertEqual(error, .overlappingMeetings)
        }

        // Preflight summary queries every real SQLite table cleanly without errors.
        let preflight = try await store.mergePreflightSummary(firstID: m2.id, secondID: m1.id)
        XCTAssertEqual(preflight.targetID, m1.id)
        XCTAssertEqual(preflight.sourceID, m2.id)
        XCTAssertEqual(preflight.gapSeconds, 180, accuracy: 0.1)
        XCTAssertFalse(preflight.hasWarnings)

        // Text-only merge succeeds using metadata duration (120s).
        let textOnlyResult = try await useCase.execute(
            MergeMeetingsRequest(firstMeetingID: m1.id, secondMeetingID: m2.id, enqueueSummaryRegeneration: false))
        XCTAssertEqual(textOnlyResult.offsetSeconds, 120, accuracy: 0.01)
        XCTAssertNil(textOnlyResult.newAudioDirectory)

        // Active playback lease blocks merge with .audioInUse.
        let m3 = Meeting(title: "Call", startedAt: base, endedAt: base.addingTimeInterval(60), audioDirectory: "Audio/a")
        let m4 = Meeting(
            title: "Call", startedAt: base.addingTimeInterval(120),
            endedAt: base.addingTimeInterval(180), audioDirectory: "Audio/b")
        try await store.save(m3)
        try await store.save(m4)
        let token = try XCTUnwrap(leases.acquire(relativeAudioDirectory: "Audio/b"))
        defer { leases.release(token) }

        do {
            _ = try await useCase.execute(MergeMeetingsRequest(firstMeetingID: m3.id, secondMeetingID: m4.id))
            XCTFail("Expected audioInUse")
        } catch let error as MergeMeetingsError {
            XCTAssertEqual(error, .audioInUse)
        }
    }

    func testBidirectionalTwoStoreSyncReplaySucceedsInBothArrivalOrdersWithZeroPKConflicts() async throws {
        let storeA = try MeetingStore.inMemory()
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        let earlier = Meeting(title: "Sync", startedAt: base, endedAt: base.addingTimeInterval(60))
        let later = Meeting(
            title: "Sync", startedAt: base.addingTimeInterval(180), endedAt: base.addingTimeInterval(300))
        try await storeA.save(earlier)
        try await storeA.save(later)

        let sp1 = Speaker(meetingID: earlier.id, label: "Me", isMe: true)
        let sp2 = Speaker(meetingID: later.id, label: "S1", isMe: false)
        try await storeA.save([sp1, sp2])
        let seg1 = TranscriptSegment(
            meetingID: earlier.id, speakerID: sp1.id, channel: .microphone,
            text: "Earlier line", startTime: 5, endTime: 10, isFinal: true)
        let seg2 = TranscriptSegment(
            meetingID: later.id, speakerID: sp2.id, channel: .system,
            text: "Later line", startTime: 8, endTime: 15, isFinal: true)
        try await storeA.save([seg1, seg2])

        // Replicate initial pre-merge state into storeB and storeC.
        let storeB = try MeetingStore.inMemory()
        let storeC = try MeetingStore.inMemory()
        for change in try await storeA.pendingMeetingSyncChanges() {
            let env = try await storeA.meetingSyncEnvelope(for: change, sourceDeviceID: deviceID)
            _ = try await storeB.applyRemoteMeetingSyncEnvelope(env)
            _ = try await storeC.applyRemoteMeetingSyncEnvelope(env)
        }

        // Perform merge in storeA.
        _ = try await storeA.mergeMeeting(MeetingMergeCommitRequest(
            sourceID: later.id,
            targetID: earlier.id,
            offsetSeconds: 60,
            mergedAudioDuration: nil,
            newAudioDirectory: nil,
            audioAssets: [],
            expectedTargetRevision: 0,
            expectedSourceRevision: 0,
            timestamp: base.addingTimeInterval(400)))

        let postChanges = try await storeA.pendingMeetingSyncChanges()
        let targetChange = try XCTUnwrap(postChanges.first { $0.meetingID == earlier.id })
        let sourceChange = try XCTUnwrap(postChanges.first { $0.meetingID == later.id })
        let targetEnv = try await storeA.meetingSyncEnvelope(for: targetChange, sourceDeviceID: deviceID)
        let sourceEnv = try await storeA.meetingSyncEnvelope(for: sourceChange, sourceDeviceID: deviceID)

        // Order 1 (storeB): target arrives FIRST, then tombstoned source arrives SECOND.
        _ = try await storeB.applyRemoteMeetingSyncEnvelope(targetEnv)
        _ = try await storeB.applyRemoteMeetingSyncEnvelope(sourceEnv)

        // Order 2 (storeC): tombstoned source arrives FIRST, then target arrives SECOND.
        _ = try await storeC.applyRemoteMeetingSyncEnvelope(sourceEnv)
        _ = try await storeC.applyRemoteMeetingSyncEnvelope(targetEnv)

        for peer in [storeB, storeC] {
            let loadedMerged = try await peer.detail(earlier.id)
            let merged = try XCTUnwrap(loadedMerged)
            XCTAssertEqual(merged.segments.count, 2)
            XCTAssertTrue(merged.segments.contains { $0.text == "Later line" && abs($0.startTime - 68) < 0.01 })
            let livePeerSource = try await peer.liveMeeting(later.id)
            XCTAssertNil(livePeerSource, "tombstoned source must disappear on peer")
        }
    }

    // MARK: - Audio Test Helpers

    private func writeSineCAF(to url: URL, duration: TimeInterval, sampleRate: Double) throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false))
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false)
        let frameCount = AVAudioFrameCount((duration * sampleRate).rounded())
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let data = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0..<Int(frameCount) {
            data[i] = sin(Float(i) * 440.0 * 2.0 * .pi / Float(sampleRate)) * 0.25
        }
        try file.write(from: buffer)
    }

    private func transcodeCAFToM4A(from source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let session = try XCTUnwrap(AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A))
        try await session.export(to: destination, as: .m4a)
    }
}

private struct TestAudioResolver: MeetingAudioChannelResolving {
    let root: URL

    func resolve(relativeAudioDirectory: String) throws -> MeetingAudioChannels {
        let dir = root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
        return MeetingAudioChannels(
            system: MeetingAudioLayout.channelFile(named: "system", in: dir),
            microphone: MeetingAudioLayout.channelFile(named: "microphone", in: dir))
    }

    func resolveDirectory(relativeAudioDirectory: String) throws -> URL? {
        root.appendingPathComponent(relativeAudioDirectory, isDirectory: true)
    }
}

private struct TestAudioRoot: MeetingMergeAudioRootResolving {
    let root: URL
    func currentAudioRoot() -> URL { root }
}
