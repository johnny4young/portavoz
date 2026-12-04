import ApplicationKit
import PortavozCore
import SwiftUI

/// One renderer for the immutable brief artifact used by the Library manual
/// flow and the menu-bar Skill's exact preview/result. Navigation is optional:
/// confirmation renders citations as evidence, never as competing actions.
struct MeetingBriefArtifactView: View {
    let brief: MeetingBrief
    let openMeeting: (@MainActor (MeetingID) -> Void)?
    var openMeetingMoment: (@MainActor (MeetingID, TimeInterval?) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !brief.event.attendees.isEmpty {
                Text(brief.event.attendees.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.ink3)
            }
            knowledge
            exportedFollowUps
            relatedMeetings
            openItems
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack {
            Label(brief.event.title, systemImage: "calendar")
                .font(.title3.weight(.semibold))
                .accessibilityIdentifier("brief-title")
            Spacer()
            Text(brief.event.startDate.formatted(
                date: .omitted,
                time: .shortened))
                .font(.headline)
                .foregroundStyle(.ink3)
        }
    }

    @ViewBuilder private var knowledge: some View {
        if !brief.whatToKnow.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("What to know")
                ForEach(brief.whatToKnow) { point in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("• \(point.text)").textSelection(.enabled)
                        source(
                            title: point.meetingTitle,
                            meetingID: point.meetingID,
                            identifier: "brief-knowledge-\(point.id.uuidString)")
                    }
                }
            }
            .padding(10)
            .pvCardSurface(cornerRadius: PVDesign.radiusSmall)
        }
    }

    @ViewBuilder private var relatedMeetings: some View {
        if !brief.related.isEmpty {
            sectionTitle("Related meetings")
            ForEach(brief.related) { related in
                source(
                    title: related.title,
                    detail: reasonText(related),
                    overview: related.overview,
                    meetingID: related.meetingID,
                    identifier: "brief-related-\(related.meetingID.rawValue.uuidString)")
            }
        }
    }

    @ViewBuilder private var exportedFollowUps: some View {
        if !brief.exportedFollowUps.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Tracked follow-ups")
                ForEach(brief.exportedFollowUps) { followUp in
                    followUpRow(followUp)
                }
            }
        }
    }

    private func followUpRow(_ followUp: MeetingBrief.ExportedFollowUp) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: followUpSymbol(followUp))
                    .font(.caption)
                    .foregroundStyle(followUpTint(followUp))
                Text(verbatim: followUp.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
            }
            HStack(spacing: 6) {
                Text(verbatim: followUpBadgeText(followUp))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(followUpTint(followUp))
                    .pvPill(followUpTint(followUp).opacity(0.12))
                if followUp.isOverdue {
                    Text("Overdue")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(PVDesign.caution)
                        .pvPill(PVDesign.caution.opacity(0.12))
                }
                if let owner = followUp.ownerName, !owner.isEmpty {
                    Text(verbatim: owner)
                        .font(.caption2)
                        .foregroundStyle(.ink3)
                        .lineLimit(1)
                }
            }
            followUpMomentControl(followUp)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pvCardSurface(cornerRadius: PVDesign.radiusSmall)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("brief-followup-\(followUp.commitmentID.rawValue.uuidString)")
    }

    @ViewBuilder
    private func followUpMomentControl(
        _ followUp: MeetingBrief.ExportedFollowUp
    ) -> some View {
        let labelText = followUpMomentText(followUp)
        if let open = openMeetingMoment ?? openMeeting.map({ handler in { id, _ in handler(id) } }) {
            Button {
                open(followUp.sourceMeetingID, followUp.evidenceTimestamp)
            } label: {
                Label(labelText, systemImage: "play.circle")
                    .font(.caption2)
            }
            .buttonStyle(.pvLink)
            .help("Open the meeting at this moment")
            .accessibilityIdentifier(
                "brief-followup-moment-\(followUp.commitmentID.rawValue.uuidString)")
        } else {
            Text(verbatim: labelText)
                .font(.caption2)
                .foregroundStyle(.ink3)
                .accessibilityIdentifier(
                    "brief-followup-moment-\(followUp.commitmentID.rawValue.uuidString)")
        }
    }

    private func followUpMomentText(_ followUp: MeetingBrief.ExportedFollowUp) -> String {
        guard let timestamp = followUp.evidenceTimestamp else {
            return followUp.sourceMeetingTitle
        }
        let clock = ClockFormat.mmss(timestamp, locale: AppLanguage.current.locale)
        return "\(followUp.sourceMeetingTitle) · \(clock)"
    }

    private func followUpBadgeText(_ followUp: MeetingBrief.ExportedFollowUp) -> String {
        let providerName = followUp.provider == .github ? "GitHub" : "Linear"
        let state: String = switch followUp.remoteState {
        case .open: L10n.text("Open")
        case .closed: L10n.text("Closed")
        case .completed: L10n.text("Completed")
        case .canceled: L10n.text("Canceled")
        case .unknown: L10n.text("Unknown")
        }
        return "\(providerName) \(followUp.shortRef) · \(state)"
    }

    private func followUpSymbol(_ followUp: MeetingBrief.ExportedFollowUp) -> String {
        if followUp.isDoneLocally || followUp.remoteState.isRemotelyClosed {
            return PVSymbol.success
        }
        if followUp.isOverdue {
            return PVSymbol.warning
        }
        return "circle.dotted"
    }

    private func followUpTint(_ followUp: MeetingBrief.ExportedFollowUp) -> Color {
        if followUp.isDoneLocally || followUp.remoteState.isRemotelyClosed {
            return PVDesign.green
        }
        if followUp.isOverdue {
            return PVDesign.caution
        }
        return PVDesign.accent
    }

    @ViewBuilder private var openItems: some View {
        if !brief.openItems.isEmpty {
            sectionTitle("Still open")
            ForEach(brief.openItems) { open in
                Label(open.text, systemImage: "circle")
                    .font(.caption)
                    .lineLimit(2)
                    .accessibilityIdentifier("brief-open-\(open.id.uuidString)")
            }
        }
    }

    @ViewBuilder private func source(
        title: String,
        detail: String? = nil,
        overview: String? = nil,
        meetingID: MeetingID,
        identifier: String
    ) -> some View {
        let label = sourceLabel(title: title, detail: detail, overview: overview)
        if let openMeeting {
            Button { openMeeting(meetingID) } label: { label }
                .buttonStyle(.plain)
                .accessibilityIdentifier(identifier)
        } else {
            label.accessibilityIdentifier(identifier)
        }
    }

    private func sourceLabel(
        title: String,
        detail: String?,
        overview: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout.weight(.medium))
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(PVDesign.accent.opacity(0.9))
                    .lineLimit(1)
            }
            if let overview, !overview.isEmpty {
                Text(overview)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.ink3)
    }

    private func reasonText(_ related: MeetingBrief.RelatedMeeting) -> String {
        if !related.matchedTerms.isEmpty {
            return L10n.format(
                "Mentions: %@",
                related.matchedTerms.joined(separator: ", "))
        }
        return related.snippet
    }
}
