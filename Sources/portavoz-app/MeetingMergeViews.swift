import ApplicationKit
import PortavozCore
import SwiftUI

/// Subtle banner shown on Meeting Detail when a nearby session appears to be
/// part of the same event. Uses a bordered surface with no leading accent bar.
struct MeetingMergeBanner: View {
    let merge: MeetingDetailMeetingMerge
    let onDismiss: () -> Void
    let onMerge: (MeetingID) -> Void

    var body: some View {
        if let candidate = merge.candidate { banner(candidate) }
    }

    private func banner(_ candidate: MeetingMergeCandidate) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "arrow.triangle.merge")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PVDesign.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.format(
                    "Same event as “%@” (%@ apart)",
                    MeetingRowTitle.display(candidate.otherTitle),
                    MeetingMergeTimeline.gapDescription(candidate.gapSeconds)))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PVDesign.ink)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(L10n.text("Merge meetings"), action: { onMerge(candidate.otherMeetingID) })
                .buttonStyle(.pvSecondary)
                .controlSize(.small)
                .disabled(merge.isMerging)
                .accessibilityIdentifier("detail-merge-banner-confirm")
            Button(L10n.text("Dismiss"), action: onDismiss)
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(PVDesign.ink3)
                .disabled(merge.isMerging)
                .accessibilityIdentifier("detail-merge-banner-dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(PVDesign.paper, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(PVDesign.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-merge-banner")
    }
}

/// Modal sheet letting the user pick another session to merge with the current
/// meeting and review chronological order and any affected records beforehand.
struct MeetingMergeSheet: View {
    let currentMeetingID: MeetingID
    let preselectedPeerID: MeetingID?
    let loadPeers: @MainActor () async -> [MeetingMergeCandidateInput]
    let loadPreflight: @MainActor (MeetingID) async -> Result<MeetingMergePreflightSummary, Error>
    let confirmMerge: @MainActor (MeetingID) async -> String?
    let dismiss: @MainActor () -> Void

    @State private var peers: [MeetingMergeCandidateInput] = []
    @State private var selectedPeerID: MeetingID?
    @State private var preflight: MeetingMergePreflightSummary?
    @State private var isLoadingPeers = true
    @State private var isLoadingPreflight = false
    @State private var isMerging = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("Merge meetings"))
                .font(.headline)
                .foregroundStyle(PVDesign.ink)

            if isLoadingPeers {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if peers.isEmpty {
                Text(L10n.text("No other meetings are available to merge."))
                    .font(.subheadline)
                    .foregroundStyle(PVDesign.ink3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                peerList
                preflightBox
            }

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.caption)
                    .foregroundStyle(PVStatus.error.tint)
            }

            HStack {
                Spacer()
                Button(L10n.text("Cancel"), role: .cancel, action: dismiss)
                    .disabled(isMerging)
                    .accessibilityIdentifier("merge-meeting-cancel")
                Button(isMerging ? L10n.text("Merging…") : L10n.text("Merge meetings")) {
                    guard let peerID = selectedPeerID else { return }
                    Task {
                        isMerging = true
                        errorMessage = nil
                        if let failure = await confirmMerge(peerID) {
                            errorMessage = failure
                            isMerging = false
                        } else {
                            isMerging = false
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.pvPrimary)
                .disabled(selectedPeerID == nil || preflight == nil || isMerging || isLoadingPreflight)
                .accessibilityIdentifier("merge-meeting-confirm")
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled(isMerging)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("merge-meeting-sheet")
        .task {
            isLoadingPeers = true
            let loaded = await loadPeers()
            peers = loaded
            isLoadingPeers = false
            if let preselectedPeerID, loaded.contains(where: { $0.id == preselectedPeerID }) {
                selectedPeerID = preselectedPeerID
            } else {
                selectedPeerID = loaded.first?.id
            }
        }
        .task(id: selectedPeerID) {
            guard let peerID = selectedPeerID else {
                preflight = nil
                return
            }
            // A slower answer for the previous peer must not describe this one.
            preflight = nil
            isLoadingPreflight = true
            errorMessage = nil
            let loaded = await loadPreflight(peerID)
            guard !Task.isCancelled else { return }
            switch loaded {
            case .success(let summary):
                preflight = summary
            case .failure(let error):
                preflight = nil
                errorMessage = UseCaseErrorMessages.describe(error)
            }
            isLoadingPreflight = false
        }
    }

    private var peerList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(peers, id: \.id) { peer in
                    let isSelected = selectedPeerID == peer.id
                    Button {
                        selectedPeerID = peer.id
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isSelected ? PVSymbol.success : "circle")
                                .foregroundStyle(isSelected ? PVDesign.accent : PVDesign.ink3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(MeetingRowTitle.display(peer.title))
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(PVDesign.ink)
                                    .lineLimit(1)
                                Text(peer.startedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(PVDesign.ink3)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            isSelected ? PVDesign.accent.opacity(0.1) : PVDesign.paper,
                            in: RoundedRectangle(cornerRadius: 7))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(isSelected ? PVDesign.accent : PVDesign.line, lineWidth: 1))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("merge-meeting-peer-\(peer.id.rawValue.uuidString)")
                }
            }
        }
        .frame(maxHeight: 180)
        .disabled(isMerging)
    }

    @ViewBuilder
    private var preflightBox: some View {
        if isLoadingPreflight {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let preflight {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.format(
                    "Audio and transcript from “%@” will be appended to “%@”, and a new summary will be generated.",
                    MeetingRowTitle.display(preflight.sourceTitle),
                    MeetingRowTitle.display(preflight.targetTitle)))
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink2)

                if preflight.hasWarnings {
                    VStack(alignment: .leading, spacing: 3) {
                        if preflight.hasUnfinishedTranscription {
                            warningLine(L10n.text(
                                "Part of the audio has no transcript yet. You can retry it after merging."))
                        }
                        if preflight.sourceHasEnhancedNotes {
                            warningLine(L10n.text(
                                "Enhanced notes on the second meeting are not merged automatically."))
                        }
                        if preflight.sourceHasCaptureReport {
                            warningLine(L10n.text("The capture report of the second meeting is not kept."))
                        }
                        if preflight.sourceOpenActionItemCount > 0 {
                            warningLine(preflight.sourceOpenActionItemCount == 1
                                ? L10n.text("1 open to-do on the second meeting will not carry over.")
                                : L10n.format(
                                    "%d open to-dos on the second meeting will not carry over.",
                                    preflight.sourceOpenActionItemCount))
                        }
                        if preflight.sourceCompletedActionItemCount > 0 {
                            warningLine(preflight.sourceCompletedActionItemCount == 1
                                ? L10n.text("1 completed to-do on the second meeting will not carry over.")
                                : L10n.format(
                                    "%d completed to-dos on the second meeting will not carry over.",
                                    preflight.sourceCompletedActionItemCount))
                        }
                        if preflight.targetCorrectionCount + preflight.sourceCorrectionCount > 0 {
                            warningLine(L10n.text(
                                "Previous transcript edits will be retired when the merged timeline is created."))
                        }
                        if preflight.sourceExportedIssueLinkCount > 0 {
                            warningLine(preflight.sourceExportedIssueLinkCount == 1
                                ? L10n.text("1 exported issue link on the second meeting will remain archived.")
                                : L10n.format(
                                    "%d exported issue links on the second meeting will remain archived.",
                                    preflight.sourceExportedIssueLinkCount))
                        }
                        let confirmed = preflight.sourceConfirmedCommitmentCount
                            + preflight.sourceConfirmedDecisionCount
                            + preflight.sourceConfirmedQuestionCount
                        if confirmed > 0 {
                            warningLine(confirmed == 1
                                ? L10n.text(
                                    "1 confirmed Radar item from the second meeting will move to the merged meeting.")
                                : L10n.format(
                                    "%d confirmed Radar items from the second meeting will move to the merged meeting.",
                                    confirmed))
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PVDesign.paper, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(PVDesign.line, lineWidth: 1))
        }
    }

    private func warningLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: PVSymbol.warning)
                .font(.caption2)
                .foregroundStyle(PVDesign.youInk)
            Text(verbatim: text)
                .font(.caption)
                .foregroundStyle(PVDesign.ink2)
        }
    }
}
