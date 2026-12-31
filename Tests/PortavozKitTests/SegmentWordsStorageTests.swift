import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit

final class SegmentWordsStorageTests: XCTestCase {
    private func makeWordTimedSegment(
        id: UUID = UUID(),
        meetingID: MeetingID,
        channel: AudioChannel = .system,
        speakerID: SpeakerID? = nil,
        startTime: TimeInterval = 0,
        endTime: TimeInterval = 10,
        words: [TimedWord],
        textOverride: String? = nil,
        rawText: String? = nil
    ) -> TranscriptSegment {
        TranscriptSegment(
            id: id,
            meetingID: meetingID,
            speakerID: speakerID,
            channel: channel,
            text: textOverride ?? TimedWord.joinedText(words),
            rawText: rawText,
            language: "en",
            startTime: startTime,
            endTime: endTime,
            isFinal: true,
            words: words)
    }

    func testMigrationV73ToV74AddsEmptySegmentWordsTableAndLeavesLegacySegmentsNil() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-v74-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dbURL = root.appendingPathComponent("library.sqlite")
        let meeting = Meeting(title: "Legacy v73", startedAt: Date(timeIntervalSince1970: 1_785_000_000))
        let legacySegment = TranscriptSegment(
            meetingID: meeting.id,
            channel: .system,
            text: "Legacy transcript text",
            startTime: 0,
            endTime: 4,
            isFinal: true)
        let timestamp = Date(timeIntervalSince1970: 1_785_000_005)

        do {
            let queue = try DatabaseQueue(path: dbURL.path)
            let migrator = StorageSchema.migrator()
            try migrator.migrate(queue, upTo: "v73")
            try await queue.write { db in
                try MeetingRecord(meeting, createdAt: timestamp, updatedAt: timestamp).insert(db)
                try SegmentRecord(legacySegment, createdAt: timestamp, updatedAt: timestamp).insert(db)
            }
        }

        let store = try MeetingStore(databaseURL: dbURL)
        let loadedDetail = try await store.postCaptureDetail(meeting.id)
        let detail = try XCTUnwrap(loadedDetail)
        XCTAssertEqual(detail.segments.count, 1)
        XCTAssertNil(detail.segments[0].words)

        try await store.database.read { db in
            let columns = try db.columns(in: "segmentWords")
            XCTAssertEqual(Set(columns.map(\.name)), ["segmentID", "data"])
            XCTAssertEqual(columns.first { $0.name == "segmentID" }?.isNotNull, true)
            let fks = try db.foreignKeys(on: "segmentWords")
            XCTAssertEqual(fks.count, 1)
            XCTAssertEqual(fks[0].destinationTable, "segment")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM segmentWords"), 0)
        }
    }

    func testCodecRoundTripsEnglishMultibyteSpanishCJKAndTrimmedWhitespace() throws {
        let meetingID = MeetingID()

        // English with negative delta (word drifting slightly before segment.startTime)
        let enWords = [
            TimedWord(text: "Hello,", startTime: 4.85, endTime: 5.12),
            TimedWord(text: "world!", startTime: 5.20, endTime: 5.95),
        ]
        let enSeg = makeWordTimedSegment(
            meetingID: meetingID, startTime: 5.0, endTime: 6.0,
            words: enWords, textOverride: "  Hello, world! \n")
        let enData = try XCTUnwrap(SegmentWordsCodec.encode(enWords, for: enSeg))
        XCTAssertEqual(enData.count, 21 + enWords.count * 11)
        XCTAssertEqual(SegmentWordsCodec.decode(enData, for: enSeg), enWords)

        // Spanish multibyte UTF-8 characters (ñ, á, ó)
        let esWords = [
            TimedWord(text: "Mañana", startTime: 0.1, endTime: 0.6),
            TimedWord(text: "habrá", startTime: 0.7, endTime: 1.1),
            TimedWord(text: "reunión", startTime: 1.2, endTime: 1.9),
        ]
        let esSeg = makeWordTimedSegment(
            meetingID: meetingID, startTime: 0.0, endTime: 2.0, words: esWords)
        let esData = try XCTUnwrap(SegmentWordsCodec.encode(esWords, for: esSeg))
        XCTAssertEqual(SegmentWordsCodec.decode(esData, for: esSeg), esWords)

        // CJK unspaced script (hasLeadingSpace == false)
        let cjkWords = [
            TimedWord(text: "今日", startTime: 0.2, endTime: 0.7, hasLeadingSpace: false),
            TimedWord(text: "は", startTime: 0.7, endTime: 0.9, hasLeadingSpace: false),
            TimedWord(text: "会議", startTime: 1.0, endTime: 1.8, hasLeadingSpace: false),
            TimedWord(text: "です", startTime: 1.8, endTime: 2.4, hasLeadingSpace: false),
        ]
        let cjkSeg = makeWordTimedSegment(
            meetingID: meetingID, startTime: 0.0, endTime: 3.0, words: cjkWords)
        let cjkData = try XCTUnwrap(SegmentWordsCodec.encode(cjkWords, for: cjkSeg))
        XCTAssertEqual(SegmentWordsCodec.decode(cjkData, for: cjkSeg), cjkWords)
    }

    func testCodecRejectsCorruptionTruncationMismatchedBoundsAndRewrittenSegments() throws {
        let meetingID = MeetingID()
        let words = [
            TimedWord(text: "mañana", startTime: 1.0, endTime: 1.5),
            TimedWord(text: "vamos", startTime: 1.6, endTime: 2.2),
        ]
        let segment = makeWordTimedSegment(
            meetingID: meetingID, startTime: 0.5, endTime: 2.5, words: words)
        let valid = try XCTUnwrap(SegmentWordsCodec.encode(words, for: segment))

        // Wrong version byte
        var badVersion = valid
        badVersion[0] = 0x02
        XCTAssertNil(SegmentWordsCodec.decode(badVersion, for: segment))

        // Truncated and oversized payloads
        XCTAssertNil(SegmentWordsCodec.decode(valid.dropLast(), for: segment))
        XCTAssertNil(SegmentWordsCodec.decode(valid + Data([0]), for: segment))
        XCTAssertNil(SegmentWordsCodec.decode(Data([1, 2, 3]), for: segment))

        // Unknown flag bit
        var badFlags = valid
        badFlags[21 + 10] = 0x02
        XCTAssertNil(SegmentWordsCodec.decode(badFlags, for: segment))

        // Mid-character UTF-8 split ("mañana": 'ñ' starts at byte 2, length 3 splits 'ñ')
        var splitScalar = valid
        splitScalar[21] = 3
        splitScalar[21 + 1] = 0
        XCTAssertNil(SegmentWordsCodec.decode(splitScalar, for: segment))

        // Changed segment startTime or endTime with identical text
        let shiftedStart = makeWordTimedSegment(
            meetingID: meetingID, startTime: 0.6, endTime: 2.5, words: words)
        XCTAssertNil(SegmentWordsCodec.decode(valid, for: shiftedStart))

        let shiftedEnd = makeWordTimedSegment(
            meetingID: meetingID, startTime: 0.5, endTime: 2.6, words: words)
        XCTAssertNil(SegmentWordsCodec.decode(valid, for: shiftedEnd))

        // Rewritten segment (rawText != nil) rejected on both encode and decode
        let rewritten = makeWordTimedSegment(
            meetingID: meetingID, startTime: 0.5, endTime: 2.5,
            words: words, rawText: "manana vamos")
        XCTAssertNil(SegmentWordsCodec.encode(words, for: rewritten))
        XCTAssertNil(SegmentWordsCodec.decode(valid, for: rewritten))

        // Interpolated words rejected on encode
        let interpolated = [TimedWord(text: "mañana", startTime: 1.0, endTime: 1.5, isInterpolated: true)]
        let interpSeg = makeWordTimedSegment(
            meetingID: meetingID, startTime: 0.5, endTime: 2.5, words: interpolated)
        XCTAssertNil(SegmentWordsCodec.encode(interpolated, for: interpSeg))
    }

    func testSameSegmentIDWithChangedStartTimeOrRewriteNeverHydratesStaleWords() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Reuse ID", startedAt: Date())
        try await store.save(meeting)

        let sharedID = UUID()
        let words = [
            TimedWord(text: "hello", startTime: 0.5, endTime: 1.2),
            TimedWord(text: "world", startTime: 6.0, endTime: 7.0),
        ]
        let original = makeWordTimedSegment(
            id: sharedID, meetingID: meeting.id, startTime: 0, endTime: 10, words: words)
        try await store.replaceCast(for: meeting.id, speakers: [], segments: [original])

        let rawPlain = try await store.detail(meeting.id)
        let detailPlain = try XCTUnwrap(rawPlain)
        XCTAssertNil(detailPlain.segments[0].words)
        let rawHydrated = try await store.postCaptureDetail(meeting.id)
        let detailHydrated = try XCTUnwrap(rawHydrated)
        XCTAssertEqual(detailHydrated.segments[0].words, words)

        // Case 1 (A4): same segment.id reinserted with different startTime and same text (no words).
        let moved = TranscriptSegment(
            id: sharedID, meetingID: meeting.id, channel: .system,
            text: "hello world", startTime: 2, endTime: 12, isFinal: true, words: nil)
        try await store.replaceCast(for: meeting.id, speakers: [], segments: [moved])
        let rawAfterMove = try await store.postCaptureDetail(meeting.id)
        let afterMove = try XCTUnwrap(rawAfterMove)
        XCTAssertNil(afterMove.segments[0].words)
        let countAfterMove = try await store.database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM segmentWords")
        }
        XCTAssertEqual(countAfterMove, 0)

        // Case 2 (A4): re-seed aligned words, then rewrite same segment.id via vocabulary normalization.
        try await store.replaceCast(for: meeting.id, speakers: [], segments: [original])
        let rewritten = TranscriptSegment(
            id: sharedID, meetingID: meeting.id, channel: .system,
            text: "Hello World", rawText: "hello world",
            startTime: 0, endTime: 10, isFinal: true, words: nil)
        try await store.replaceCast(for: meeting.id, speakers: [], segments: [rewritten])
        let rawAfterRewrite = try await store.postCaptureDetail(meeting.id)
        let afterRewrite = try XCTUnwrap(rawAfterRewrite)
        XCTAssertNil(afterRewrite.segments[0].words)
        let countAfterRewrite = try await store.database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM segmentWords")
        }
        XCTAssertEqual(countAfterRewrite, 0)

        // Case 3: direct save(_ segments:) preserves words on speaker-only edit, drops on timing change.
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        try await store.save([speaker])
        try await store.replaceCast(for: meeting.id, speakers: [speaker], segments: [original])
        let rawEditDetail = try await store.detail(meeting.id)
        var speakerOnlyEdit = try XCTUnwrap(rawEditDetail).segments[0]
        XCTAssertNil(speakerOnlyEdit.words)
        speakerOnlyEdit.speakerID = speaker.id
        try await store.save([speakerOnlyEdit])
        let preservedWords = try await store.postCaptureDetail(meeting.id)?.segments[0].words
        XCTAssertEqual(preservedWords, words)

        let timingChanged = TranscriptSegment(
            id: sharedID, meetingID: meeting.id, speakerID: speaker.id, channel: .system,
            text: "hello world", startTime: 1, endTime: 10, isFinal: true, words: nil)
        try await store.save([timingChanged])
        let clearedWords = try await store.postCaptureDetail(meeting.id)?.segments[0].words
        XCTAssertNil(clearedWords)
    }

    func testTwoHourMeetingAcrossThreeFullRevisionsStaysUnderOneMBWithZeroOrphans() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Two Hour Meeting", startedAt: Date())
        try await store.save(meeting)

        func buildRevision(
            systemCount: Int,
            micCount: Int,
            speaker: Speaker?
        ) -> [TranscriptSegment] {
            var segments: [TranscriptSegment] = []
            segments.reserveCapacity(systemCount + micCount)
            for idx in 0..<systemCount {
                let base = Double(idx) * 4.8
                let words = (0..<12).map { w in
                    TimedWord(
                        text: "word\(w)",
                        startTime: base + Double(w) * 0.35,
                        endTime: base + Double(w) * 0.35 + 0.25)
                }
                segments.append(makeWordTimedSegment(
                    meetingID: meeting.id,
                    channel: .system,
                    speakerID: speaker?.id,
                    startTime: base,
                    endTime: base + 4.6,
                    words: words))
            }
            for idx in 0..<micCount {
                let base = Double(idx) * 14.0
                let words = (0..<10).map { w in
                    TimedWord(
                        text: "mic\(w)",
                        startTime: base + Double(w) * 0.3,
                        endTime: base + Double(w) * 0.3 + 0.2)
                }
                segments.append(makeWordTimedSegment(
                    meetingID: meeting.id,
                    channel: .microphone,
                    speakerID: nil,
                    startTime: base,
                    endTime: base + 4.0,
                    words: words))
            }
            return segments
        }

        // Revision 1: initial transcription (1,500 system x 12 words = 18,000 remote words + 500 mic)
        let rev1 = buildRevision(systemCount: 1_500, micCount: 500, speaker: nil)
        try await store.replaceCast(for: meeting.id, speakers: [], segments: rev1)

        // Revision 2: diarization cast replacement
        let spk1 = Speaker(meetingID: meeting.id, label: "S1")
        let rev2 = buildRevision(systemCount: 1_500, micCount: 500, speaker: spk1)
        try await store.replaceCast(for: meeting.id, speakers: [spk1], segments: rev2)

        // Revision 3: Refine install
        let spk2 = Speaker(meetingID: meeting.id, label: "S1")
        let rev3 = buildRevision(systemCount: 1_500, micCount: 500, speaker: spk2)
        let rawCurrent = try await store.detail(meeting.id)
        let current = try XCTUnwrap(rawCurrent).meeting
        _ = try await store.applyRefinedCast(
            for: meeting.id,
            expectedTranscriptRevision: current.transcriptRevision,
            language: "en",
            speakers: [spk2],
            segments: rev3,
            generationRun: nil)

        let stats: (liveRows: Int, orphanRows: Int, totalBytes: Int) = try await store.database.read { db in
            let liveRows = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM segmentWords") ?? -1
            let orphanRows = try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM segmentWords
                    WHERE segmentID IN (SELECT id FROM segment WHERE deletedAt IS NOT NULL)
                    """) ?? -1
            let totalBytes = try Int.fetchOne(
                db,
                sql: "SELECT COALESCE(SUM(length(data)), 0) FROM segmentWords") ?? -1
            return (liveRows, orphanRows, totalBytes)
        }

        XCTAssertEqual(stats.liveRows, 1_500, "only live .system segments should have segmentWords rows")
        XCTAssertEqual(stats.orphanRows, 0, "tombstoned segments must have zero surviving segmentWords")
        XCTAssertLessThan(stats.totalBytes, 1_000_000)
        XCTAssertEqual(stats.totalBytes, 1_500 * (21 + 12 * 11))
    }

    func testDirectSaveReadsStoredSegmentsInBatches() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Long", startedAt: Date())
        try await store.save(meeting)
        let segments = (0..<501).map { index in
            TranscriptSegment(
                meetingID: meeting.id, channel: .system, text: "Segment \(index)",
                startTime: Double(index), endTime: Double(index) + 1)
        }
        try await store.save(segments)
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.database.write { db in
            _ = try SegmentRecord.updateAll(db, Column("createdAt").set(to: created))
        }

        let reads = try await SQLReadStatementCounter.measure(store.database) {
            try await store.save(segments)
        }.readStatements

        XCTAssertEqual(reads, 2, "501 segments are two batches")
        let kept = try await store.database.read { db in
            try SegmentRecord.filter(Column("createdAt") == created).fetchCount(db)
        }
        XCTAssertEqual(kept, 501)
    }

    func testTrimAndTombstonedDirectSaveLeaveNoWordsForCutOrRetiredSpeech() async throws {
        let store = try MeetingStore.inMemory()
        let start = Date(timeIntervalSince1970: 1_000)
        let meeting = Meeting(
            title: "Trim", startedAt: start, endedAt: start.addingTimeInterval(900),
            audioDirectory: "Audio/trim", transcriptRevision: 2)
        try await store.save(meeting)
        func timed(_ start: TimeInterval, _ end: TimeInterval) -> TranscriptSegment {
            makeWordTimedSegment(
                meetingID: meeting.id, startTime: start, endTime: end,
                words: [TimedWord(text: "hi", startTime: start + 1, endTime: end - 1)])
        }
        let kept = timed(0, 300)
        let crossing = timed(380, 400)
        let later = timed(500, 520)
        try await store.save([kept, crossing, later])

        try await store.trimMeetingTail(meetingID: meeting.id, expectedTranscriptRevision: 2, cutoff: 390)
        // Re-saving a tombstoned row with words must not store them again.
        try await store.save([later])

        let storedIDs = try await store.database.read { db in
            try String.fetchAll(db, sql: "SELECT segmentID FROM segmentWords")
        }
        XCTAssertEqual(storedIDs, [kept.id.uuidString])
    }

    func testPurgeCascadesSegmentWordsAndDetailNeverHydratesWords() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Channels & Purge", startedAt: Date())
        let sysWords = [TimedWord(text: "remote", startTime: 0.2, endTime: 0.8)]
        let roomWords = [TimedWord(text: "room", startTime: 1.2, endTime: 1.8)]
        let micWords = [TimedWord(text: "mine", startTime: 2.2, endTime: 2.8)]
        let segments = [
            makeWordTimedSegment(meetingID: meeting.id, channel: .system, startTime: 0, endTime: 1, words: sysWords),
            makeWordTimedSegment(meetingID: meeting.id, channel: .room, startTime: 1, endTime: 2, words: roomWords),
            makeWordTimedSegment(meetingID: meeting.id, channel: .microphone, startTime: 2, endTime: 3, words: micWords),
        ]
        try await store.saveImportedMeeting(meeting, speakers: [], segments: segments)

        let rawPlain = try await store.detail(meeting.id)
        let plain = try XCTUnwrap(rawPlain)
        XCTAssertTrue(plain.segments.allSatisfy { $0.words == nil })

        let rawPostCapture = try await store.postCaptureDetail(meeting.id)
        let postCapture = try XCTUnwrap(rawPostCapture)
        let byChannel = Dictionary(uniqueKeysWithValues: postCapture.segments.map { ($0.channel, $0.words) })
        XCTAssertEqual(byChannel[.system] ?? nil, sysWords)
        XCTAssertEqual(byChannel[.room] ?? nil, roomWords)
        XCTAssertNil(byChannel[.microphone] ?? nil)

        try await store.delete(meeting.id)
        try await store.purge(meeting.id)
        let remaining = try await store.database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM segmentWords")
        }
        XCTAssertEqual(remaining, 0)
    }

    func testSyncReplayPreservesMatchingSegmentWordsAndDropsModifiedOnes() async throws {
        let store = try MeetingStore.inMemory()
        let startedAt = Date(timeIntervalSince1970: 1_785_100_000)
        let meeting = Meeting(title: "Sync Replay", startedAt: startedAt)
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        let wordsA = [
            TimedWord(text: "alpha", startTime: 0.2, endTime: 0.7),
            TimedWord(text: "beta", startTime: 0.8, endTime: 1.4),
        ]
        let wordsB = [
            TimedWord(text: "gamma", startTime: 2.2, endTime: 2.7),
            TimedWord(text: "delta", startTime: 2.8, endTime: 3.4),
        ]
        let segA = makeWordTimedSegment(
            meetingID: meeting.id, speakerID: speaker.id,
            startTime: 0, endTime: 2, words: wordsA)
        let segB = makeWordTimedSegment(
            meetingID: meeting.id, speakerID: speaker.id,
            startTime: 2, endTime: 4, words: wordsB)
        try await store.saveImportedMeeting(meeting, speakers: [speaker], segments: [segA, segB])

        let pendingChanges = try await store.pendingMeetingSyncChanges()
        let change = try XCTUnwrap(pendingChanges.first { $0.meetingID == meeting.id })
        let peerDeviceID = UUID()
        let rawEnvelope = try await store.meetingSyncEnvelope(
            for: change, sourceDeviceID: peerDeviceID)
        let envelope = try XCTUnwrap(rawEnvelope)
        _ = try await store.acknowledgeMeetingSync(change)

        guard case .upsert(let aggregate) = envelope.mutation else {
            return XCTFail("expected upsert envelope")
        }
        // Keep segA identical in text/start/end/channel; shift segB's startTime remotely.
        var remoteMeeting = aggregate.meeting.value
        remoteMeeting.title = "Sync Replay Remote Edit"
        let updatedSegments: [MeetingSyncTimed<TranscriptSegment>] = aggregate.segments.map { timed in
            if timed.value.id == segB.id {
                let shifted = TranscriptSegment(
                    id: segB.id, meetingID: meeting.id, speakerID: speaker.id,
                    channel: .system, text: segB.text, language: segB.language,
                    startTime: 2.5, endTime: 4.5, isFinal: true)
                return MeetingSyncTimed(
                    value: shifted,
                    createdAt: timed.createdAt,
                    updatedAt: timed.updatedAt.addingTimeInterval(5))
            }
            return timed
        }
        let remoteAggregate = MeetingSyncAggregate(
            meeting: MeetingSyncTimed(
                value: remoteMeeting,
                createdAt: aggregate.meeting.createdAt,
                updatedAt: aggregate.meeting.updatedAt.addingTimeInterval(5)),
            speakers: aggregate.speakers,
            segments: updatedSegments,
            summaries: aggregate.summaries,
            contextItems: aggregate.contextItems,
            companionCards: aggregate.companionCards,
            transcriptCorrections: aggregate.transcriptCorrections)
        let remoteEnvelope = MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: peerDeviceID,
            generation: envelope.generation + 1,
            changedAt: envelope.changedAt.addingTimeInterval(5),
            mutation: .upsert(remoteAggregate))

        _ = try await store.applyRemoteMeetingSyncEnvelope(remoteEnvelope)

        let rawPostCapture = try await store.postCaptureDetail(meeting.id)
        let postCapture = try XCTUnwrap(rawPostCapture)
        let wordsByID = Dictionary(uniqueKeysWithValues: postCapture.segments.map { ($0.id, $0.words) })
        XCTAssertEqual(wordsByID[segA.id] ?? nil, wordsA)
        XCTAssertNil(wordsByID[segB.id] ?? nil)
        let storedRows = try await store.database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM segmentWords")
        }
        XCTAssertEqual(storedRows, 1)
    }

    func testCodecAndDirectSaveRejectUnicodeNormalizationUTF8ByteMismatch() async throws {
        let meetingID = MeetingID()
        let nfcText = "caf\u{00E9}" // 5 UTF-8 bytes
        let nfdWord = TimedWord(text: "cafe\u{0301}", startTime: 0.1, endTime: 0.8) // 6 UTF-8 bytes
        let mismatched = makeWordTimedSegment(
            meetingID: meetingID, startTime: 0, endTime: 1,
            words: [nfdWord], textOverride: nfcText)
        XCTAssertNil(SegmentWordsCodec.encode([nfdWord], for: mismatched))

        // Direct save changing NFC -> NFD with identical bounds must drop old byte-offset words.
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Normalization", startedAt: Date())
        let nfcWord = TimedWord(text: nfcText, startTime: 0.1, endTime: 0.8)
        let seg = makeWordTimedSegment(
            meetingID: meeting.id, startTime: 0, endTime: 1, words: [nfcWord])
        try await store.saveImportedMeeting(meeting, speakers: [], segments: [seg])
        let before = try await store.postCaptureDetail(meeting.id)?.segments[0].words
        XCTAssertEqual(before, [nfcWord])

        let nfdRewrite = TranscriptSegment(
            id: seg.id, meetingID: meeting.id, channel: .system,
            text: "cafe\u{0301}", language: "es",
            startTime: 0, endTime: 1, isFinal: true, words: nil)
        try await store.save([nfdRewrite])
        let after = try await store.postCaptureDetail(meeting.id)?.segments[0].words
        XCTAssertNil(after)
    }

    func testMeetingLibrarySnapshotHydratesSegmentWordsOnlyWhenRequested() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Subtitle snapshot", startedAt: Date())
        let remoteWords = [
            TimedWord(text: "Hello", startTime: 0.2, endTime: 0.8),
            TimedWord(text: "world", startTime: 0.9, endTime: 1.6),
        ]
        let remote = makeWordTimedSegment(
            meetingID: meeting.id, channel: .system, startTime: 0, endTime: 2, words: remoteWords)
        let mic = makeWordTimedSegment(
            meetingID: meeting.id, channel: .microphone, startTime: 2, endTime: 4,
            words: [TimedWord(text: "Local", startTime: 2.1, endTime: 2.9)])
        try await store.saveImportedMeeting(meeting, speakers: [], segments: [remote, mic])

        let rawDefault = try await store.meetingLibrarySnapshot(meeting.id)
        let defaultSnapshot = try XCTUnwrap(rawDefault)
        XCTAssertTrue(defaultSnapshot.detail.segments.allSatisfy { $0.words == nil })

        let rawExplicitFalse = try await store.meetingLibrarySnapshot(meeting.id, includeSegmentWords: false)
        let explicitFalse = try XCTUnwrap(rawExplicitFalse)
        XCTAssertTrue(explicitFalse.detail.segments.allSatisfy { $0.words == nil })

        let rawHydrated = try await store.meetingLibrarySnapshot(meeting.id, includeSegmentWords: true)
        let hydrated = try XCTUnwrap(rawHydrated)
        let wordsByID = Dictionary(
            uniqueKeysWithValues: hydrated.detail.segments.map { ($0.id, $0.words) })
        XCTAssertEqual(wordsByID[remote.id] ?? nil, remoteWords)
        XCTAssertNil(wordsByID[mic.id] ?? nil)

        let rawDetail = try await store.detail(meeting.id)
        let plainDetail = try XCTUnwrap(rawDetail)
        XCTAssertTrue(plainDetail.segments.allSatisfy { $0.words == nil })
    }
}
