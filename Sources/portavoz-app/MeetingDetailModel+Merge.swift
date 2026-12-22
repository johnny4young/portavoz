import ApplicationKit
import Foundation
import PortavozCore

extension MeetingDetailModel {
    func loadMergeCandidate() async {
        guard let candidate = try? await client.meetingDetailMergeCandidate(meetingID) else {
            state.mergeCandidate = nil
            return
        }
        state.mergeCandidate = candidate
    }

    func dismissMergeCandidate() async {
        guard let candidate = state.mergeCandidate else { return }
        state.mergeCandidate = nil
        try? await client.dismissMeetingDetailMergeSuggestion(
            firstID: candidate.targetID,
            secondID: candidate.sourceID)
    }

    func mergeWithMeeting(_ otherID: MeetingID) async -> Effect? {
        state.isMergingMeeting = true
        defer { state.isMergingMeeting = false }
        // Release the active playback lease synchronously before reserving both
        // audio directories for merge removal.
        invalidatePlayback()
        do {
            let result = try await client.mergeMeetings(firstID: meetingID, secondID: otherID)
            state.mergeCandidate = nil
            client.requestMeetingDetailSearchReindex()
            client.requestMeetingDetailMemoryGraphReindex()
            if result.targetMeetingID == meetingID {
                await reloadPlayback()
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
