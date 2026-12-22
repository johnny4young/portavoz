import ApplicationKit
import IntelligenceKit
import PortavozCore
import SwiftUI

struct MeetingDetailCalendarLinkValues {
    let linkedEventID: String?
    let linkedEventTitle: String?
    let canLink: Bool
    let nearbyEvents: [UpcomingEvent]
    let isLoading: Bool
    let isUpdating: Bool
    let isPresented: Bool
}

struct MeetingDetailCalendarLinkActions {
    let setPresented: @MainActor (Bool) -> Void
    let requestPicker: @MainActor () -> Void
    let select: @MainActor (UpcomingEvent) -> Void
    let unlink: @MainActor () -> Void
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
        if values.calendarLink.linkedEventID != nil || values.calendarLink.canLink {
            calendarLinkButton
                .disabled(values.calendarLink.isUpdating)
                .popover(
                    isPresented: Binding(
                        get: { values.calendarLink.isPresented },
                        set: { actions.calendarLink.setPresented($0) }),
                    arrowEdge: .bottom
                ) {
                    calendarPickerPopover
                }
        }
    }

    @ViewBuilder
    private var calendarLinkButton: some View {
        if values.calendarLink.linkedEventID != nil {
            Button {
                actions.calendarLink.setPresented(true)
                actions.calendarLink.requestPicker()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: PVSymbol.today)
                    Text(values.calendarLink.linkedEventTitle ?? L10n.text("Linked event"))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.caption)
                .foregroundStyle(PVDesign.ink2)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .overlay { Capsule().strokeBorder(PVDesign.line2, lineWidth: 1) }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .layoutPriority(-1)
            .accessibilityIdentifier("detail-calendar-menu")
        } else {
            Button {
                actions.calendarLink.setPresented(true)
                actions.calendarLink.requestPicker()
            } label: {
                Label(L10n.text("Link event"), systemImage: PVSymbol.today)
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink2)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail-calendar-link")
        }
    }

    private var nearbyEventsSpanMultipleDays: Bool {
        let days = Set(values.calendarLink.nearbyEvents.map { Calendar.current.startOfDay(for: $0.startDate) })
        return days.count > 1
    }

    private var calendarPickerPopover: some View {
        let includeWeekday = nearbyEventsSpanMultipleDays
        return VStack(alignment: .leading, spacing: 8) {
            if values.calendarLink.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else if values.calendarLink.nearbyEvents.isEmpty {
                Text(L10n.text("No nearby calendar events"))
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink3)
                    .padding(.vertical, 4)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(
                            Array(values.calendarLink.nearbyEvents.enumerated()),
                            id: \.element.id
                        ) { index, event in
                            Button {
                                actions.calendarLink.setPresented(false)
                                actions.calendarLink.select(event)
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(event.title)
                                            .font(.callout)
                                            .foregroundStyle(PVDesign.ink)
                                            .lineLimit(1)
                                        if includeWeekday {
                                            Text(
                                                event.startDate,
                                                format: .dateTime.weekday(.abbreviated).hour().minute()
                                            )
                                                .font(.caption2)
                                                .foregroundStyle(PVDesign.ink3)
                                        } else {
                                            Text(event.startDate, format: .dateTime.hour().minute())
                                                .font(.caption2)
                                                .foregroundStyle(PVDesign.ink3)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    if values.calendarLink.linkedEventID == event.id {
                                        Image(systemName: PVSymbol.success)
                                            .font(.caption)
                                            .foregroundStyle(PVDesign.accent)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("detail-calendar-event-\(index)")
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
            if values.calendarLink.linkedEventID != nil {
                Divider()
                Button(role: .destructive) {
                    actions.calendarLink.setPresented(false)
                    actions.calendarLink.unlink()
                } label: {
                    Text(L10n.text("Unlink event"))
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("detail-calendar-unlink")
            }
        }
        .padding(10)
        .frame(minWidth: 240, maxWidth: 300)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-calendar-picker")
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
