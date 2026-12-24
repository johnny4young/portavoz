import Foundation
import PortavozCore
import StorageKit

struct OwnedImportAudio: ImportMeetingAudioFiles {
    let copy: AudioImportCopy

    func copySystemAudio(from source: URL, meetingID: MeetingID) throws -> ImportedMeetingAudio {
        try Task.checkCancellation()
        return ImportedMeetingAudio(fileURL: copy.fileURL, relativeDirectory: copy.relativeDirectory)
    }

    func discardImportedAudio(_ audio: ImportedMeetingAudio) {
        // The queue published this copy before model work. A model failure
        // preserves it for explicit retry; ephemeral import rollback no longer owns it.
    }
}

struct OwnedImportPreferences: ImportMeetingPreferences {
    let value: ImportMeetingPreferencesSnapshot
    func importMeetingPreferences() -> ImportMeetingPreferencesSnapshot { value }
}

struct OwnedImportStore: ImportMeetingStore {
    let store: MeetingStore
    let job: ProcessingJob
    let owner: String
    let copy: AudioImportCopy
    let summaries: any ImportSummaryPlanning
    let now: @Sendable () -> Date

    func installImportedMeeting(
        _ meeting: Meeting, speakers: [Speaker], segments: [TranscriptSegment]
    ) async throws {
        try Task.checkCancellation()
        guard let end = meeting.endedAt else { throw AudioImportFileError.invalidOwnedCopy }
        let duration = end.timeIntervalSince(meeting.startedAt)
        let summary = duration > 0 && !TranscriptContentPolicy.retainLexicalSegments(segments).isEmpty
            ? try await owedSummary(meeting, speakers: speakers, segments: segments)
            : []
        _ = try await store.completeAudioImport(
            job.id, owner: owner,
            artifact: TranscriptionArtifact(
                meetingID: meeting.id, inputFingerprint: job.inputFingerprint, sourceTranscriptRevision: 0,
                language: meeting.language, speakers: speakers, segments: segments),
            audioDuration: duration, audioDigest: copy.digest, enqueue: summary, at: now())
    }

    private func owedSummary(
        _ meeting: Meeting, speakers: [Speaker], segments: [TranscriptSegment]
    ) async throws -> [ProcessingJobRequest] {
        do {
            // Planned from the order the summary worker reads back, or its
            // fingerprint would not match.
            return try await summaries.importedSummaryJobs(
                meeting: meeting, speakers: speakers, segments: TranscriptSegmentOrder.canonical(segments),
                transcriptRevision: meeting.transcriptRevision + 1)
        } catch {
            try Task.checkCancellation()
            // The transcript outranks its summary. The worker replaces a job whose
            // fingerprint is not the summary's with the one it computes itself.
            return [ProcessPostCaptureJobs.summaryJobRequest(
                fingerprint: job.inputFingerprint, priority: ProcessPostCaptureJobs.importedSummaryPriority)]
        }
    }
}
