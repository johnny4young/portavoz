import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import Testing

@testable import StorageKit

/// The merged meeting inherits every privacy record, evidence and unfinished
/// job of both parts.
@Suite
struct MeetingMergeRecordsTests {
    private static let base = Date(timeIntervalSince1970: 1_790_000_000)
    private static let mergedAt = base.addingTimeInterval(600)

    private func pair(in store: MeetingStore) async throws -> (Meeting, Meeting) {
        var saved: [Meeting] = []
        for offset in [0.0, 180.0] {
            let meeting = Meeting(
                title: "Sync", startedAt: Self.base.addingTimeInterval(offset),
                endedAt: Self.base.addingTimeInterval(offset + 60), lifecycleState: .ready)
            try await store.save(meeting)
            try await store.recordRemovedAudio(of: meeting)
            try await store.save([TranscriptSegment(
                meetingID: meeting.id, channel: .system, text: "Texto de prueba", startTime: 0, endTime: 5,
                isFinal: true)])
            saved.append(meeting)
        }
        return (saved[0], saved[1])
    }

    private func correct(_ segment: TranscriptSegment, of meeting: Meeting, in store: MeetingStore) async throws {
        _ = try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
            meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
            targetSegmentIDs: [segment.id], kind: .replaceText(text: "Texto corregido", language: "es"),
            sourceDeviceID: UUID(), createdAt: meeting.startedAt))
    }

    @Test
    func theReceiptNamesEverywhereEitherPartWasSent() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        for (meeting, host) in [(earlier, "api.github.com"), (later, "api.openai.com")] {
            try await store.recordDataEgressEvent(DataEgressEvent(
                meetingID: meeting.id, operation: .summaryGeneration, destinationScope: .remote,
                destinationHost: host, dataClassification: .meetingSummaryMaterial,
                consentSource: .summaryEngineSettings, providerID: host, modelID: "m",
                attemptedAt: Self.base.addingTimeInterval(300)))
        }
        let run = GenerationRun(
            meetingID: later.id, kind: .companion, providerID: "p", modelID: "m", inputFingerprint: "f",
            configJSON: "{}", startedAt: Self.base, finishedAt: Self.base, outcome: .failed)
        try await store.saveGenerationRun(run)

        try await store.commitMerge(earlier, later, at: Self.mergedAt)

        let receipt = try #require(try await store.privacyReceipt(for: earlier.id))
        #expect(Set(receipt.egressEvents.map(\.destinationHost)) == ["api.github.com", "api.openai.com"])
        #expect(receipt.generation.count == 1)
        // The part in Recently Deleted keeps its own receipt.
        #expect(try await store.dataEgressEvents(for: later.id).map(\.destinationHost) == ["api.openai.com"])
    }

    @Test(arguments: [0, 1, 2])
    func theReceiptIsOnlyCompleteWhenEveryPartWasTracked(oldPart: Int) async throws {
        let store = try MeetingStore.inMemory()
        let (first, second) = try await pair(in: store)
        let third = Meeting(
            title: "Sync", startedAt: Self.base.addingTimeInterval(300), endedAt: Self.base.addingTimeInterval(360),
            lifecycleState: .ready)
        try await store.save(third)
        try await store.recordRemovedAudio(of: third)
        func mergeAll() async throws -> PrivacyReceipt {
            try await store.commitMerge(first, second, at: Self.mergedAt)
            let merged = try #require(try await store.liveMeeting(first.id))
            try await store.commitMerge(merged, third, at: Self.mergedAt)
            return try #require(try await store.privacyReceipt(for: first.id))
        }
        // No generation run says so: only the date the part was stored does.
        let old = [first, second, third][oldPart]
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE meeting SET createdAt = ? WHERE id = ?",
                arguments: [Self.base, old.id.rawValue.uuidString])
        }

        let receipt = try await mergeAll()

        #expect(receipt.coverage == .since(receipt.trackingStartedAt))
    }

    @Test
    func aReceiptOfTrackedPartsStaysComplete() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        // An import can carry a run dated before it was stored here.
        try await store.saveGenerationRun(GenerationRun(
            meetingID: later.id, kind: .companion, providerID: "p", modelID: "m", inputFingerprint: "f",
            configJSON: "{}", startedAt: Self.base, finishedAt: Self.base, outcome: .failed))
        try await store.commitMerge(earlier, later, at: Self.mergedAt)
        #expect(try await store.privacyReceipt(for: earlier.id)?.coverage == .complete)
    }

    @Test
    func cardsKeepCurrentEvidenceAndTheOtherMacAcceptsThem() async throws {
        let store = try MeetingStore.inMemory()
        let peer = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        for meeting in [earlier, later] {
            let segment = try #require(try await store.detail(meeting.id)?.segments.first)
            let other = TranscriptSegment(
                meetingID: meeting.id, channel: .system, text: "Otra línea", startTime: 6, endTime: 8, isFinal: true)
            try await store.save([other])
            let cards = [segment, other].map { line in
                let id = UUID()
                return CompanionCard(
                    id: id, question: line.id == other.id ? "Corregida" : "Vigente", answer: "Respuesta",
                    kind: .context, source: "context", askedAt: 1,
                    evidence: CompanionCardEvidence(
                        cardID: id, sourceTranscriptRevision: meeting.transcriptRevision,
                        questionSegmentIDs: [line.id]))
            }
            try await store.save(cards, for: meeting.id)
            try await correct(other, of: meeting, in: store)
        }

        try await store.commitMerge(earlier, later, at: Self.mergedAt)
        try await store.sendMeetings(to: peer)

        for copy in [store, peer] {
            let revision = try #require(try await copy.liveMeeting(earlier.id)).transcriptRevision
            let cards = try await copy.companionCards(for: earlier.id)
            #expect(cards.count == 4)
            for card in cards {
                #expect(card.evidence?.sourceTranscriptRevision == (card.question == "Vigente" ? revision : nil))
            }
        }
        // A part restored from Recently Deleted still has its own evidence.
        #expect(try await store.companionCards(for: later.id).allSatisfy {
            $0.evidence?.sourceTranscriptRevision == later.transcriptRevision
        })
    }

    @Test
    func oneVoiceNamedByHandInBothPartsStaysOneSpeaker() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        let person = PersonID()
        try await store.database.write { db in
            try db.execute(
                sql: "INSERT INTO person (id, preferredName, createdAt, updatedAt) VALUES (?, 'Ana', ?, ?)",
                arguments: [person.rawValue.uuidString, Self.base, Self.base])
        }
        try await store.save([
            Speaker(meetingID: earlier.id, label: "S1", displayName: "Ana"),
            Speaker(meetingID: earlier.id, label: "S2", displayName: "Luis"),
            Speaker(meetingID: earlier.id, label: "S3", displayName: "Luis"),
            Speaker(meetingID: later.id, label: "S1", displayName: "ANA ", personID: person),
            Speaker(meetingID: later.id, label: "S2", displayName: "Luis"),
            Speaker(meetingID: later.id, label: "S3")
        ])

        try await store.commitMerge(earlier, later, at: Self.mergedAt)

        let speakers = try #require(try await store.detail(earlier.id)).speakers
        #expect(speakers.filter { $0.displayName == "Ana" }.map(\.personID) == [person])
        // Two voices share this name, so nothing says which of them this is.
        #expect(speakers.filter { $0.displayName == "Luis" }.count == 3)
        #expect(speakers.count == 5)
    }

    @Test
    func suggestedNamesFollowTheirSpeakersAndDeclinedOnesStayDeclined() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        var speakers: [Speaker] = []
        for (meeting, label) in [(earlier, "S1"), (later, "S1"), (later, "S2")] {
            speakers.append(Speaker(meetingID: meeting.id, label: label))
        }
        try await store.save(speakers)
        func proposal(_ speaker: Speaker, _ name: String) -> SpeakerNameProposal {
            SpeakerNameProposal(
                meetingID: speaker.meetingID, speakerID: speaker.id, speakerLabel: speaker.label, name: name,
                source: .transcript, evidence: "Hola", state: .suggested, createdAt: Self.base)
        }
        try await store.replaceSpeakerNameSuggestions([proposal(speakers[0], "Marta")], for: earlier.id)
        try await store.replaceSpeakerNameSuggestions(
            [proposal(speakers[1], "Marta"), proposal(speakers[2], "Pablo")], for: later.id)
        try await store.declineSpeakerNameProposal(proposal(speakers[1], "Marta"), at: Self.base)

        try await store.commitMerge(earlier, later, at: Self.mergedAt)

        let kept = try await store.speakerNameProposals(for: earlier.id)
        #expect(kept.map(\.name) == ["Pablo"])
        let live = try #require(try await store.detail(earlier.id)).speakers
        #expect(live.first { $0.id == kept.first?.speakerID }?.label == kept.first?.speakerLabel)
        #expect(try await store.declinedSpeakerNames(for: earlier.id) == ["Marta"])
    }

    @Test
    func theCalendarEventOfTheLaterPartIsKept() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        func setEvent(_ event: String, _ meeting: Meeting) async throws {
            try await store.database.write { db in
                try db.execute(
                    sql: "UPDATE meeting SET calendarEventID = ? WHERE id = ?",
                    arguments: [event, meeting.id.rawValue.uuidString])
            }
        }
        try await setEvent("event-2", later)
        try await store.commitMerge(earlier, later, at: Self.mergedAt)
        #expect(try await store.database.read { db in
            try String.fetchOne(
                db, sql: "SELECT calendarEventID FROM meeting WHERE id = ?",
                arguments: [earlier.id.rawValue.uuidString])
        } == "event-2")
    }

    @Test(arguments: [
        (nil, "event-2", ["Nadia", "Pablo"]),
        ("event-1", "event-2", ["Carlos", "Nadia"]),
        ("event-1", nil, ["Carlos", "Nadia"]),
        ("event-1", "event-1", ["Carlos", "Nadia", "Pablo"])
    ] as [(String?, String?, [String])])
    func onlyNamesFromTheLinkItKeepsStaySuggested(earlierLink: String?, laterLink: String?, kept: [String]) async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        func suggest(_ names: [(String, SpeakerNameSource)], in meeting: Meeting, link: String?) async throws {
            try await store.setCalendarEventID(link, for: meeting.id)
            let speakers = names.indices.map { Speaker(meetingID: meeting.id, label: "S\($0 + 1)") }
            try await store.save(speakers)
            try await store.replaceSpeakerNameSuggestions(zip(speakers, names).map { speaker, name in
                SpeakerNameProposal(
                    meetingID: meeting.id, speakerID: speaker.id, speakerLabel: speaker.label, name: name.0,
                    source: name.1, evidence: nil, state: .suggested, createdAt: Self.base)
            }, for: meeting.id, linkedEventID: link)
        }
        try await suggest([("Carlos", .calendar), ("Nadia", .transcript)], in: earlier, link: earlierLink)
        try await suggest([("Pablo", .calendar)], in: later, link: laterLink)

        try await store.commitMerge(earlier, later, at: Self.mergedAt)

        #expect(try await store.speakerNameProposals(for: earlier.id).map(\.name).sorted() == kept)
        #expect(try await store.calendarEventID(for: earlier.id) == earlierLink ?? laterLink)
    }

    @Test
    func aTranscriptWithoutAudioStillEndsAfterTheLaterPart() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        _ = try await store.mergeMeeting(MeetingMergeCommitRequest(
            sourceID: later.id, targetID: earlier.id, offsetSeconds: 60, mergedAudioDuration: 45,
            newAudioDirectory: nil, audioAssets: [], expectedTargetRevision: earlier.transcriptRevision,
            expectedSourceRevision: later.transcriptRevision, syncExposure: .meetings([]), timestamp: Self.mergedAt))
        // The later part ran for 60 s after the 60 s offset.
        #expect(try await store.liveMeeting(earlier.id)?.endedAt == Self.base.addingTimeInterval(120))
    }

    enum Transcription: CaseIterable, Sendable {
        case failed, voicesFailed, queued, importCancelled, neverRan
        case foundNoSpeech, silentAudio

        var isFinished: Bool { self == .foundNoSpeech || self == .silentAudio }
    }

    private func leave(_ meeting: Meeting, as state: Transcription, in store: MeetingStore) async throws {
        try await store.database.write { db in
            func job(_ kind: ProcessingJobKind, _ state: ProcessingJobState, _ code: String?) throws {
                try ProcessingJobRecord(ProcessingJob(
                    meetingID: meeting.id, kind: kind, inputFingerprint: "old-audio", state: state,
                    errorCode: code, createdAt: Self.base)).insert(db)
                try MeetingStore.reconcileProcessingLifecycle(for: meeting.id, at: Self.base, in: db)
            }
            func capture(_ health: AudioAssetHealthStatus) throws {
                let folder = "Audio/\(meeting.id.rawValue.uuidString)"
                try AudioAssetRecord(AudioAsset(
                    meetingID: meeting.id, channel: .system, role: .capture, relativePath: "\(folder)/system.caf",
                    durationSeconds: 60, healthStatus: health, createdAt: Self.base)).insert(db)
                try db.execute(
                    sql: """
                        UPDATE meeting SET audioDirectory = ?, lifecycleState = 'needsAttention',
                            lastProcessingError = 'transcription.empty' WHERE id = ?
                        """,
                    arguments: [folder, meeting.id.rawValue.uuidString])
                // Text without audio beside this part would refuse the pair by itself.
                try db.execute(
                    sql: "UPDATE meeting SET audioDirectory = 'Audio/other' WHERE audioDirectory IS NULL")
            }
            switch state {
            case .failed: try job(.transcription, .failed, "processing.transcription.failed")
            case .voicesFailed: try job(.diarization, .failed, "processing.diarization.failed")
            case .queued: try job(.transcription, .pending, nil)
            case .importCancelled: try job(.audioImport, .cancelled, "import.cancelled")
            case .neverRan: try capture(.healthy)
            case .foundNoSpeech:
                try job(.transcription, .failed, ProcessingJobFailure.transcriptionFoundNoSpeechCode)
            case .silentAudio: try capture(.silent)
            }
        }
    }

    /// Retrying after the merge would transcribe the whole file again and drop
    /// the names and evidence of the part that was fine.
    @Test(arguments: Transcription.allCases, [true, false])
    func onlyPartsWithAFinishedTranscriptionMerge(state: Transcription, isLater: Bool) async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        try await leave(isLater ? later : earlier, as: state, in: store)

        #expect(try await (store.suggestedMerge(around: earlier) != nil) == state.isFinished)
        #expect(await store.preflightError(earlier, later) == (state.isFinished ? nil : .transcriptUnfinished))
        do {
            try await store.commitMerge(earlier, later, at: Self.mergedAt)
            #expect(state.isFinished)
            let merged = try await store.liveMeeting(earlier.id)
            #expect(merged?.lifecycleState == .ready)
            #expect(merged?.lastProcessingError == nil)
            // Nothing is left that would transcribe the merged file.
            #expect(try await store.retryFailedProcessingJobs(for: earlier.id).isEmpty)
        } catch {
            #expect(MergeMeetings.mapStorageError(error) as? MergeMeetingsError == .transcriptUnfinished)
            #expect(!state.isFinished)
        }
    }

    private func claimSummary(
        _ fingerprint: String, for meeting: Meeting, in store: MeetingStore, at date: Date
    ) async throws -> ProcessingJob {
        _ = try await store.requeueSummaryJob(
            for: meeting.id, request: ProcessingJobRequest(
                kind: .summary, inputFingerprint: fingerprint, maxAttempts: 1), at: date)
        return try #require(try await store.claimPostCaptureJob(
            kinds: [.summary], owner: "worker", leaseDuration: 60, at: date))
    }

    @Test(arguments: ["processing.summary.failed", "processing.host.pressure"])
    func theNewSummarySettlesTheOneThatFailed(code: String) async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        let old = try await claimSummary("old", for: earlier, in: store, at: Self.base)
        // Held by a recording or waiting its turn, a summary is active work.
        await #expect(throws: StorageError.self) {
            try await store.commitMerge(earlier, later, at: Self.mergedAt)
        }
        try await store.failPostCaptureJob(
            old.id, owner: "worker", failure: ProcessingJobFailure(code: code), retryAt: nil, at: Self.base)
        #expect(try await store.liveMeeting(earlier.id)?.lifecycleState == .needsAttention)

        try await store.commitMerge(earlier, later, at: Self.mergedAt)
        let revision = try #require(try await store.liveMeeting(earlier.id)).transcriptRevision
        let new = try await claimSummary("merged", for: earlier, in: store, at: Self.mergedAt)
        _ = try await store.completeSummaryJob(
            new.id, owner: "worker",
            artifact: SummaryArtifact(
                inputFingerprint: "merged", sourceTranscriptRevision: revision,
                draft: SummaryDraft(
                    meetingID: earlier.id, recipeID: "general", language: "es", markdown: "Las dos partes",
                    actionItems: [], fingerprint: "material"),
                generationRun: GenerationRun(
                    meetingID: earlier.id, kind: .summary, providerID: "test", modelID: "model",
                    inputFingerprint: "merged", configJSON: "{\"sourceTranscriptRevision\":\(revision)}",
                    outputLanguage: "es", startedAt: Self.mergedAt,
                    finishedAt: Self.mergedAt, outcome: .succeeded)),
            at: Self.mergedAt)
        let merged = try await store.liveMeeting(earlier.id)
        #expect(merged?.lifecycleState == .ready)
        #expect(merged?.lastProcessingError == nil)
    }

    @Test(arguments: [nil, "en"] as [String?])
    func theLanguageOfTheLaterPartFillsAnUnknownOne(earlierLanguage: String?) async throws {
        let store = try MeetingStore.inMemory()
        var (earlier, later) = try await pair(in: store)
        earlier.language = earlierLanguage
        later.language = "es"
        for part in [earlier, later] { try await store.save(part) }
        try await store.commitMerge(earlier, later, at: Self.mergedAt)
        #expect(try await store.liveMeeting(earlier.id)?.language == earlierLanguage ?? "es")
    }

    @Test
    func anInterruptedRecordingIsNeitherSuggestedNorOpenedInTheSheet() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store)
        #expect(try await store.suggestedMerge(around: earlier) != nil)
        try await store.database.write { db in
            try db.execute(
                sql: """
                    UPDATE meeting SET audioDirectory = 'Audio/x', lifecycleState = 'needsAttention',
                        lastProcessingError = 'capture.publication.failed' WHERE id = ?
                    """,
                arguments: [later.id.rawValue.uuidString])
        }
        #expect(try await store.suggestedMerge(around: earlier) == nil)
        #expect(try await store.suggestedMerge(around: later) == nil)
        #expect(await store.preflightError(earlier, later) == .captureUnfinished)
    }

    @Test(arguments: [(0.0, "0 s"), (45, "45 s"), (120, "2 min"), (125, "2 min 5 s"), (7_500, "2 h 5 min"),
        (3_605, "1 h"), (273_600, "3 d 4 h")])
    func longGapsReadInHoursAndDays(seconds: Double, text: String) {
        #expect(MeetingMergeTimeline.gapDescription(seconds) == text)
    }
}
