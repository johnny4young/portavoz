import ApplicationKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Open to-dos, each saying who said it, where and when, with its owner and
/// due day. Checking one off is the same durable action as in Radar.
struct HomeYoursToDo: View {
    let items: ArraySlice<LibraryOpenItem>
    let totalOpen: Int
    let sources: [UUID: OpenItemSource]
    /// Colours who said it as the rest of Today does.
    let page: TodayPageCast
    let suggestionsToReview: Int
    let onToggle: (UUID, Bool) -> Void
    let onOpen: (MeetingID, TimeInterval?) -> Void
    let onOpenRadar: () -> Void
    var onLoadRenameContext: ((TodaySpeakerRenameTarget) async -> TodaySpeakerRenameContext)?
    var onRenameSpeaker: ((TodaySpeakerRenameTarget, String) async -> TodaySpeakerRenameOutcome)?
    var renameStatus: [String: TodaySpeakerRenameStatus] = [:]

    @State private var renamingRowID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeSectionHeader(title: L10n.text("Yours to do")) {
                if let radarLink = Self.radarLink(suggestions: suggestionsToReview, hidden: totalOpen - items.count) {
                    Button(action: onOpenRadar) {
                        HStack(spacing: 3) {
                            Text(radarLink)
                            Image(systemName: "chevron.right").imageScale(.small)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PVDesign.green)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Review what Portavoz suggested in Radar")
                    .accessibilityIdentifier("home-radar-link")
                }
            }
            if items.isEmpty { HomeSectionEmpty(key: "All caught up — nothing open.") }
            ForEach(items) { open in
                HomeSectionRule()
                row(open)
            }
        }
    }

    /// Suggestions waiting lead; otherwise the to-dos that did not fit.
    nonisolated static func radarLink(suggestions: Int, hidden: Int) -> String? {
        if suggestions == 1 { return L10n.text("1 suggestion to review in Radar") }
        if suggestions > 1 { return L10n.format("%d suggestions to review in Radar", suggestions) }
        return hidden > 0 ? L10n.format("%d more in Radar", hidden) : nil
    }

    private func row(_ open: LibraryOpenItem) -> some View {
        let source = sources[open.id]
        return HStack(alignment: .firstTextBaseline, spacing: 11) {
            Toggle(isOn: Binding(get: { open.item.isDone }, set: { onToggle(open.id, $0) })) { EmptyView() }
                .toggleStyle(.pvCheckbox)
                .labelsHidden()
                .accessibilityLabel(Text(open.item.text))
                .accessibilityIdentifier("home-todo-toggle-\(open.id.uuidString)")
            Button {
                onOpen(open.meetingID, source?.time)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: PVDesign.space2) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(open.item.text)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(PVDesign.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        provenance(open, source: source)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let owner = source?.owner {
                        HomeChip(text: Self.ownerChip(owner, due: source?.dueAt), isYou: owner.isMe)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Open the meeting this to-do came from")
            .accessibilityIdentifier("home-todo-\(open.id.uuidString)")

            renameButton(for: open, source: source)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func renameButton(
        for open: LibraryOpenItem,
        source: OpenItemSource?
    ) -> some View {
        if let unnamed = Self.unnamedSpeaker(in: source),
           let speakerID = unnamed.speakerID,
           let onRenameSpeaker {
            let target = TodaySpeakerRenameTarget(
                meetingID: open.meetingID,
                meetingTitle: open.meetingTitle,
                speakerID: speakerID,
                label: unnamed.label)
            Button {
                renamingRowID = open.id
            } label: {
                Text(L10n.format("Name %@", unnamed.label))
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.pvSecondary)
            .controlSize(.small)
            .accessibilityIdentifier("home-speaker-rename-\(open.id.uuidString)")
            .popover(
                isPresented: Binding(
                    get: { renamingRowID == open.id },
                    set: { if !$0, renamingRowID == open.id { renamingRowID = nil } }),
                arrowEdge: .trailing
            ) {
                TodaySpeakerRenamePopover(
                    target: target,
                    status: renameStatus[target.id],
                    onLoadContext: {
                        await onLoadRenameContext?(target) ?? .empty
                    },
                    onSave: { newName in
                        await onRenameSpeaker(target, newName)
                    },
                    onDismiss: { renamingRowID = nil })
                    .pvPopoverSurface()
            }
        }
    }

    /// Returns the first unnamed remote voice (e.g. `S1`) attached to a to-do,
    /// preferring who said it and falling back to its owner.
    nonisolated static func unnamedSpeaker(in source: OpenItemSource?) -> OpenItemSource.Voice? {
        for voice in [source?.saidBy, source?.owner].compactMap({ $0 }) {
            guard !voice.isMe, voice.speakerID != nil else { continue }
            let trimmed = voice.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                return voice
            }
        }
        return nil
    }

    /// "● You said it · Sprint Demo · 02:18"; the title alone when nobody is known.
    private func provenance(_ open: LibraryOpenItem, source: OpenItemSource?) -> some View {
        HStack(spacing: 6) {
            if let saidBy = source?.saidBy {
                VoiceDot(tint: page.tint(for: saidBy.speakerID, isMe: saidBy.isMe, in: open.meetingID))
                Text(Self.whoSaid(saidBy, ownerSaidIt: source?.ownerSaidIt ?? true))
                    .fontWeight(.semibold)
                    .foregroundStyle(PVDesign.ink2)
            }
            Text(PVFont.timeCoded(
                Self.whereSaid(open, time: source?.time, led: source?.saidBy != nil),
                time: source?.time.map(Self.clock)))
        }
        .font(.caption)
        .foregroundStyle(PVDesign.ink3)
        .lineLimit(1)
    }

    nonisolated static func name(_ voice: OpenItemSource.Voice) -> String {
        VoiceName.of(isMe: voice.isMe, name: voice.displayName, label: voice.label)
    }

    nonisolated static func whoSaid(_ voice: OpenItemSource.Voice, ownerSaidIt: Bool) -> String {
        switch (voice.isMe, ownerSaidIt) {
        case (true, true): L10n.text("You said it")
        case (true, false): L10n.text("You asked")
        case (false, true): L10n.format("%@ said it", name(voice))
        case (false, false): L10n.format("%@ asked", name(voice))
        }
    }

    nonisolated static func whereSaid(_ open: LibraryOpenItem, time: TimeInterval?, led: Bool) -> String {
        var parts = [MeetingRowTitle.display(open.meetingTitle)]
        if let time { parts.append(clock(time)) }
        return (led ? "· " : "") + parts.joined(separator: " · ")
    }

    nonisolated static func clock(_ time: TimeInterval) -> String {
        ClockFormat.mmss(time, locale: AppLanguage.current.locale)
    }

    /// "You · Fri"; the owner alone without a confirmed due day. A past due
    /// day names its date, so it never reads as the coming weekday.
    nonisolated static func ownerChip(
        _ owner: OpenItemSource.Voice, due: Date?, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        guard let due else { return name(owner) }
        return "\(name(owner)) · \(dueDay(due, now: now, calendar: calendar))"
    }

    /// The coming weekday, or the date once it has passed.
    nonisolated static func dueDay(_ due: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.startOfDay(for: due) < calendar.startOfDay(for: now)
            ? due.formatted(Meeting.dayStyle)
            : Meeting.shortDay(due, now: now, calendar: calendar)
    }
}
