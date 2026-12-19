import ApplicationKit
import Foundation
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Review-first editor for creating one Linear issue from a pending action item.
/// Team entry and immutable request review stay separate; only confirmation can
/// authorize remote egress.
struct LinearIssueSkillSheet: View {
    let target: MeetingDetailFlowState.LinearIssueTarget
    let hasToken: @MainActor () async -> Bool
    let saveToken: @MainActor (String) async throws -> Void
    let prepare:
        @MainActor (String) async -> MeetingDetailFlowState.LinearIssueDraftResult
    let confirm:
        @MainActor (LinearIssueDraft, UUID, Date)
            async -> MeetingDetailFlowState.LinearIssueConfirmationResult
    let copyText: @MainActor (String) -> Void
    let openURL: @MainActor (URL) -> Void
    let dismiss: @MainActor () -> Void

    @State private var teamID = ""
    @State private var apiKey = ""
    @State private var tokenConfigured: Bool?
    @State private var editingAPIKey = false
    @State private var draft: LinearIssueDraft?
    @State private var proposalID: UUID?
    @State private var proposedAt: Date?
    @State private var isPreparing = false
    @State private var isConfirming = false
    @State private var failure: String?
    @State private var completion:
        MeetingDetailFlowState.LinearIssueConfirmationResult?

    private var needsAPIKeyEntry: Bool {
        tokenConfigured == false || editingAPIKey
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let completion {
                completionView(completion)
            } else if let draft {
                review(draft)
            } else {
                destination
            }
        }
        .padding(20)
        .frame(width: 560)
        .interactiveDismissDisabled(isPreparing || isConfirming)
        .task {
            tokenConfigured = await hasToken()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("linear-issue-sheet")
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Create one Linear issue", systemImage: "square.stack.3d.up")
                .font(.headline)
            Text(target.actionItemText)
                .font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("linear-issue-action-item")
            VStack(alignment: .leading, spacing: 6) {
                Text("Linear team ID").font(.caption.weight(.semibold))
                TextField("team-id", text: $teamID)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("linear-issue-team")
            }
            apiKeySection
            failureView
            HStack {
                Spacer()
                Button(L10n.text("Cancel"), action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isPreparing)
                    .accessibilityIdentifier("linear-issue-cancel")
                Button {
                    prepareDraft()
                } label: {
                    if isPreparing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Review issue")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.pvPrimary)
                .disabled(
                    isPreparing
                        || tokenConfigured == nil
                        || teamID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || (needsAPIKeyEntry && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                )
                .accessibilityIdentifier("linear-issue-review")
            }
        }
    }

    @ViewBuilder
    private var apiKeySection: some View {
        if needsAPIKeyEntry {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Linear API key").font(.caption.weight(.semibold))
                    Spacer()
                    if tokenConfigured == true {
                        Button("Keep saved key") {
                            editingAPIKey = false
                            apiKey = ""
                        }
                        .buttonStyle(.pvSecondary)
                        .controlSize(.small)
                        .accessibilityIdentifier("linear-issue-keep-key")
                    }
                }
                SecureField(text: $apiKey, prompt: Text(verbatim: "lin_api_…")) {
                    Text("Linear API key")
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("linear-issue-api-key")
                Text("Stored in your macOS Keychain. Never included in backups or logs.")
                    .font(.caption)
                    .foregroundStyle(.ink3)
            }
        } else if tokenConfigured == true {
            HStack {
                Label("Linear API key saved in Keychain", systemImage: PVSymbol.privacy)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                Spacer()
                Button("Change API key") {
                    editingAPIKey = true
                }
                .buttonStyle(.pvSecondary)
                .controlSize(.small)
                .accessibilityIdentifier("linear-issue-change-key")
            }
        }
    }

    private func review(_ draft: LinearIssueDraft) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            reviewHeader(draft)
            reviewMaterial(draft)
            citationSummary(draft.citations)
            Label(
                "Confirming sends this title, description, and cited excerpts to Linear and creates one issue.",
                systemImage: PVSymbol.privacy)
                .font(.caption)
                .foregroundStyle(PVDesign.caution)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("linear-issue-boundary")
            failureView
            reviewActions(draft)
        }
    }

    private func reviewHeader(_ draft: LinearIssueDraft) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Review the exact Linear issue", systemImage: "doc.text.magnifyingglass")
                .font(.headline)
            HStack(spacing: 6) {
                Text(draft.teamID.rawValue)
                Text("·")
                Text(LinearIssueDraft.destinationHost)
            }
            .font(.caption.monospaced())
            .foregroundStyle(.ink3)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("linear-issue-preview-team")
        }
    }

    private func reviewMaterial(_ draft: LinearIssueDraft) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Title").font(.caption.weight(.semibold))
            Text(draft.title)
                .font(.callout.weight(.semibold))
                .textSelection(.enabled)
                .accessibilityIdentifier("linear-issue-preview-title")
            Text("Description").font(.caption.weight(.semibold))
            ScrollView {
                Text(draft.description)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("linear-issue-preview-description")
            }
            .frame(maxHeight: 180)
            .padding(10)
            .pvWell()
        }
    }

    private func reviewActions(_ draft: LinearIssueDraft) -> some View {
        HStack {
            Button("Back") {
                self.draft = nil
                proposalID = nil
                proposedAt = nil
                failure = nil
            }
            .disabled(isConfirming)
            .accessibilityIdentifier("linear-issue-back")
            Spacer()
            Button(L10n.text("Cancel"), action: dismiss)
                .keyboardShortcut(.cancelAction)
                .disabled(isConfirming)
                .accessibilityIdentifier("linear-issue-cancel")
            Button {
                confirmDraft(draft)
            } label: {
                if isConfirming {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Create one issue")
                }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.pvPrimary)
            .disabled(isConfirming)
            .accessibilityIdentifier("linear-issue-confirm")
        }
    }

    private func citationSummary(
        _ citations: [GitHubIssueCitation]
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sources included").font(.caption.weight(.semibold))
            ForEach(Array(citations.enumerated()), id: \.element.id) { index, citation in
                Text("\(time(citation.timestamp)) · \(citation.speaker): \(citation.excerpt)")
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .lineLimit(2)
                    .accessibilityIdentifier("linear-issue-citation-\(index)")
            }
        }
    }

    @ViewBuilder
    private func completionView(
        _ result: MeetingDetailFlowState.LinearIssueConfirmationResult
    ) -> some View {
        switch result {
        case .published(let outputURL):
            PVStatusLabel("Linear issue created", status: .success)
                .font(.headline)
                .accessibilityIdentifier("linear-issue-result-title")
            if let outputURL {
                resultURL(outputURL)
                resultActions(outputURL: outputURL)
            } else {
                Text("This exact issue was already recorded as completed.")
                    .font(.callout)
                resultActions(outputURL: nil)
            }
        case .outcomeUnknown(let outputURL, let message):
            PVStatusLabel(
                "Issue outcome unknown — check Linear", status: .error)
                .font(.headline)
                .accessibilityIdentifier("linear-issue-result-title")
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("linear-issue-result-message")
            if let outputURL { resultURL(outputURL) }
            resultActions(outputURL: outputURL)
        case .failed:
            EmptyView()
        }
    }

    private func resultURL(_ url: URL) -> some View {
        Text(url.absoluteString)
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("linear-issue-result-url")
    }

    private func resultActions(outputURL: URL?) -> some View {
        HStack {
            if let outputURL {
                Button(L10n.text("Copy link")) {
                    copyText(outputURL.absoluteString)
                }
                .accessibilityIdentifier("linear-issue-result-copy")
                Button(L10n.text("Open")) { openURL(outputURL) }
                    .accessibilityIdentifier("linear-issue-result-open")
            }
            Spacer()
            Button(L10n.text("Done"), action: dismiss)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.pvPrimary)
                .accessibilityIdentifier("linear-issue-result-dismiss")
        }
    }

    @ViewBuilder private var failureView: some View {
        if let failure {
            PVStatusLabel(failure, status: .error)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("linear-issue-error")
        }
    }

    private func prepareDraft() {
        isPreparing = true
        failure = nil
        let enteredTeam = teamID.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldSaveKey = needsAPIKeyEntry && !enteredKey.isEmpty
        Task {
            let result = await prepare(enteredTeam)
            switch result {
            case .prepared(let draft):
                if shouldSaveKey {
                    do {
                        try await saveToken(enteredKey)
                        tokenConfigured = true
                        editingAPIKey = false
                        apiKey = ""
                    } catch {
                        isPreparing = false
                        failure = L10n.text("Could not save the Linear API key in Keychain.")
                        return
                    }
                }
                isPreparing = false
                self.draft = draft
                proposalID = UUID()
                proposedAt = Date()
            case .failed(let message):
                isPreparing = false
                failure = message
            }
        }
    }

    private func confirmDraft(_ draft: LinearIssueDraft) {
        guard let proposalID, let proposedAt else { return }
        isConfirming = true
        failure = nil
        Task {
            let result = await confirm(draft, proposalID, proposedAt)
            isConfirming = false
            switch result {
            case .published, .outcomeUnknown:
                completion = result
            case .failed(let message):
                tokenConfigured = await hasToken()
                if tokenConfigured == false {
                    self.draft = nil
                    self.proposalID = nil
                    self.proposedAt = nil
                }
                failure = message
            }
        }
    }

    private func time(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }
}
