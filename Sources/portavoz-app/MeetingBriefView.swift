import ApplicationKit
import PortavozCore
import SwiftUI
import PortavozDesignKit

/// Library-owned wrapper around the reusable exact brief artifact.
struct MeetingBriefView: View {
    let brief: MeetingBrief
    @Binding var route: Route?
    var onOpenMeetingMoment: ((MeetingID, TimeInterval?) -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                MeetingBriefArtifactView(
                    brief: brief,
                    openMeeting: openMeeting,
                    openMeetingMoment: openMeetingMoment)
            }
            .frame(minHeight: 280, maxHeight: 520)
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .accessibilityIdentifier("brief-close-button")
                Button {
                    dismiss()
                    route = .recording(brief.event)
                } label: {
                    Label("Record this meeting", systemImage: PVSymbol.record)
                }
                .buttonStyle(.pvPrimary)
                .accessibilityIdentifier("brief-record-button")
                .help("Starts recording linked to this event: the meeting gets its real title")
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func openMeeting(_ meetingID: MeetingID) {
        dismiss()
        route = .meeting(meetingID)
    }

    private func openMeetingMoment(_ meetingID: MeetingID, at timestamp: TimeInterval?) {
        dismiss()
        if let onOpenMeetingMoment {
            onOpenMeetingMoment(meetingID, timestamp)
        } else {
            route = .meeting(meetingID)
        }
    }
}
