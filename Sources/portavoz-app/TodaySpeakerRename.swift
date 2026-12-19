import ApplicationKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Inline popover for naming `S1`/`S2` directly from Today's to-do rows. The
/// save runs in the Library model, so it finishes and reports even if the
/// popover closes first.
struct TodaySpeakerRenamePopover: View {
    let target: TodaySpeakerRenameTarget
    let status: TodaySpeakerRenameStatus?
    let onLoadContext: () async -> TodaySpeakerRenameContext
    let onSave: (String) async -> TodaySpeakerRenameOutcome
    let onDismiss: () -> Void

    /// nil while the quote and candidates load.
    @State private var context: TodaySpeakerRenameContext?
    @State private var draftName = ""
    @State private var pendingName: String?

    private var saving: Bool { status == .saving || pendingName != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: PVDesign.space3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.format("Name %@", target.label))
                    .font(.headline)
                Text(MeetingRowTitle.display(target.meetingTitle))
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink3)
                    .lineLimit(1)
            }

            if let quote = context?.quote, !quote.isEmpty {
                Text(verbatim: "“\(quote)”")
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink2)
                    .lineLimit(3)
                    .accessibilityIdentifier("home-speaker-rename-quote")
            }

            candidateRow

            HStack(spacing: 8) {
                TextField(L10n.text("Speaker name"), text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commit(draftName) }
                    .accessibilityIdentifier("home-speaker-rename-field")
                Button("Save") {
                    commit(draftName)
                }
                .buttonStyle(.pvPrimary)
                .controlSize(.small)
                .disabled(saving || draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("home-speaker-rename-save")
            }

            if let message = status?.failureMessage, pendingName == nil {
                Text(message)
                    .font(.caption)
                    .cautionText()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("home-speaker-rename-error")
            }
        }
        .padding(PVDesign.space3)
        .frame(width: 300)
        .task(id: target.id) {
            context = await onLoadContext()
        }
        .task(id: pendingName) {
            guard let name = pendingName else { return }
            let outcome = await onSave(name)
            // A closed popover leaves the outcome to the model; never dismiss another row's popover.
            guard !Task.isCancelled else { return }
            pendingName = nil
            if outcome == .saved { onDismiss() }
        }
    }

    /// Holds the chips' height while they load so the field never jumps under the cursor.
    @ViewBuilder
    private var candidateRow: some View {
        if let context {
            if context.suggestion != nil || !context.candidates.isEmpty {
                HStack(spacing: 6) {
                    if let suggestion = context.suggestion {
                        Button {
                            commit(suggestion.name)
                        } label: {
                            Label(suggestion.name, systemImage: ChipLabel.generatedSymbol)
                        }
                        .buttonStyle(.pvSecondary)
                        .controlSize(.small)
                        .disabled(saving)
                        .help(MeetingNameSuggestionEvidenceText.help(suggestion.evidence))
                        .accessibilityIdentifier("home-speaker-rename-suggestion")
                    }
                    ForEach(Array(context.candidates.enumerated()), id: \.offset) { index, candidate in
                        Button(candidate) {
                            commit(candidate)
                        }
                        .buttonStyle(.pvSecondary)
                        .controlSize(.small)
                        .disabled(saving)
                        .accessibilityIdentifier("home-speaker-rename-candidate-\(index)")
                    }
                }
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(height: Self.candidateRowHeight, alignment: .leading)
                .accessibilityIdentifier("home-speaker-rename-loading")
        }
    }

    private static let candidateRowHeight: CGFloat = 22

    private func commit(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !saving else { return }
        pendingName = trimmed
    }
}
