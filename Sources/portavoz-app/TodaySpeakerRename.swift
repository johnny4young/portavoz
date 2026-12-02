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
    let candidates: [String]

    static let empty = TodaySpeakerRenameContext(quote: nil, candidates: [])
}

/// Prioritizes local name candidates for an unnamed speaker: overlapping
/// calendar attendees first, then remembered voices, excluding the owner and
/// names already assigned in the same meeting.
enum TodaySpeakerRenameCandidates {
    static func prioritized(
        calendar: [String],
        remembered: [String],
        takenNames: [String],
        ownerName: String?,
        limit: Int = 6
    ) -> [String] {
        let takenKeys = Set(takenNames.compactMap {
            PersonAliasNormalizer.displayName($0).map(nameKey)
        })
        let ownerKey = ownerName.flatMap(PersonAliasNormalizer.displayName).map(nameKey)
        var seen: Set<String> = []
        var result: [String] = []
        for raw in calendar + remembered {
            guard result.count < limit,
                  let name = PersonAliasNormalizer.displayName(raw)
            else { continue }
            let key = nameKey(name)
            guard !takenKeys.contains(key),
                  key != ownerKey,
                  seen.insert(key).inserted
            else { continue }
            result.append(name)
        }
        return result
    }

    private static func nameKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
    }
}

/// Inline popover for naming `S1`/`S2` directly from Today's to-do rows.
struct TodaySpeakerRenamePopover: View {
    let target: TodaySpeakerRenameTarget
    let onLoadContext: () async -> TodaySpeakerRenameContext
    let onSave: (String) async -> Bool
    let onDismiss: () -> Void

    @State private var context: TodaySpeakerRenameContext = .empty
    @State private var loading = true
    @State private var draftName = ""
    @State private var saving = false
    @State private var saveFailed = false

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

            if let quote = context.quote, !quote.isEmpty {
                Text("“\(quote)”")
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink2)
                    .lineLimit(3)
                    .accessibilityIdentifier("home-speaker-rename-quote")
            }

            if !context.candidates.isEmpty {
                HStack(spacing: 6) {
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

            if saveFailed {
                Text("Could not save name.")
                    .font(.caption)
                    .cautionText()
            }
        }
        .padding(PVDesign.space3)
        .frame(width: 300)
        .task(id: target.id) {
            loading = true
            context = await onLoadContext()
            loading = false
        }
    }

    private func commit(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !saving else { return }
        saving = true
        saveFailed = false
        Task { @MainActor in
            let saved = await onSave(trimmed)
            saving = false
            if saved {
                onDismiss()
            } else {
                saveFailed = true
            }
        }
    }
}
