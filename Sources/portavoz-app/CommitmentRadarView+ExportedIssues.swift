import ApplicationKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

extension CommitmentRadarView {
    func filtersBar<Menus: View>(menus: Menus) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: 12) {
                menus
                Spacer(minLength: 8)
                checkIssueStatusButton
            }
            VStack(alignment: .leading, spacing: 10) {
                menus
                checkIssueStatusButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .pvCardSurface(cornerRadius: PVDesign.radiusCard)
    }

    var checkIssueStatusButton: some View {
        Button {
            Task { await model.send(.checkIssueStatuses) }
        } label: {
            if model.state.isCheckingIssueStatus {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking status…")
                }
            } else {
                Label("Check issue status", systemImage: PVSymbol.retry)
            }
        }
        .buttonStyle(.pvSecondary)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!model.state.hasExportedIssues || model.state.isCheckingIssueStatus)
        .help("Check open or closed status on GitHub and Linear for exported commitments")
        .accessibilityIdentifier("radar-check-issue-status")
    }

    @ViewBuilder
    var issueStatusFeedbackBanner: some View {
        if model.state.issueStatusRefreshFailed {
            issueStatusBannerContainer(
                text: L10n.text("Couldn’t check issue status. Try again."),
                status: .error)
        } else if let result = model.state.issueStatusResult {
            let banner = issueStatusBannerSummary(result)
            issueStatusBannerContainer(text: banner.text, status: banner.status)
        }
    }

    @ViewBuilder
    func exportedIssuesRow(_ item: CommitmentRadarItem) -> some View {
        if let links = model.state.exportedIssues[item.id], !links.isEmpty {
            HStack(spacing: 8) {
                ForEach(links) { link in
                    exportedIssueBadge(link)
                }
                if item.commitment.status == .confirmed,
                   links.contains(where: \.remoteState.isRemotelyClosed) {
                    Button {
                        Task { await model.send(.complete(item.id)) }
                    } label: {
                        Label("Mark done", systemImage: "checkmark.circle")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.pvSecondary)
                    .disabled(model.state.mutatingCommitmentID != nil)
                    .help("Mark this commitment done locally to match the closed issue")
                    .accessibilityIdentifier(
                        "commitment-radar-sync-complete-\(item.id.rawValue.uuidString)")
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func exportedIssueBadge(_ link: ExportedIssueLink) -> some View {
        let tint = remoteStateTint(link.remoteState)
        return Link(destination: link.issueURL) {
            HStack(spacing: 4) {
                Image(systemName: remoteStateSymbol(link.remoteState))
                    .font(.caption2)
                Text(verbatim: exportedIssueBadgeText(link))
            }
            .foregroundStyle(tint)
            .pvPill(tint.opacity(0.12))
        }
        .buttonStyle(.plain)
        .help("Open issue in browser")
        .accessibilityLabel(exportedIssueBadgeText(link))
        .accessibilityIdentifier(
            "commitment-radar-issue-\(link.id.rawValue.uuidString)")
    }

    private func issueStatusBannerContainer(
        text: String,
        status: PVStatus
    ) -> some View {
        HStack(spacing: 10) {
            PVStatusLabel(text, status: status)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Dismiss") {
                Task { await model.send(.dismissIssueStatusFeedback) }
            }
            .buttonStyle(.pvLink)
            .accessibilityIdentifier("radar-issue-status-dismiss")
        }
        .padding(12)
        .pvCardSurface(cornerRadius: PVDesign.radiusSmall)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("radar-issue-status-banner")
    }

    private func issueStatusBannerSummary(
        _ result: RefreshExportedIssueStatusesResult
    ) -> (text: String, status: PVStatus) {
        if let firstProblem = result.problems.first {
            let problemText = describeIssueStatusProblem(firstProblem)
            if result.checkedCount == 1 {
                let summary = L10n.format("Checked 1 issue. %@", problemText)
                return (summary, .warning)
            }
            if result.checkedCount > 1 {
                let summary = L10n.format(
                    "Checked %d issues. %@",
                    result.checkedCount,
                    problemText)
                return (summary, .warning)
            }
            return (problemText, .warning)
        }
        if result.remotelyClosedCount > 0 {
            let text: String
            if result.checkedCount == 1 {
                text = L10n.text("Checked 1 issue · closed remotely.")
            } else if result.remotelyClosedCount == 1 {
                text = L10n.format(
                    "Checked %d issues · 1 closed remotely.",
                    result.checkedCount)
            } else {
                text = L10n.format(
                    "Checked %d issues · %d closed remotely.",
                    result.checkedCount,
                    result.remotelyClosedCount)
            }
            return (text, .success)
        }
        let text = result.checkedCount == 1
            ? L10n.text("Checked 1 issue · still open.")
            : L10n.format("Checked %d issues · all still open.", result.checkedCount)
        return (text, .success)
    }

    private func describeIssueStatusProblem(
        _ problem: RefreshExportedIssueStatusProblem
    ) -> String {
        switch problem {
        case .missingToken(.github):
            return L10n.text("Add a GitHub token in Settings to check GitHub issues.")
        case .missingToken(.linear):
            return L10n.text("Add a Linear API key to check Linear issues.")
        case .unauthorized(.github):
            return L10n.text("GitHub rejected your token. Update it in Settings.")
        case .unauthorized(.linear):
            return L10n.text("Linear rejected your API key. Update it before checking again.")
        case .rateLimited(.github, _):
            return L10n.text("GitHub rate limit reached. Try again later.")
        case .rateLimited(.linear, _):
            return L10n.text("Linear rate limit reached. Try again later.")
        case .notFound(_, let ref):
            return L10n.format("Issue %@ was not found on the tracker.", ref)
        case .networkFailed(.github):
            return L10n.text("Couldn’t reach GitHub. Check your connection.")
        case .networkFailed(.linear):
            return L10n.text("Couldn’t reach Linear. Check your connection.")
        case .invalidResponse(_, let ref):
            return L10n.format("Unexpected status response for %@.", ref)
        }
    }

    func exportedIssueBadgeText(_ link: ExportedIssueLink) -> String {
        let providerName = link.provider == .github ? "GitHub" : "Linear"
        return Self.formatRemoteIssueBadge(
            providerName: providerName,
            shortRef: link.shortRef,
            state: link.remoteState)
    }

    static func formatRemoteIssueBadge(
        providerName: String,
        shortRef: String,
        state: ExportedIssueRemoteState
    ) -> String {
        switch state {
        case .open:
            L10n.format("%@ %@ · Open", providerName, shortRef)
        case .closed:
            L10n.format("%@ %@ · Closed", providerName, shortRef)
        case .completed:
            L10n.format("%@ %@ · Completed", providerName, shortRef)
        case .canceled:
            L10n.format("%@ %@ · Canceled", providerName, shortRef)
        case .unknown:
            L10n.format("%@ %@ · Unknown", providerName, shortRef)
        }
    }

    private func remoteStateSymbol(_ state: ExportedIssueRemoteState) -> String {
        switch state {
        case .open: "circle.dotted"
        case .closed, .completed: PVSymbol.success
        case .canceled: "slash.circle"
        case .unknown: "questionmark.circle"
        }
    }

    private func remoteStateTint(_ state: ExportedIssueRemoteState) -> Color {
        switch state {
        case .open: PVDesign.accent
        case .closed, .completed: PVDesign.green
        case .canceled, .unknown: PVDesign.ink3
        }
    }
}
