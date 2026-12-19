import ApplicationKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Names a voice by picking a known name or typing a new one. Known names
/// come from the meeting's invitees, its cast before a Refine, confirmed
/// people and recent meetings; a typo close to one of them offers it instead.
struct SpeakerRenameSheet: View {
    let speaker: Speaker
    /// Names other voices in this meeting already carry, folded.
    let takenKeys: Set<String>
    let canListen: Bool
    let loadCandidates: @MainActor () async -> [SpeakerNameCandidate]
    let listen: @MainActor () -> Void
    let save: @MainActor (String) -> Void
    let cancel: @MainActor () -> Void

    @State private var text: String
    @State private var edited = false
    @State private var candidates: [SpeakerNameCandidate] = []
    @State private var highlighted: Int?

    private static let visibleCount = 6

    init(
        speaker: Speaker,
        takenKeys: Set<String>,
        canListen: Bool,
        loadCandidates: @escaping @MainActor () async -> [SpeakerNameCandidate],
        listen: @escaping @MainActor () -> Void,
        save: @escaping @MainActor (String) -> Void,
        cancel: @escaping @MainActor () -> Void
    ) {
        self.speaker = speaker
        self.takenKeys = takenKeys
        self.canListen = canListen
        self.loadCandidates = loadCandidates
        self.listen = listen
        self.save = save
        self.cancel = cancel
        _text = State(initialValue: speaker.displayName ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.format("Name %@", speaker.label)).font(.headline)
                Spacer()
                if canListen {
                    Button(action: listen) {
                        Label("Listen", systemImage: "play.fill")
                    }
                    .help("Play their next turn")
                    .accessibilityIdentifier("speaker-rename-listen")
                }
            }
            AutoSelectTextField(
                text: Binding(
                    get: { text },
                    set: {
                        text = $0
                        edited = true
                        highlighted = nil
                    }),
                identifier: "speaker-name-field",
                onSubmit: submit,
                onMoveUp: { move(by: -1) },
                onMoveDown: { move(by: 1) })
                .frame(height: 22)
            if let suggestion = closeMatch {
                Button {
                    choose(suggestion)
                } label: {
                    Text(L10n.format("Did you mean %@?", suggestion.name))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .fontWeight(.semibold)
                .accessibilityIdentifier("speaker-name-did-you-mean")
            }
            if !visible.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, candidate in
                        row(candidate, index: index)
                    }
                }
                .padding(4)
                .pvWell()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("speaker-name-candidates")
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("speaker-rename-cancel")
                Button("Save", action: { save(trimmedText) })
                    .buttonStyle(.pvPrimary)
                    .accessibilityIdentifier("speaker-rename-save")
            }
        }
        .padding(20)
        .frame(width: 380)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("speaker-rename-sheet")
        .task { candidates = await loadCandidates() }
    }

    private var visible: [SpeakerNameCandidate] {
        SpeakerNameCandidates.matching(candidates, query: edited ? text : "", limit: Self.visibleCount)
    }

    private var closeMatch: SpeakerNameCandidate? {
        guard edited else { return nil }
        return SpeakerNameCandidates.closeMatch(for: text, in: candidates, excluding: takenKeys)
    }

    private func isTaken(_ candidate: SpeakerNameCandidate) -> Bool {
        takenKeys.contains(candidate.key)
    }

    private func row(_ candidate: SpeakerNameCandidate, index: Int) -> some View {
        let taken = isTaken(candidate)
        return Button {
            choose(candidate)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: Self.symbol(for: candidate.source))
                    .foregroundStyle(.ink3)
                    .frame(width: 16)
                    .help(Self.help(for: candidate.source))
                Text(candidate.name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if taken {
                    Image(systemName: "person.fill.checkmark")
                        .foregroundStyle(.ink3)
                        .help("Already names another voice here")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(highlighted == index ? PVDesign.line : .clear))
        }
        .buttonStyle(.plain)
        .disabled(taken)
        .accessibilityIdentifier("speaker-name-candidate-\(index)")
    }

    private func move(by step: Int) {
        let selectable = visible.indices.filter { !isTaken(visible[$0]) }
        guard !selectable.isEmpty else { return }
        guard let current = highlighted, let position = selectable.firstIndex(of: current) else {
            highlighted = step > 0 ? selectable.first : nil
            return
        }
        let next = position + step
        highlighted = selectable.indices.contains(next) ? selectable[next] : (step < 0 ? nil : current)
    }

    private func submit() {
        if let highlighted, visible.indices.contains(highlighted) {
            choose(visible[highlighted])
        } else {
            save(trimmedText)
        }
    }

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func choose(_ candidate: SpeakerNameCandidate) {
        guard !isTaken(candidate) else { return }
        save(candidate.name)
    }

    private static func symbol(for source: SpeakerNameCandidate.Source) -> String {
        switch source {
        case .invitee: PVSymbol.today
        case .previousCast: PVSymbol.retry
        case .rememberedVoice: "waveform"
        case .person: PVSymbol.person
        case .recent: PVSymbol.history
        }
    }

    private static func help(for source: SpeakerNameCandidate.Source) -> String {
        switch source {
        case .invitee: L10n.text("Invited to this meeting")
        case .previousCast: L10n.text("Named here before re-transcribing")
        case .rememberedVoice: L10n.text("A remembered voice")
        case .person: L10n.text("A remembered person")
        case .recent: L10n.text("Named in a recent meeting")
        }
    }
}
