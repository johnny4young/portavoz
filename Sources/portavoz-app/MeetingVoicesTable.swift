import ApplicationKit
import IntelligenceKit
import PortavozCore
import SwiftUI

struct MeetingVoicesPlayback: Equatable {
    /// The voice playback is limited to.
    let focus: SpeakerID?
    /// The player's axis, so a row's turns sit where the player's strip draws them.
    let timeline: PlaybackTimeline
}

struct MeetingVoicesTableActions {
    let stepThroughTurns: @MainActor (MeetingVoiceTable.Row) -> Void
    let playTurn: @MainActor (MeetingVoiceTable.Row, TimeInterval) -> Void
    let toggleOnly: @MainActor (MeetingVoiceTable.Row) -> Void
    let rename: @MainActor (Speaker) -> Void
    let acceptVoiceSuggestion: @MainActor (MeetingVoiceSuggestion) -> Void
    let dismissVoiceSuggestion: @MainActor (String) -> Void
    let voiceMerges: MeetingVoiceMergeActions
}

/// Who spoke in a meeting, by talk share: each voice with its share, talk
/// time and turns on its own strip. You and five voices keep a row; the rest
/// fold into "Others · n", which opens to their rows.
struct MeetingVoicesTable<Trailing: View>: View {
    let table: MeetingVoiceTable
    let speakers: [Speaker]
    let voiceSuggestions: [MeetingVoiceSuggestion]
    let voiceMerges: MeetingVoiceMergeValues
    /// Nil without audio.
    let playback: MeetingVoicesPlayback?
    var health: MeetingHealth?
    let actions: MeetingVoicesTableActions
    @ViewBuilder let trailing: Trailing
    @State private var showsOthers = false
    @State private var isNarrow = false
    /// The widest row's trailing controls, so every strip ends on one edge.
    @State private var trailingWidth: CGFloat = 0

    private var columnSpacing: CGFloat { isNarrow ? 8 : 12 }
    private var nameWidth: CGFloat { isNarrow ? 92 : 104 }

    var body: some View {
        let byID = Dictionary(speakers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let suggestions = Dictionary(
            voiceSuggestions.map { ($0.speakerLabel, $0) }, uniquingKeysWith: { first, _ in first })
        Group {
            if table.count == 1, let onlyRow = table.rows.first, let speaker = byID[onlyRow.speakerID] {
                soloSummary(onlyRow, speaker: speaker, suggestion: suggestions[speaker.label])
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    heading.padding(.bottom, 6)
                    ForEach(table.rows) {
                        row($0, speaker: byID[$0.speakerID], suggestions: suggestions)
                    }
                    if !table.others.isEmpty {
                        othersRow(names: table.others.compactMap { byID[$0.speakerID].map(VoiceName.of(_:)) })
                        // Collapsed, a folded voice still shows while it offers a name or merge, or plays alone.
                        ForEach(table.others.filter { other in
                            showsOthers || other.speakerID == playback?.focus
                                || byID[other.speakerID].map { speaker in
                                    suggestions[speaker.label] != nil
                                        || voiceMerges.suggestions.contains { $0.speakerLabel == speaker.label }
                                } == true
                        }) {
                            row($0, speaker: byID[$0.speakerID], suggestions: suggestions)
                        }
                    }
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < VoicesTableFormat.narrowWidth } action: {
            isNarrow = $0
        }
        .onPreferenceChange(TrailingWidthKey.self) { width in
            MainActor.assumeIsolated { trailingWidth = width }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-voices")
    }

    private func soloSummary(
        _ row: MeetingVoiceTable.Row,
        speaker: Speaker,
        suggestion: MeetingVoiceSuggestion?
    ) -> some View {
        HStack(spacing: columnSpacing) {
            PVCardCaption(text: L10n.text("Voices"), tint: PVDesign.ink)
            nameButton(row, speaker: speaker)
            shareText(row.voice.share)
            timeText(row.voice.talkSeconds)
            if let suggestion {
                suggestionChip(suggestion)
            }
            let autoMerged = autoMergedVoices(into: speaker)
            if !autoMerged.isEmpty {
                autoMergedChip(autoMerged, into: speaker)
            }
            trailing
            Spacer(minLength: 0)
        }
        .contextMenu {
            Button("Rename…") { actions.rename(speaker) }
                .accessibilityIdentifier("cast-speaker-rename-\(speaker.label)")
            voiceMergeMenu(speaker)
        }
    }

    private var heading: some View {
        HStack(spacing: 10) {
            PVCardCaption(text: L10n.text("Voices"), tint: PVDesign.ink)
            if table.count > 1 {
                Text(table.others.isEmpty
                    ? L10n.format("%d voices", table.count)
                    : L10n.format("%d voices · %d in colour", table.count, table.rows.count))
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink3)
            }
            if let health, health.stats.count >= 2 {
                healthSummary(health)
            }
            trailing
            Spacer(minLength: 0)
        }
    }

    private func healthSummary(_ health: MeetingHealth) -> some View {
        HStack(spacing: 6) {
            if health.questionsTotal > 0 {
                healthChip(
                    PVSymbol.apuntador,
                    "\(health.questionsTotal)",
                    accessibilityLabel: L10n.format("%d questions", health.questionsTotal))
                    .help("Counts the questions asked in this meeting")
            }
            if health.interruptionsTotal > 0 {
                healthChip(
                    "exclamationmark.bubble",
                    "\(health.interruptionsTotal)",
                    accessibilityLabel: L10n.format("%d interruptions", health.interruptionsTotal))
                    .help("Counts how often someone talked over someone else")
            }
            if health.questionsTotal == 0 && health.interruptionsTotal == 0 {
                Text("No questions or interruptions.")
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink3)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-meeting-health")
    }

    private func healthChip(_ icon: String, _ value: String, accessibilityLabel: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .accessibilityHidden(true)
            Text(value).monospacedDigit()
        }
        .font(.caption2)
        .foregroundStyle(PVDesign.ink3)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(PVDesign.line, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private func row(
        _ row: MeetingVoiceTable.Row,
        speaker: Speaker?,
        suggestions: [String: MeetingVoiceSuggestion]
    ) -> some View {
        if let speaker {
            HStack(spacing: columnSpacing) {
                nameButton(row, speaker: speaker)
                shareText(row.voice.share)
                if !isNarrow { timeText(row.voice.talkSeconds) }
                turnsStrip(row)
                    .frame(minWidth: 48, maxWidth: .infinity)
                    .layoutPriority(-1)
                    .accessibilityIdentifier("voice-turns-\(speaker.label)")
                HStack(spacing: columnSpacing) {
                    if let merge = voiceMerges.suggestions.first(where: { $0.speakerLabel == speaker.label }) {
                        mergeChip(merge)
                    } else if let suggestion = suggestions[speaker.label] {
                        suggestionChip(suggestion)
                    }
                    let autoMerged = autoMergedVoices(into: speaker)
                    if !autoMerged.isEmpty {
                        autoMergedChip(autoMerged, into: speaker)
                    }
                    if playback != nil && table.count > 1 {
                        onlyButton(row, speaker: speaker)
                    }
                }
                // The strip yields first; a long chip truncates only once the strip is at its minimum.
                .background {
                    GeometryReader { Color.clear.preference(key: TrailingWidthKey.self, value: $0.size.width) }
                }
                .frame(minWidth: trailingWidth, alignment: .trailing)
            }
            .modifier(VoicesTableRowShape())
            .contextMenu {
                Button("Rename…") { actions.rename(speaker) }
                    .accessibilityIdentifier("cast-speaker-rename-\(speaker.label)")
                voiceMergeMenu(speaker)
            }
        }
    }

    @ViewBuilder
    private func voiceMergeMenu(_ speaker: Speaker) -> some View {
        if !speaker.isMe {
            let targets = speakers.filter { other in
                !other.isMe && other.id != speaker.id
                    && (table.rows + table.others).contains { $0.speakerID == other.id }
            }
            if !targets.isEmpty {
                Menu("Merge into") {
                    ForEach(targets) { target in
                        Button(VoiceName.of(target)) {
                            actions.voiceMerges.merge(.merge(voice: speaker.id, into: target.id))
                        }
                        .accessibilityIdentifier("cast-speaker-merge-\(speaker.label)-\(target.label)")
                    }
                }
            }
            ForEach(voiceMerges.merged.filter { $0.intoID == speaker.id }, id: \.voiceID) { merged in
                if let voice = speakers.first(where: { $0.id == merged.voiceID }) {
                    Button(L10n.format("Separate %@", VoiceName.of(voice))) {
                        actions.voiceMerges.merge(.separate(voice: merged.voiceID, from: speaker.id))
                    }
                    .accessibilityIdentifier("cast-speaker-separate-\(voice.label)")
                }
            }
        }
    }

    private func mergeChip(_ suggestion: MeetingVoiceMergeSuggestion) -> some View {
        let activeIDs = Set((table.rows + table.others).map(\.speakerID))
        let into = speakers.first { $0.label == suggestion.intoLabel && activeIDs.contains($0.id) }
        let clamped = suggestion.distance.isFinite ? max(0, min(1, 1 - suggestion.distance)) : 0
        let match = Int((clamped * 100).rounded())
        let intoName = into.map(VoiceName.of(_:)) ?? suggestion.intoLabel
        return DismissibleSuggestionChip(
            kind: .voice,
            text: L10n.format("Same voice as %@ · %d%% — merge", intoName, match),
            acceptAccessibilityIdentifier: "detail-voice-merge-\(suggestion.speakerLabel)",
            dismissAccessibilityIdentifier: "detail-voice-merge-dismiss-\(suggestion.speakerLabel)",
            accept: {
                guard let voice = speakers.first(where: {
                    $0.label == suggestion.speakerLabel && activeIDs.contains($0.id)
                }), let into
                else { return }
                actions.voiceMerges.merge(.merge(voice: voice.id, into: into.id))
            },
            dismiss: { actions.voiceMerges.dismiss(suggestion.speakerLabel) })
            .help("Their voiceprints match")
    }

    private func autoMergedVoices(into speaker: Speaker) -> [MergedMeetingVoice] {
        voiceMerges.merged.filter {
            $0.intoID == speaker.id && voiceMerges.autoMergedTargets[$0.voiceID] == speaker.id
        }
    }

    private func autoMergedChip(_ merged: [MergedMeetingVoice], into speaker: Speaker) -> some View {
        Button {
            actions.voiceMerges.separateAutoMerged(merged.map(\.voiceID), speaker.id)
        } label: {
            Text(L10n.text("Merged automatically · Separate"))
                .font(.caption)
                .foregroundStyle(PVDesign.ink2)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .overlay { Capsule().strokeBorder(PVDesign.line2, lineWidth: 1) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(L10n.text("Restore the separated voice"))
        .accessibilityIdentifier("detail-voice-auto-merge-separate-\(speaker.label)")
    }

    private func turnsStrip(_ row: MeetingVoiceTable.Row) -> some View {
        let axis = table.axis(playback: playback?.timeline)
        return VoiceTurnsStrip(
            turns: row.turns, axis: axis, tint: row.voice.tint,
            onTap: { fraction in
                if let start = row.turn(nearest: fraction, on: axis) { actions.playTurn(row, start) }
            },
            onActivate: { actions.stepThroughTurns(row) })
    }

    private func nameButton(_ row: MeetingVoiceTable.Row, speaker: Speaker) -> some View {
        let name = VoiceName.of(speaker)
        let isNamed = row.voice.isMe || row.voice.name != nil
        return Button {
            actions.rename(speaker)
        } label: {
            nameColumn(
                VoiceDot(tint: row.voice.tint, size: 10, isOpen: !isNamed), name: name,
                ink: isNamed ? PVDesign.ink : PVDesign.ink2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Name this voice")
        .accessibilityLabel(name)
        .accessibilityValue(VoiceName.linkState(speaker))
        .accessibilityAction(named: L10n.text("Play their next turn")) { actions.stepThroughTurns(row) }
        .accessibilityIdentifier("cast-speaker-\(speaker.label)")
    }

    /// Dot and name at the table's name width; an unnamed voice reads in ink 2.
    private func nameColumn(_ dot: VoiceDot, name: String, ink: Color) -> some View {
        HStack(spacing: 7) {
            dot
            Text(name)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(ink)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(width: nameWidth, alignment: .leading)
    }

    private func shareText(_ share: Double) -> some View {
        VoiceShareColumn(share: share)
    }

    private func timeText(_ seconds: TimeInterval) -> some View {
        Text(ClockFormat.mmss(seconds, paddedMinutes: false))
            .font(.caption.monospacedDigit())
            .foregroundStyle(PVDesign.ink3)
            .frame(width: 54, alignment: .leading)
    }

    private func suggestionChip(_ suggestion: MeetingVoiceSuggestion) -> some View {
        DismissibleSuggestionChip(
            kind: .voice,
            text: L10n.format("Sounds like %@ — name", suggestion.name),
            acceptAccessibilityIdentifier: "detail-voice-suggestion-\(suggestion.speakerLabel)",
            dismissAccessibilityIdentifier: "detail-voice-suggestion-dismiss-\(suggestion.speakerLabel)",
            accept: { actions.acceptVoiceSuggestion(suggestion) },
            dismiss: { actions.dismissVoiceSuggestion(suggestion.speakerLabel) })
            .help(L10n.format("Matches “%@” from your remembered voices", suggestion.name))
    }

    private func onlyButton(_ row: MeetingVoiceTable.Row, speaker: Speaker) -> some View {
        let selected = playback?.focus == row.speakerID
        return Button {
            actions.toggleOnly(row)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "play.fill").font(.system(size: 8, weight: .bold))
                if !isNarrow { Text("Only") }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(selected ? PVDesign.onInk : PVDesign.ink2)
            .padding(.horizontal, isNarrow ? 0 : 8)
            .frame(minWidth: 20, minHeight: 20)
            .background(selected ? PVDesign.ink : .clear, in: Capsule())
            .overlay { if !selected { Capsule().strokeBorder(PVDesign.line2, lineWidth: 1) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(selected ? "Play everyone again" : "Play only this voice")
        .accessibilityLabel(L10n.format("Play only %@", VoiceName.of(speaker)))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("voice-only-\(speaker.label)")
    }

    private func othersRow(names: [String]) -> some View {
        Button {
            showsOthers.toggle()
        } label: {
            HStack(spacing: columnSpacing) {
                nameColumn(
                    VoiceDot(tint: .grey, size: 10), name: L10n.format("Others · %d", table.others.count),
                    ink: PVDesign.ink2)
                shareText(table.othersShare)
                if !isNarrow { timeText(table.othersTalkSeconds) }
                HStack(spacing: 4) {
                    Text(VoicesTableFormat.summary(names))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: showsOthers ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .font(.caption)
                .foregroundStyle(PVDesign.ink3)
                Spacer(minLength: 0)
            }
            .modifier(VoicesTableRowShape())
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.format("Others · %d", table.others.count))
        .accessibilityValue(showsOthers ? L10n.text("Expanded") : L10n.text("Collapsed"))
        .accessibilityIdentifier("cast-others")
    }
}

enum VoicesTableFormat {
    static let narrowWidth: CGFloat = 620

    /// "Elena, Bruno, S9 +3": the first three folded voices by talk share.
    static func summary(_ names: [String]) -> String {
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? "\(shown) +\(names.count - 3)" : shown
    }
}

/// One voice's turns on the meeting's time axis, each at least a point wide
/// so a short turn still shows.
struct VoiceTurnsStrip: View {
    let turns: [ClosedRange<TimeInterval>]
    let axis: MeetingVoiceTable.Axis
    let tint: VoiceCast.Tint
    /// Where along the strip the user clicked, from 0 to 1; nil draws a passive strip.
    var onTap: ((Double) -> Void)?
    var onActivate: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let onTap {
            GeometryReader { proxy in
                strip
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard proxy.size.width > 0 else { return }
                        onTap(min(1, max(0, location.x / proxy.size.width)))
                    }
            }
            .frame(height: 18)
            .help("Play the turn you click")
            .accessibilityElement()
            .accessibilityLabel(L10n.text("Turns"))
            .accessibilityValue(turns.count.formatted())
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onActivate?() }
        } else {
            strip
                .accessibilityElement()
                .accessibilityLabel(L10n.text("Turns"))
                .accessibilityValue(turns.count.formatted())
        }
    }

    private var strip: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(PVDesign.line))
            let shading = context.resolve(
                GraphicsContext.Shading.color(VoicePalette.color(tint, colorScheme: colorScheme)))
            var path = Path()
            for turn in turns {
                let left = (axis.fraction(at: turn.lowerBound) * size.width).rounded(.down)
                let right = max(left + 1, (axis.fraction(at: turn.upperBound) * size.width).rounded(.up))
                path.addRect(CGRect(x: left, y: 0, width: right - left, height: size.height))
            }
            context.fill(path, with: shading)
        }
        .frame(height: 6)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }
}

private struct TrailingWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A 28 pt table row under a hairline.
private struct VoicesTableRowShape: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(height: 28)
            .overlay(alignment: .top) {
                Rectangle().fill(PVDesign.line).frame(height: 1)
            }
    }
}
