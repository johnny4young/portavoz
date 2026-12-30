import ApplicationKit
import Foundation
import PortavozCore

/// Merging this meeting with another session: the offered peer and the one in flight.
struct MeetingDetailMeetingMerge {
    var candidate: MeetingMergeCandidate?
    var isMerging = false
}

extension MeetingDetailModel {
    func loadMergeCandidate() async {
        let candidate = try? await client.meetingDetailMergeCandidate(meetingID)
        mutateMeetingMerge { $0.candidate = candidate }
    }

    func dismissMergeCandidate() async {
        guard let candidate = state.meetingMerge.candidate else { return }
        mutateMeetingMerge { $0.candidate = nil }
        try? await client.dismissMeetingDetailMergeSuggestion(
            firstID: candidate.targetID,
            secondID: candidate.sourceID)
    }

    func mergeWithMeeting(_ otherID: MeetingID) async -> Effect? {
        mutateMeetingMerge { $0.isMerging = true }
        defer { mutateMeetingMerge { $0.isMerging = false } }
        // Release the active playback lease synchronously before reserving both
        // audio directories for merge removal.
        invalidatePlayback()
        do {
            let result = try await client.mergeMeetings(firstID: meetingID, secondID: otherID)
            mutateMeetingMerge { $0.candidate = nil }
            client.requestMeetingDetailSearchReindex()
            client.requestMeetingDetailMemoryGraphReindex()
            if result.targetMeetingID == meetingID {
                await reloadPlayback()
                await reloadCalendarNamesAfterMerge()
                // A third part of the same event may be waiting.
                await loadMergeCandidate()
            }
            return .meetingMerged(result.targetMeetingID)
        } catch is CancellationError {
            await reloadPlayback()
            return nil
        } catch {
            await reloadPlayback()
            return .operationFailed(UseCaseErrorMessages.describe(error))
        }
    }
}
