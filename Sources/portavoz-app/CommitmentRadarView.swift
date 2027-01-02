import PortavozCore
import PortavozDesignKit
import SwiftUI

/// One global review destination with two explicitly separated truth stages.
/// Generated candidates never inherit confirmed Radar semantics.
struct CommitmentRadarView: View {
    let model: CommitmentRadarModel
    let reminders: CommitmentReminderModel
    let reminderDrafts: ReminderDraftModel
    let focus: CommitmentRadarRouteFocus?
    var suggestionsToReview = 0
    let onClearFocus: () -> Void
    let onOpenCommitment: (CommitmentID) -> Void
    let onOpenMeeting: (MeetingID, TimeInterval?) -> Void

    @State private var expandedItems: Set<CommitmentID> = []
    @State private var appliedInitialRouteFocus = false
    @State private var rescheduleItem: CommitmentRadarItem?

    private var state: CommitmentRadarModel.State { model.state }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if state.mode == .confirmed {
                    appEntityFocusBanner
                    filters
                    issueStatusFeedbackBanner
                    confirmedContent
                } else if state.mode == .review {
                    if showsDueBoard {
                        CommitmentDueBoardView(board: state.dueBoard, open: openDueChip)
                            .padding(.bottom, 8)
                    }
                    CommitmentReviewQueueView(
                        model: model,
                        onOpenMeeting: onOpenMeeting)
                } else {
                    CommitmentFieldQualityView(model: model)
                }
            }
            .padding(24)
            .frame(maxWidth: 980, alignment: .leading)
            // The scroll view spans the detail, so it scrolls and fades edge to edge.
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("commitment-radar")
        // The window keeps its title for the Window menu; the toolbar draws it.
        .navigationTitle("Radar")
        .toolbar(removing: .title)
        .toolbar { toolbar }
        .task(id: focus) {
            // The route-owned model outlives this conditional view. Refresh an
            // unchanged focus when Radar is mounted again, but do not start a
            // duplicate read when a same-view clear/filter action already
            // applied the new focus before updating the parent route.
            let refreshesRemountedRoute = !appliedInitialRouteFocus
                && model.state.phase != .idle
                && model.state.routeFocus == focus
            appliedInitialRouteFocus = true
            if refreshesRemountedRoute {
                await model.send(.load)
            } else {
                await model.send(.routeFocusChanged(focus))
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                await model.send(.dayChanged)
            }
        }
        .task(id: reminderDraftLoadIdentity) {
            await reminderDrafts.load(commitments: reminderDraftCommitments)
        }
        .sheet(item: $rescheduleItem) { item in
            CommitmentRadarDueDateSheet(
                item: item,
                cancel: { rescheduleItem = nil },
                save: { dueAt in
                    await model.send(.reschedule(item.id, dueAt))
                    rescheduleItem = nil
                })
                .pvSheetSurface()
        }
        .alert(
            "Couldn’t complete",
            isPresented: mutationFailureBinding
        ) {
            Button("OK") {
                Task { await model.send(.dismissMutationFailure) }
            }
            .accessibilityIdentifier("commitment-radar-mutation-error-dismiss")
        }
        .alert(
            "Couldn’t update review",
            isPresented: reviewMutationFailureBinding
        ) {
            Button("OK") {
                Task { await model.send(.dismissReviewMutationFailure) }
            }
            .accessibilityIdentifier("commitment-review-mutation-error-dismiss")
        } message: {
            Text("The suggestion is still safe on this Mac. Try again.")
        }
        .alert(
            "Couldn’t update reminder suggestion",
            isPresented: reminderDraftFailureBinding
        ) {
            Button("OK") { reminderDrafts.clearSurfaceFailure() }
                .accessibilityIdentifier(
                    "commitment-radar-reminder-dismiss-error")
        } message: {
            Text(reminderDrafts.state.surfaceFailure ?? "")
        }
        .sheet(isPresented: reminderDraftSheetBinding) {
            ReminderDraftSheet(model: reminderDrafts)
                .pvSheetSurface()
        }
    }
}

private extension CommitmentRadarView {
    @ViewBuilder
    var appEntityFocusBanner: some View {
        if state.routeFocus != nil {
            CommitmentRadarAppEntityFocusBanner(
                focus: state.routeFocus,
                page: state.page,
                clear: {
                    Task {
                        await model.send(.clearRouteFocus)
                        onClearFocus()
                    }
                })
        }
    }

    var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Commitments")
                    .pvDisplay(.title)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("commitment-radar-title")
                if let headerDescription {
                    Text(headerDescription)
                        .foregroundStyle(.ink3)
                }
            }
            Spacer()
            if state.mode == .confirmed {
                CommitmentReminderStatusCard(model: reminders)
            }
        }
    }

    var showsDueBoard: Bool { state.mode == .review && !state.dueBoard.isEmpty }

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        PVLeadingTrailingToolbar {
            ToolbarTitle("Radar")
        } trailing: {
            modePicker
        }
    }

    var modePicker: some View {
        PVSegmentedControl(
            segments: [
                PVSegment(
                    value: CommitmentRadarModel.Mode.confirmed,
                    title: confirmedTabTitle,
                    accessibilityIdentifier: "commitment-radar-mode-confirmed"),
                PVSegment(
                    value: CommitmentRadarModel.Mode.review,
                    title: reviewTabTitle,
                    accessibilityIdentifier: "commitment-radar-mode-review"),
                PVSegment(
                    value: CommitmentRadarModel.Mode.quality,
                    title: L10n.text("Quality"),
                    accessibilityIdentifier: "commitment-radar-mode-quality")
            ],
            selection: modeBinding)
        .fixedSize()
        .padding(.trailing, HomeToolbarLayout.trailingInset)
        .accessibilityLabel(L10n.text("Commitment view"))
        .accessibilityIdentifier("commitment-radar-mode")
    }

    func openDueChip(_ target: CommitmentDueBoard.Target) {
        switch target {
        case .commitment(let id): onOpenCommitment(id)
        case .meeting(let id, let time): onOpenMeeting(id, time)
        }
    }

    private var confirmedTabTitle: String {
        let unfiltered = state.owner == .all && state.due == .all
            && state.activity == .all && state.routeFocus == nil
        if unfiltered, let count = state.page?.totalCount, count > 0 {
            return L10n.format("Confirmed · %d", count)
        }
        return L10n.text("Confirmed")
    }

    private var reviewTabTitle: String {
        let count = state.reviewPage?.totalCount ?? suggestionsToReview
        if count > 0 {
            return L10n.format("To review · %d", count)
        }
        return L10n.text("To review")
    }

    var filters: some View {
        filtersBar(menus: HStack(spacing: 12) {
            ownerMenu
            dueMenu
            activityMenu
            groupingMenu
        })
    }

    var ownerMenu: some View {
        filterMenu(
            title: "Owner",
            value: ownerSelectionTitle,
            identifier: "commitment-radar-owner-filter"
        ) {
            filterButton("All", identifier: "commitment-radar-owner-all") {
                select(.ownerChanged(.all))
            }
            filterButton("Mine", identifier: "commitment-radar-owner-mine") {
                select(.ownerChanged(.mine))
            }
            filterButton("Others", identifier: "commitment-radar-owner-others") {
                select(.ownerChanged(.others))
            }
            filterButton("Unassigned", identifier: "commitment-radar-owner-unassigned") {
                select(.ownerChanged(.unassigned))
            }
        }
    }

    var dueMenu: some View {
        filterMenu(
            title: "Due date",
            value: dueSelectionTitle,
            identifier: "commitment-radar-due-filter"
        ) {
            filterButton("Any date", identifier: "commitment-radar-due-all") {
                select(.dueChanged(.all))
            }
            filterButton("Due soon", identifier: "commitment-radar-due-soon") {
                select(.dueChanged(.dueSoon))
            }
            filterButton("Overdue", identifier: "commitment-radar-due-overdue") {
                select(.dueChanged(.overdue))
            }
            filterButton("No date", identifier: "commitment-radar-due-none") {
                select(.dueChanged(.noDate))
            }
        }
    }

    var activityMenu: some View {
        filterMenu(
            title: "Activity",
            value: activitySelectionTitle,
            identifier: "commitment-radar-activity-filter"
        ) {
            filterButton("Any activity", identifier: "commitment-radar-activity-all") {
                select(.activityChanged(.all))
            }
            filterButton("New", identifier: "commitment-radar-activity-new") {
                select(.activityChanged(.new))
            }
            filterButton("Unchanged", identifier: "commitment-radar-activity-unchanged") {
                select(.activityChanged(.unchanged))
            }
            filterButton("Completed", identifier: "commitment-radar-activity-completed") {
                select(.activityChanged(.completed))
            }
            filterButton("Reopened", identifier: "commitment-radar-activity-reopened") {
                select(.activityChanged(.reopened))
            }
        }
    }

    var groupingMenu: some View {
        filterMenu(
            title: "Group by",
            value: groupingTitle,
            identifier: "commitment-radar-grouping"
        ) {
            filterButton("Owner", identifier: "commitment-radar-group-owner") {
                groupingBinding.wrappedValue = .owner
            }
            filterButton("Source meeting", identifier: "commitment-radar-group-meeting") {
                groupingBinding.wrappedValue = .meeting
            }
        }
    }

    func filterMenu<Content: View>(
        title: LocalizedStringKey,
        value: String,
        identifier: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.ink3)
            Menu(content: content) {
                Text(value)
                    .lineLimit(1)
                    .frame(minWidth: 88, alignment: .leading)
            }
            .accessibilityIdentifier(identifier)
        }
    }

    func filterButton(
        _ title: LocalizedStringKey,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .accessibilityIdentifier(identifier)
    }

    @ViewBuilder var confirmedContent: some View {
        switch state.phase {
        case .idle, .loading:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Loading confirmed commitments…")
                    .foregroundStyle(.ink3)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
        case .failed:
            ContentUnavailableView {
                Label("Couldn’t load commitments", systemImage: PVSymbol.warning)
            } description: {
                Text("Your confirmed commitments are still safe on this Mac.")
            } actions: {
                Button("Try again") {
                    Task { await model.send(.load) }
                }
                .accessibilityIdentifier("commitment-radar-retry")
            }
        case .empty:
            ContentUnavailableView {
                Label("No confirmed commitments", systemImage: PVSymbol.radar)
            } description: {
                Text(emptyDescription)
            }
            .accessibilityIdentifier("commitment-radar-empty")
        case .loaded:
            if let page = state.page {
                radarPage(page)
            }
        }
    }

    func radarPage(_ page: CommitmentRadarPage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Spacer()
                if page.hasMore {
                    Text(L10n.format(
                        "%d more not shown — refine the filters to see them.",
                        page.totalCount - page.items.count))
                        .font(.caption)
                        .foregroundStyle(.ink3)
                }
            }

            ForEach(groups(for: page.items)) { group in
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: group.title)
                        .pvDisplay(.section)
                    ForEach(group.items) { item in
                        itemCard(item)
                    }
                }
            }
        }
    }

    func itemCard(_ item: CommitmentRadarItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: item.commitment.title)
                    .font(.title3.weight(.semibold))
                Spacer()
                activityBadge(item.activity)
            }

            HStack(spacing: 14) {
                Label(ownerName(item), systemImage: "person.crop.circle")
                Label(
                    dueLabel(item.commitment.dueAt),
                    systemImage: PVSymbol.today)
                    .accessibilityIdentifier(
                        "commitment-radar-due-value-\(item.id.rawValue.uuidString)-"
                            + (item.commitment.dueAt == nil ? "none" : "scheduled"))
            }
            .font(.caption)
            .foregroundStyle(.ink3)

            HStack(spacing: 8) {
                firstSourceLink(item)
                Spacer()
                Text(item.sourceCount == 1
                    ? L10n.text("1 source") : L10n.format("%d sources", item.sourceCount))
                Text("·")
                Text(item.historyCount == 1
                    ? L10n.text("1 change") : L10n.format("%d changes", item.historyCount))
            }
            .font(.caption)

            exportedIssuesRow(item)

            radarActions(item)

            Button {
                expansionBinding(item.id).wrappedValue.toggle()
            } label: {
                Label("Sources and history", systemImage: PVSymbol.history)
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.pvLink)
            .accessibilityIdentifier(
                "commitment-radar-details-\(item.id.rawValue.uuidString)")
            .popover(isPresented: expansionBinding(item.id), arrowEdge: .bottom) {
                ScrollView {
                    commitmentDetails(item)
                        .padding(16)
                }
                .frame(width: 560)
                .frame(maxHeight: 420)
                .pvPopoverSurface()
            }
        }
        .padding(16)
        .pvCardSurface(cornerRadius: PVDesign.radiusCard)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(
            "commitment-radar-item-\(item.id.rawValue.uuidString)")
    }

    @ViewBuilder func radarActions(_ item: CommitmentRadarItem) -> some View {
        HStack(spacing: 8) {
            Spacer()
            reminderDraftAction(item)
            switch item.commitment.status {
            case .confirmed:
                Button("Due date") {
                    rescheduleItem = item
                }
                .buttonStyle(.pvSecondary)
                .accessibilityIdentifier(
                    "commitment-radar-due-\(item.id.rawValue.uuidString)")
                Button("Done") {
                    Task { await model.send(.complete(item.id)) }
                }
                .buttonStyle(.pvPrimary)
                .accessibilityIdentifier(
                    "commitment-radar-complete-\(item.id.rawValue.uuidString)")
            case .done:
                Button("Restore") {
                    Task { await model.send(.reopen(item.id)) }
                }
                .buttonStyle(.pvSecondary)
                .accessibilityIdentifier(
                    "commitment-radar-reopen-\(item.id.rawValue.uuidString)")
            case .dismissed:
                EmptyView()
            }
        }
        .disabled(state.mutatingCommitmentID != nil)
    }

    @ViewBuilder func firstSourceLink(_ item: CommitmentRadarItem) -> some View {
        if let source = item.sources.first,
           let meetingID = source.meetingID,
           source.isMeetingAvailable {
            Button {
                onOpenMeeting(meetingID, nil)
            } label: {
                Label(
                    source.meetingTitle ?? L10n.text("Source meeting"),
                    systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.pvLink)
            .accessibilityIdentifier(
                "commitment-radar-source-\(source.id.rawValue.uuidString)")
        } else {
            Label("Source unavailable", systemImage: PVSymbol.warning)
                .foregroundStyle(.ink3)
        }
    }

    func commitmentDetails(_ item: CommitmentRadarItem) -> some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Sources", systemImage: "doc.text.magnifyingglass")
                    .font(.subheadline.bold())
                ForEach(item.sources) { source in
                    sourceRow(source)
                }
                if item.hasMoreSources {
                    Text(L10n.format(
                        "%d more sources not shown",
                        item.sourceCount - item.sources.count))
                        .font(.caption)
                        .foregroundStyle(.ink3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                Label("History", systemImage: PVSymbol.history)
                    .font(.subheadline.bold())
                ForEach(item.history) { event in
                    historyRow(event)
                }
                if item.hasMoreHistory {
                    Text(L10n.format(
                        "%d earlier changes not shown",
                        item.historyCount - item.history.count))
                        .font(.caption)
                        .foregroundStyle(.ink3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func sourceRow(_ source: CommitmentRadarSource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let meetingID = source.meetingID, source.isMeetingAvailable {
                Button(source.meetingTitle ?? L10n.text("Source meeting")) {
                    onOpenMeeting(meetingID, nil)
                }
                .buttonStyle(.pvLink)
                .accessibilityIdentifier("commitment-radar-detail-source-\(source.id.rawValue.uuidString)")
            } else {
                Text("Source unavailable")
            }
            Text(L10n.format("First seen %@", shortDate(source.firstSeenAt)))
                .font(.caption2)
                .foregroundStyle(.ink3)
        }
    }

    func historyRow(_ event: CommitmentRadarHistoryEvent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(historyLabel(event.kind))
                .font(.caption.weight(.medium))
            HStack(spacing: 5) {
                Text(verbatim: shortDate(event.occurredAt))
                if let meetingID = event.sourceMeetingID,
                   event.isSourceMeetingAvailable {
                    Text("·")
                    Button(event.sourceMeetingTitle ?? L10n.text("Source meeting")) {
                        onOpenMeeting(meetingID, nil)
                    }
                    .buttonStyle(.pvLink)
                    .accessibilityIdentifier("commitment-radar-history-\(event.id.rawValue.uuidString)")
                }
            }
            .font(.caption2)
            .foregroundStyle(.ink3)
        }
    }

    func activityBadge(_ activity: CommitmentRadarActivity) -> some View {
        let tint = activity.tone.tint
        return Text(activityLabel(activity))
            .foregroundStyle(tint)
            .pvPill(tint.opacity(0.12))
    }
}

private extension CommitmentRadarView {
    /// To review names itself in its section heading.
    var headerDescription: LocalizedStringKey? {
        switch state.mode {
        case .confirmed:
            "Confirmed work, with its source and history."
        case .review:
            nil
        case .quality:
            "Private signals from the suggestions you reviewed."
        }
    }

    var modeBinding: Binding<CommitmentRadarModel.Mode> {
        Binding(
            get: { state.mode },
            set: { mode in
                Task {
                    await model.send(.modeChanged(mode))
                    onClearFocus()
                }
            })
    }

    var ownerSelectionTitle: String {
        switch state.owner {
        case .all: L10n.text("All")
        case .mine: L10n.text("Mine")
        case .others: L10n.text("Others")
        case .unassigned: L10n.text("Unassigned")
        }
    }

    var dueSelectionTitle: String {
        switch state.due {
        case .all: L10n.text("Any date")
        case .dueSoon: L10n.text("Due soon")
        case .overdue: L10n.text("Overdue")
        case .noDate: L10n.text("No date")
        }
    }

    var activitySelectionTitle: String {
        switch state.activity {
        case .all: L10n.text("Any activity")
        case .new: L10n.text("New")
        case .unchanged: L10n.text("Unchanged")
        case .completed: L10n.text("Completed")
        case .reopened: L10n.text("Reopened")
        }
    }

    var groupingTitle: String {
        switch state.grouping {
        case .owner: L10n.text("Owner")
        case .meeting: L10n.text("Source meeting")
        }
    }

    /// Filter menus only ever write a selection; routing the action through
    /// the model and clearing the route focus is the whole job.
    func select(_ action: CommitmentRadarModel.Action) {
        Task {
            await model.send(action)
            onClearFocus()
        }
    }

    var groupingBinding: Binding<CommitmentRadarModel.Grouping> {
        Binding(
            get: { state.grouping },
            set: { grouping in Task { await model.send(.groupingChanged(grouping)) } })
    }

    var emptyDescription: String {
        let hasFilter = state.owner != .all
            || state.due != .all
            || state.activity != .all
        return hasFilter
            ? L10n.text("No commitments match these filters.")
            : L10n.text("Confirm a suggestion in To review to track it here.")
    }

    func expansionBinding(_ id: CommitmentID) -> Binding<Bool> {
        Binding(
            get: { expandedItems.contains(id) },
            set: { expanded in
                if expanded {
                    expandedItems.insert(id)
                } else {
                    expandedItems.remove(id)
                }
            })
    }

    func groups(
        for items: [CommitmentRadarItem]
    ) -> [CommitmentRadarGroup] {
        var groups: [CommitmentRadarGroup] = []
        var indexes: [String: Int] = [:]
        for item in items {
            let identity = groupIdentity(item)
            if let index = indexes[identity.key] {
                groups[index].items.append(item)
            } else {
                indexes[identity.key] = groups.count
                groups.append(CommitmentRadarGroup(
                    id: identity.key,
                    title: identity.title,
                    items: [item]))
            }
        }
        return groups
    }

    func groupIdentity(
        _ item: CommitmentRadarItem
    ) -> (key: String, title: String) {
        switch state.grouping {
        case .owner:
            switch item.commitment.assignee {
            case .me:
                ("owner-me", L10n.text("Me"))
            case .unassigned:
                ("owner-unassigned", L10n.text("Unassigned"))
            case .person(let id):
                ("owner-\(id.rawValue.uuidString)", ownerName(item))
            }
        case .meeting:
            if let source = item.sources.first,
               let meetingID = source.meetingID {
                (
                    "meeting-\(meetingID.rawValue.uuidString)",
                    source.meetingTitle ?? L10n.text("Source meeting")
                )
            } else {
                ("meeting-unavailable", L10n.text("Source unavailable"))
            }
        }
    }

    var mutationFailureBinding: Binding<Bool> {
        Binding(
            get: { state.mutationFailed },
            set: { visible in
                if !visible {
                    Task { await model.send(.dismissMutationFailure) }
                }
            })
    }

    var reviewMutationFailureBinding: Binding<Bool> {
        Binding(
            get: { state.reviewMutationFailed },
            set: { visible in
                if !visible {
                    Task { await model.send(.dismissReviewMutationFailure) }
                }
            })
    }
}

private struct CommitmentRadarGroup: Identifiable {
    let id: String
    let title: String
    var items: [CommitmentRadarItem]
}
