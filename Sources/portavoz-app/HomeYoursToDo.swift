import ApplicationKit
import PortavozCore
import SwiftUI

/// Holds the Mine/Team choice above the page's `ViewThatFits`, which builds the
/// section once per layout and would reset it on resize.
struct HomeOwnerFilterScope<Content: View>: View {
    @ViewBuilder let content: (Binding<HomeYoursToDo.OwnerFilter>) -> Content
    @State private var filter = HomeYoursToDo.OwnerFilter.mine

    var body: some View { content($filter) }
}

/// Open to-dos, each saying who said it, where and when, with its owner and
/// due day. Checking one off is the same durable action as in Radar.
struct HomeYoursToDo: View {
    enum OwnerFilter: String, CaseIterable {
        case mine
        case team
    }

    let items: [LibraryOpenItem]
    let sources: [UUID: OpenItemSource]
    var meetingDates: [MeetingID: Date] = [:]
    /// Colours who said it as the rest of Today does.
    let page: TodayPageCast
    /// The name meetings call you by, so a to-do for you by name stays yours.
    let userName: String?
    let suggestionsToReview: Int
    @Binding var filter: OwnerFilter
    let onToggle: (UUID, Bool) -> Void
    let onOpen: (MeetingID, TimeInterval?) -> Void
    let onOpenRadar: () -> Void
    var onLoadRenameContext: ((TodaySpeakerRenameTarget) async -> TodaySpeakerRenameContext)?
    var onRenameSpeaker: ((TodaySpeakerRenameTarget, String) async -> TodaySpeakerRenameOutcome)?
    var renameStatus: [String: TodaySpeakerRenameStatus] = [:]

    @State private var renamingRowID: UUID?

    private var mineItems: [LibraryOpenItem] {
        Self.filteredItems(items, sources: sources, userName: userName, filter: .mine)
    }

    private var teamItems: [LibraryOpenItem] {
        Self.filteredItems(items, sources: sources, userName: userName, filter: .team)
    }

    private var activeFilter: OwnerFilter {
        Self.activeFilter(filter, hasTeam: !teamItems.isEmpty)
    }

    private var isAttributed: Bool { Self.isAttributed(items, sources: sources) }

    private var visibleItems: ArraySlice<LibraryOpenItem> {
        let split = activeFilter == .mine ? mineItems : teamItems
        return (isAttributed ? split : items).prefix(TodayPickUp.maximumOpenItems)
    }

    /// Owners load after the to-dos and may fail to; until each one is known the
    /// list claims nobody's: one list, no pills.
    nonisolated static func isAttributed(_ items: [LibraryOpenItem], sources: [UUID: OpenItemSource]) -> Bool {
        items.allSatisfy { sources[$0.id] != nil }
    }

    /// Titles more than one listed meeting shares, so their rows need a date.
    nonisolated static func sharedTitles(_ items: some Sequence<LibraryOpenItem>) -> Set<String> {
        let meetings = Dictionary(grouping: items) { MeetingRowTitle.display($0.meetingTitle) }
            .mapValues { Set($0.map(\.meetingID)) }
        return Set(meetings.filter { $0.value.count > 1 }.keys)
    }

    /// Open to-dos neither pill lists.
    nonisolated static func hiddenCount(mine: Int, team: Int) -> Int {
        [mine, team].reduce(0) { $0 + max(0, $1 - TodayPickUp.maximumOpenItems) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeSectionHeader(title: isAttributed ? L10n.text("Yours to do") : L10n.text("Open to-dos")) {
                HStack(spacing: 10) {
                    if isAttributed, !teamItems.isEmpty {
                        ownerFilterControl
                    }
                    if let radarLink = Self.radarLink(
                        suggestions: suggestionsToReview,
                        hidden: isAttributed
                            ? Self.hiddenCount(mine: mineItems.count, team: teamItems.count)
                            : Self.hiddenCount(mine: items.count, team: 0)) {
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
            }
            if visibleItems.isEmpty {
                HomeSectionEmpty(key: Self.emptyKey(listed: items.count))
            }
            ForEach(visibleItems) { open in
                HomeSectionRule()
                row(open)
            }
        }
    }

    private var ownerFilterControl: some View {
        HStack(spacing: 2) {
            filterPill(.mine, label: L10n.text("Mine"), id: "home-todo-filter-mine")
            filterPill(
                .team,
                label: L10n.format("Team · %d", teamItems.count),
                id: "home-todo-filter-team")
        }
        .padding(2)
        .background(PVDesign.line.opacity(0.6), in: Capsule())
    }

    private func filterPill(_ value: OwnerFilter, label: String, id: String) -> some View {
        let selected = activeFilter == value
        return Button {
            filter = value
        } label: {
            Text(verbatim: label)
                .font(.caption2.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? PVDesign.ink : PVDesign.ink3)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(selected ? PVDesign.paper : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    /// The pills leave with the last Team to-do, so Team cannot stay selected.
    nonisolated static func activeFilter(_ selected: OwnerFilter, hasTeam: Bool) -> OwnerFilter {
        hasTeam ? selected : .mine
    }

    /// Mine is only empty when every listed to-do is someone else's. A full read
    /// may leave out older ones, so it cannot say that none is yours.
    nonisolated static func emptyKey(listed: Int) -> LocalizedStringKey {
        if listed == 0 { return "All caught up — nothing open." }
        return listed < TodayPickUp.openItemReadLimit
            ? "All caught up — nothing assigned to you."
            : "The latest to-dos are all for other people."
    }

    /// Splits open to-dos into `Mine` (yours or unowned) and `Team` (another
    /// voice's, or named for someone who never spoke). One whose owner has not
    /// loaded is in neither.
    nonisolated static func filteredItems(
        _ items: [LibraryOpenItem],
        sources: [UUID: OpenItemSource],
        userName: String?,
        filter: OwnerFilter
    ) -> [LibraryOpenItem] {
        items.filter { open in
            guard let source = sources[open.id] else { return false }
            return isForTeam(open.item, source: source, userName: userName) == (filter == .team)
        }
    }

    nonisolated private static func isForTeam(
        _ item: ActionItem, source: OpenItemSource, userName: String?
    ) -> Bool {
        if let owner = source.effectiveOwner { return !owner.isMe }
        guard !source.isConfirmed,
              let hint = item.ownerHint.flatMap(PersonAliasNormalizer.displayName)
        else { return false }
        guard let userName else { return true }
        // "Marta" and "Marta Ruiz" may both be you; a doubt never hides your own to-do.
        return !PersonNameEvidenceMatcher.contains(hint, in: userName)
            && !PersonNameEvidenceMatcher.contains(userName, in: hint)
    }

    /// Only an owner D687 lets a surface name.
    nonisolated static func shownOwner(_ source: OpenItemSource?) -> OpenItemSource.Voice? {
        source?.owner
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
                    if let owner = Self.shownOwner(source) {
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
        let displayTitle = MeetingRowTitle.display(open.meetingTitle)
        let includeDate = Self.sharedTitles(visibleItems).contains(displayTitle)
        return HStack(spacing: 6) {
            if let saidBy = source?.saidBy {
                VoiceDot(tint: page.tint(for: saidBy.speakerID, isMe: saidBy.isMe, in: open.meetingID))
                Text(Self.whoSaid(saidBy, ownerSaidIt: source?.effectiveOwnerSaidIt ?? true))
                    .fontWeight(.semibold)
                    .foregroundStyle(PVDesign.ink2)
            }
            Text(PVFont.timeCoded(
                Self.whereSaid(
                    open,
                    time: source?.time,
                    led: source?.saidBy != nil,
                    meetingDate: meetingDates[open.meetingID],
                    forceDate: includeDate),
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

    nonisolated static func whereSaid(
        _ open: LibraryOpenItem,
        time: TimeInterval?,
        led: Bool,
        meetingDate: Date? = nil,
        forceDate: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        var parts = [MeetingRowTitle.display(open.meetingTitle)]
        if let meetingDate, forceDate || !calendar.isDate(meetingDate, inSameDayAs: now) {
            parts.append(meetingDate.formatted(Meeting.dayStyle))
        }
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
