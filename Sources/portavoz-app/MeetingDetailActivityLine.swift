import ApplicationKit
import PortavozCore
import PortavozDesignKit
import SwiftUI

struct MeetingDetailActivityValues {
    let privacyReceipt: PrivacyReceipt?
    let skillReceipts: [MeetingSkillReceipt]
    let presentation: MeetingDetailPresentation
    let excludeFromSystemIndex: Bool

    var hasContent: Bool { privacyReceipt != nil || !skillReceipts.isEmpty }
}

/// The privacy receipt beside the meeting's date line: whether any content
/// left this Mac. The label states the outcome; the popover carries the
/// auditable detail (remote attempts, private iCloud copy, every confirmed
/// action) without taking page space.
struct MeetingDetailActivityLine: View {
    let values: MeetingDetailActivityValues

    @State private var showsActivity = false

    var body: some View {
        if values.hasContent {
            // The popover anchors on a one-point sibling, never on the button:
            // anything attached to the button's own bounds surfaced as an
            // unmappable element under hit tests on the hosted runner.
            HStack(spacing: 0) {
                Button {
                    showsActivity.toggle()
                } label: {
                    Label(chipTitle, systemImage: chipSymbol)
                        .font(.caption.weight(isQuiet ? .regular : .semibold))
                        .foregroundStyle(isQuiet ? PVDesign.ink3 : PVDesign.caution)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityLabel(chipTitle)
                .accessibilityIdentifier("detail-privacy-receipt")
                .help(L10n.text("See what left this Mac and every action you confirmed"))
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
                    .popover(isPresented: $showsActivity, arrowEdge: .bottom) {
                        activityPopover
                            .pvPopoverSurface()
                    }
            }
        }
    }

    /// Everything stayed here: the receipt reads as a quiet fact, not an alert.
    private var isQuiet: Bool {
        values.privacyReceipt.map { $0.status == .allContentStayedOnDevice } ?? true
    }

    private var activityPopover: some View {
        Group {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    privacyReceiptSection
                    skillReceiptSection
                }
                .padding(16)
            }
            .frame(width: 340)
            .frame(maxHeight: 420)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail-activity-popover")
        }
    }

    private var chipTitle: String {
        if let receipt = values.privacyReceipt {
            return privacyReceiptHeadline(receipt)
        }
        return L10n.text("Action history")
    }

    private var chipSymbol: String {
        values.privacyReceipt.map { $0.status.status.symbol } ?? PVSymbol.history
    }

    /// Q12/D316: every durable skill execution for this meeting — the
    /// auditable answer to "what did Portavoz do on my behalf here".
    @ViewBuilder
    private var skillReceiptSection: some View {
        if !values.skillReceipts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Action history")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.ink3)
                ForEach(values.skillReceipts) { receipt in
                    HStack(spacing: 6) {
                        PVStatusIcon(receipt.state.status)
                        Text(skillReceiptTitle(receipt))
                            .font(.caption)
                        Spacer(minLength: 4)
                        Text(receipt.updatedAt, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.ink3)
                    }
                    // One element, explicit label: the row announces skill and
                    // outcome instead of an unreachable icon+text container.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(skillReceiptTitle(receipt))
                    .accessibilityIdentifier("skill-receipt-\(receipt.skillID)")
                }
            }
        }
    }

    private func skillReceiptTitle(_ receipt: MeetingSkillReceipt) -> String {
        if let external = SkillReceiptPresentation.meetingDetailTitle(
            skillID: receipt.skillID,
            state: receipt.state
        ) {
            return external
        }
        let name = switch receipt.skillID {
        case "recap-draft": L10n.text("Recap draft")
        case "meeting-package-export": L10n.text("Package export")
        default: receipt.skillID
        }
        return receipt.state == .succeeded
            ? L10n.format("%@ — completed", name)
            : L10n.format("%@ — did not finish", name)
    }

    @ViewBuilder
    private var privacyReceiptSection: some View {
        if let receipt = values.privacyReceipt {
            let status = receipt.status.status
            let tint = status.tint
            VStack(alignment: .leading, spacing: 8) {
                PVStatusLabel("Activity", status: status)
                    .font(.headline)
                    .accessibilityIdentifier("detail-privacy-receipt-heading")
                Text(privacyReceiptHeadline(receipt))
                    .font(.callout.weight(.semibold))
                Text(privacyReceiptExplanation(receipt))
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .fixedSize(horizontal: false, vertical: true)

                privacyReceiptSyncLine(
                    receipt.syncDisclosure,
                    encryption: receipt.syncEncryption)
                Text(spotlightDisclosure)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("detail-privacy-receipt-spotlight")

                ForEach(Array(receipt.remoteEvents.enumerated()), id: \.element.id) { index, event in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(privacyReceiptOperation(event.operation))
                            .font(.caption.weight(.semibold))
                        Text(event.destinationHost)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.ink3)
                        Text(values.presentation.shortDate(event.attemptedAt))
                            .font(.caption2)
                            .foregroundStyle(.ink3)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("privacy-remote-event-\(index)")
                }

                if !receipt.generation.isEmpty || !receipt.localDeviceEvents.isEmpty {
                    Text(L10n.format(
                        "Model activity: %d · Local transfers: %d",
                        receipt.generation.count,
                        receipt.localDeviceEvents.count))
                        .font(.caption2)
                        .foregroundStyle(.ink3)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(tint.opacity(0.2), lineWidth: 1))
        }
    }

    @ViewBuilder
    private func privacyReceiptSyncLine(
        _ disclosure: PrivacyReceiptSyncDisclosure,
        encryption: MeetingSyncRecordEncryption
    ) -> some View {
        if disclosure == .acknowledgedByPrivateCloud {
            let description = Self.privacyReceiptSyncDescription(for: encryption)
            VStack(alignment: .leading, spacing: 2) {
                PVStatusLabel(L10n.text("Synced to private iCloud"), status: .done("icloud.fill"))
                    .font(.caption.weight(.semibold))
                Text(description)
                    .font(.caption2)
                    .foregroundStyle(.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(L10n.text("Synced to private iCloud"))
            .accessibilityValue(description)
            .accessibilityIdentifier("detail-privacy-receipt-sync")
        }
    }

    static func privacyReceiptSyncDescription(
        for encryption: MeetingSyncRecordEncryption
    ) -> String {
        switch encryption {
        case .clientEncrypted:
            L10n.text(
                "This meeting's text was encrypted on your Mac before it was stored in your private iCloud database.")
        case .unencryptedAsset, .unknown:
            L10n.text("Stored in your private iCloud database.")
        }
    }

    private var spotlightDisclosure: String {
        guard !values.excludeFromSystemIndex else {
            return L10n.text("Spotlight and Siri do not see this meeting.")
        }
        return switch SpotlightIndexingPreference.current() {
        case .titleAndDate: L10n.text("Spotlight and Siri see its title and date.")
        case .titleAndSummary:
            L10n.text("Spotlight and Siri see its title, date and summary, plus names and commitments.")
        case .summaryAndTranscript:
            // One-line UI copy.
            // swiftlint:disable:next line_length
            L10n.text("Spotlight and Siri see its title, date, summary and opening transcript lines, plus names and commitments.")
        }
    }

    private func privacyReceiptHeadline(_ receipt: PrivacyReceipt) -> String {
        switch receipt.status {
        case .allContentStayedOnDevice:
            if receipt.syncDisclosure == .acknowledgedByPrivateCloud {
                L10n.text("No third-party service used")
            } else {
                L10n.text("No remote service used")
            }
        case .noRemoteTransferRecorded:
            L10n.text("No remote transfer recorded")
        case .remoteTransferAttempted:
            L10n.text("Remote transfer attempted")
        }
    }

    private func privacyReceiptExplanation(_ receipt: PrivacyReceipt) -> String {
        switch receipt.status {
        case .allContentStayedOnDevice:
            return L10n.text("All tracked meeting processing stayed on this Mac.")
        case .noRemoteTransferRecorded:
            return L10n.format(
                "Tracking began %@; earlier activity is not covered.",
                values.presentation.shortDate(receipt.trackingStartedAt))
        case .remoteTransferAttempted:
            if receipt.remoteEvents.count == 1 {
                return L10n.text(
                    "1 remote transfer attempt was recorded. Content may have left this Mac.")
            }
            return L10n.format(
                "%d remote transfer attempts were recorded. Content may have left this Mac.",
                receipt.remoteEvents.count)
        }
    }

    private func privacyReceiptOperation(_ operation: DataEgressOperation) -> String {
        switch operation {
        case .companionKnowledgeAnswer: L10n.text("Apuntador question only")
        case .askAnswerGeneration: L10n.text("Ask answer material")
        case .webSourceRetrieval: L10n.text("Web source request")
        case .summaryGeneration: L10n.text("Summary material")
        case .publishGitHubGist: L10n.text("Meeting export")
        case .createGitHubIssue: L10n.text("GitHub action item")
        case .createLinearIssue: L10n.text("Linear action item")
        case .checkGitHubIssueStatus: L10n.text("GitHub issue status check")
        case .checkLinearIssueStatus: L10n.text("Linear issue status check")
        case .dictationPolish: L10n.text("Dictation polish text")
        }
    }
}
