import ApplicationKit
import Foundation
import PortavozCore

extension LibraryModel {
    func handleTrashAction(_ action: Action) async -> Bool {
        switch action {
        case .restore(let id):
            await restoreTrashMeeting(id)
            await refreshTrashDriveStatus()
            return true
        case .purge(let entry):
            await purge(entry, allowTextOnlyWhenRootUnavailable: false)
            return true
        case .confirmTextOnlyPurge:
            guard let pending = state.pendingTextOnlyPurge else { return true }
            // Dismiss before awaiting so any thrown backup warning or partial-removal error surfaces cleanly.
            clearPendingTextOnlyPurge()
            await purge(pending.entry, allowTextOnlyWhenRootUnavailable: true)
            return true
        case .cancelTextOnlyPurge:
            clearPendingTextOnlyPurge()
            return true
        case .refreshTrashDriveStatus:
            await refreshTrashDriveStatus()
            return true
        default:
            return false
        }
    }

    func purge(_ entry: LibraryTrashItem, allowTextOnlyWhenRootUnavailable: Bool) async {
        await recordTrashAction {
            let outcome = try await client.purgeLibraryMeeting(
                entry,
                allowTextOnlyWhenRootUnavailable: allowTextOnlyWhenRootUnavailable)
            if case .audioRootUnavailable(let path) = outcome {
                setPendingTextOnlyPurge(PendingTextOnlyPurge(entry: entry, unavailableRootPath: path))
                return
            }
            await refreshTrashDriveStatus()
        }
    }

    func refreshTrashDriveStatus() async {
        trashDriveStatusRequest &+= 1
        let requestID = trashDriveStatusRequest
        let status = await client.trashDriveStatus()
        guard !Task.isCancelled, requestID == trashDriveStatusRequest else { return }
        applyTrashDriveStatus(status)
    }
}

/// What a brief line can depend on in a meeting row.
struct MeetingSignature: Equatable {
    let id: MeetingID
    let title: String
    let startedAt: Date
    let endedAt: Date?
    let transcriptRevision: Int

    init(_ meeting: Meeting) {
        id = meeting.id
        title = meeting.title
        startedAt = meeting.startedAt
        endedAt = meeting.endedAt
        transcriptRevision = meeting.transcriptRevision
    }
}

/// What today's talk totals and day axis can depend on.
struct TodaySignature: Equatable {
    let meetings: [MeetingSignature]
    let strips: [VoiceStripColumns]
    let events: [UpcomingEvent]
}

struct OpenItemSignature: Equatable {
    let id: UUID
    let text: String
}
