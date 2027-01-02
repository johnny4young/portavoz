import ApplicationKit
import IntelligenceKit
import PortavozCore
import PortavozDesignKit
import SwiftUI

struct MeetingDetailCalendarLinkValues {
    let state: MeetingDetailCalendarLinkState
    let isPresented: Bool
}

struct MeetingDetailCalendarLinkActions {
    let open: @MainActor () -> Void
    let close: @MainActor () -> Void
    /// Unlinks with nil.
    let link: @MainActor (UpcomingEvent?) -> Void
}

struct MeetingDetailHeaderValues {
    let title: String
    /// Day · time · duration · spoken language.
    let kicker: String
    let titleSuggestion: String?
    let speakers: [Speaker]
    /// Whether anyone who speaks in the transcript shown has no name yet.
    let hasUnnamedVoice: Bool
    let voiceTable: MeetingVoiceTable
    let health: MeetingHealth
    /// Nil without audio.
    let playback: MeetingVoicesPlayback?
    let isSuggestingNames: Bool
    /// Suggested names wait in the margin's People tab.
    let hasNameSuggestions: Bool
    let voiceSuggestions: [MeetingVoiceSuggestion]
    let voiceMerges: MeetingVoiceMergeValues
    let calendarLink: MeetingDetailCalendarLinkValues
}

struct MeetingDetailHeaderActions {
    let renameMeeting: @MainActor () -> Void
    let acceptTitleSuggestion: @MainActor (String) -> Void
    let dismissTitleSuggestion: @MainActor () -> Void
    let renameSpeaker: @MainActor (Speaker) -> Void
    let stepThroughTurns: @MainActor (MeetingVoiceTable.Row) -> Void
    let playTurn: @MainActor (MeetingVoiceTable.Row, TimeInterval) -> Void
    let toggleOnly: @MainActor (MeetingVoiceTable.Row) -> Void
    let suggestNames: @MainActor () -> Void
    let acceptVoiceSuggestion: @MainActor (MeetingVoiceSuggestion) -> Void
    let dismissVoiceSuggestion: @MainActor (String) -> Void
    let voiceMerges: MeetingVoiceMergeActions
    let calendarLink: MeetingDetailCalendarLinkActions
}

/// Meeting identity, facts, and participants.
///
/// The section renders immutable values and emits explicit gestures. It has no
/// meeting model, application service, persistence, or provider dependency.
struct MeetingDetailHeaderSection<Receipt: View>: View {
    let values: MeetingDetailHeaderValues
    let actions: MeetingDetailHeaderActions
    private let receipt: Receipt

    init(
        values: MeetingDetailHeaderValues,
        actions: MeetingDetailHeaderActions,
        @ViewBuilder receipt: () -> Receipt
    ) {
        self.values = values
        self.actions = actions
        self.receipt = receipt()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            kickerRow
            titleRow
            voicesTable
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-header-section")
    }

    private var kickerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            PVCardCaption(text: values.kicker, tint: PVDesign.ink3)
                .lineLimit(1)
                .accessibilityIdentifier("detail-kicker")
            calendarLinkControl
            Spacer(minLength: 8)
            receipt
        }
    }

    @ViewBuilder
    private var calendarLinkControl: some View {
        let link = values.calendarLink.state.link
        if link.canLink || link.eventID != nil {
            Button(action: actions.calendarLink.open) {
                Label(
                    link.eventID == nil ? L10n.text("Link event") : link.title ?? L10n.text("Linked event"),
                    systemImage: PVSymbol.today)
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink2)
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(-1)
            .disabled(values.calendarLink.state.isUpdating)
            .accessibilityIdentifier("detail-calendar-link")
            .popover(
                isPresented: Binding(
                    get: { values.calendarLink.isPresented },
                    set: { if !$0 { actions.calendarLink.close() } }),
                arrowEdge: .bottom
            ) {
                calendarPicker
            }
        }
    }

    private var calendarPicker: some View {
        let state = values.calendarLink.state
        return VStack(alignment: .leading, spacing: 8) {
            if let events = state.nearbyEvents {
                if !events.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                                calendarEventRow(event, isLinked: event.id == state.link.eventID)
                                    .accessibilityIdentifier("detail-calendar-event-\(index)")
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                    // Without its content's height it keeps the popover as short as while loading.
                    .fixedSize(horizontal: false, vertical: true)
                } else if state.link.canLink {
                    Text(L10n.text("No nearby calendar events"))
                        .font(.caption)
                        .foregroundStyle(PVDesign.ink3)
                        .padding(8)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(8)
            }
            if state.link.eventID != nil {
                Divider()
                Button(L10n.text("Unlink event"), role: .destructive) { actions.calendarLink.link(nil) }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("detail-calendar-unlink")
            }
        }
        .padding(10)
        .frame(width: 280)
    }

    private func calendarEventRow(_ event: UpcomingEvent, isLinked: Bool) -> some View {
        Button { actions.calendarLink.link(event) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title)
                        .font(.callout)
                        .foregroundStyle(PVDesign.ink)
                        .lineLimit(1)
                    Text(event.startDate, format: .dateTime.weekday(.abbreviated).hour().minute())
                        .font(.caption2)
                        .foregroundStyle(PVDesign.ink3)
                }
                Spacer(minLength: 8)
                if isLinked {
                    Image(systemName: PVSymbol.success)
                        .font(.caption)
                        .foregroundStyle(PVDesign.accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isLinked ? .isSelected : [])
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(values.title)
                .pvDisplay(.title)
                .contextMenu {
                    Button("Rename…", action: actions.renameMeeting)
                }
                .accessibilityAction(named: L10n.text("Rename…")) { actions.renameMeeting() }
                .accessibilityIdentifier("detail-title")
            if let suggestion = values.titleSuggestion {
                DismissibleSuggestionChip(
                    kind: .ai,
                    text: "“\(suggestion)”?",
                    acceptAccessibilityIdentifier: "detail-title-suggestion",
                    dismissAccessibilityIdentifier: "detail-title-suggestion-dismiss",
                    accept: { actions.acceptTitleSuggestion(suggestion) },
                    dismiss: actions.dismissTitleSuggestion)
            .help(
                "Suggested title from the summary — one click renames, nothing changes on its own")
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var voicesTable: some View {
        if !values.voiceTable.isEmpty {
            MeetingVoicesTable(
                table: values.voiceTable,
                speakers: values.speakers,
                voiceSuggestions: values.voiceSuggestions,
                voiceMerges: values.voiceMerges,
                playback: values.playback,
                health: values.health,
                actions: MeetingVoicesTableActions(
                    stepThroughTurns: actions.stepThroughTurns,
                    playTurn: actions.playTurn,
                    toggleOnly: actions.toggleOnly,
                    rename: actions.renameSpeaker,
                    acceptVoiceSuggestion: actions.acceptVoiceSuggestion,
                    dismissVoiceSuggestion: actions.dismissVoiceSuggestion,
                    voiceMerges: actions.voiceMerges)
            ) {
                if values.hasUnnamedVoice {
                    suggestNamesControl
                }
            }
            .padding(.top, 6)
        }
    }

    @ViewBuilder
    private var suggestNamesControl: some View {
        if values.isSuggestingNames {
            ProgressView().controlSize(.small)
        } else if !values.hasNameSuggestions {
            Button(action: actions.suggestNames) {
                Label("Suggest names", systemImage: PVSymbol.generate)
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(PVDesign.accent)
            .accessibilityIdentifier("detail-suggest-names")
        }
    }
}
