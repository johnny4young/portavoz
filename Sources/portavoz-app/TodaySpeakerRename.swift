import ApplicationKit
import PortavozCore
import SwiftUI

/// One unnamed remote speaker surfaced on Today's to-do list.
struct TodaySpeakerRenameTarget: Identifiable, Equatable, Sendable {
    let meetingID: MeetingID
    let meetingTitle: String
    let speakerID: SpeakerID
    let label: String

    var id: String {
        "\(meetingID.rawValue.uuidString)-\(speakerID.rawValue.uuidString)"
    }
}

/// Local quote and 1-tap candidate names loaded for Today's inline rename popover.
struct TodaySpeakerRenameContext: Equatable, Sendable {
    let quote: String?
    /// The verified suggestion stored after capture, offered first.
    let suggestion: MeetingNameSuggestion?
    let candidates: [String]

    init(quote: String?, suggestion: MeetingNameSuggestion? = nil, candidates: [String]) {
        self.quote = quote
        self.suggestion = suggestion
        self.candidates = candidates
    }

    static let empty = TodaySpeakerRenameContext(quote: nil, candidates: [])
}

/// A Today rename the model still owns after its popover closes.
enum TodaySpeakerRenameStatus: Equatable, Sendable {
    case saving
    case failed(String)

    var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

enum TodaySpeakerRenameOutcome: Equatable, Sendable {
    case saved
    case failed(String)
}

/// Localized copy for every way a Today rename can be refused.
enum TodaySpeakerRenameMessages {
    static func describe(_ error: any Error) -> String {
        switch error as? RenameMeetingSpeakerError {
        case .meetingNotFound:
            L10n.text("This meeting was deleted. Nothing was renamed.")
        case .speakerNotFound, .speakerChanged:
            L10n.text("This speaker changed since Today loaded. Open the meeting to rename it.")
        case .alreadyNamed(let name):
            L10n.format("This speaker is already named %@.", name)
        case .emptyName:
            L10n.text("Enter a name.")
        case .nameInUse(let name):
            L10n.format("Another speaker in this meeting is already named %@.", name)
        case .ownerName:
            L10n.text("That’s your name. Choose who this speaker is.")
        case nil:
            L10n.format("Could not save name: %@", error.localizedDescription)
        }
    }

    static var busy: String {
        L10n.text("Still saving the previous name.")
    }

    static var summaryNotUpdated: String {
        L10n.text("Name saved, but the summary still shows the old label.")
    }
}

/// Prioritizes local name candidates for an unnamed speaker: overlapping
/// calendar attendees first, then remembered voices, excluding the owner and
/// names already assigned in the same meeting. Names compare like the rename
/// validation does, so a candidate is never one the save would refuse.
enum TodaySpeakerRenameCandidates {
    static func prioritized(
        calendar: [String],
        remembered: [String],
        takenNames: [String],
        ownerName: String?,
        limit: Int = 6
    ) -> [String] {
        let takenKeys = Set(takenNames.compactMap(PersonAliasNormalizer.normalize))
        let ownerKey = ownerName.flatMap(PersonAliasNormalizer.normalize)
        var seen: Set<String> = []
        var result: [String] = []
        for raw in calendar + remembered {
            guard result.count < limit,
                  let name = PersonAliasNormalizer.displayName(raw),
                  let key = PersonAliasNormalizer.normalize(name),
                  !takenKeys.contains(key),
                  key != ownerKey,
                  seen.insert(key).inserted
            else { continue }
            result.append(name)
        }
        return result
    }
}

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
