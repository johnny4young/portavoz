import AppKit
import Foundation
import IntelligenceKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// The live-assist surfaces as standalone views, keeping the
/// already-large `RecordingView` inside its size budget.

/// Pre-meeting objectives with live check-off. Manual toggling is always
/// available; the sparkle marks a check the Apuntador made from the
/// conversation (opt-in, never unchecks).
struct RecordingObjectivesPanel: View {
    @Bindable var controller: RecordingController

    var body: some View {
        let isDraftEmpty = controller.drafts.objective.trimmingCharacters(in: .whitespaces).isEmpty
        // The Objectives tab names the list; interview mode says so in its count line.
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 6) {
                TextField("Add an objective…", text: $controller.drafts.objective)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                    .accessibilityIdentifier("recording-objective-field")
                Button(action: add) {
                    Image(systemName: "plus.circle.fill").imageScale(.large)
                }
                .buttonStyle(.plain)
                .foregroundStyle(
                    isDraftEmpty
                        ? AnyShapeStyle(.ink3) : AnyShapeStyle(PVDesign.accent))
                .disabled(isDraftEmpty)
                .accessibilityLabel(L10n.text("Add objective (⏎)"))
                .accessibilityIdentifier("recording-objective-add")
                .help(L10n.text("Add objective (⏎)"))
            }
            ForEach(controller.objectives.objectives) { objective in
                objectiveRow(objective)
            }
            if let issue = controller.objectives.admissionIssue {
                Text(objectiveIssue(issue))
                    .font(.caption2)
                    .cautionText()
                    .accessibilityIdentifier("recording-objective-limit")
            }
            if controller.interviewAssist.isEnabled {
                Text(L10n.format(
                    "%d of %d interview objectives",
                    controller.objectives.objectives.count,
                    RecordingObjectivesModel.maximumObjectives))
                    .font(.caption2)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("recording-interview-objective-count")
            }
            if controller.objectives.objectives.isEmpty {
                // One-line UI help text.
                // swiftlint:disable:next line_length
                Text("What should this meeting achieve? Objectives get checked off as the conversation covers them, and the summary reports what stayed open.")
                    .font(.caption2)
                    .foregroundStyle(.ink3)
            }
        }
        .disabled(controller.inputPersistence.isSaving || controller.inputPersistence.hasFailure)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-objectives-panel")
    }

    private func objectiveRow(
        _ objective: RecordingObjectivesModel.LiveObjective
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Button {
                controller.toggleObjective(objective.id)
            } label: {
                Image(systemName: objective.checkedAt == nil
                    ? "circle" : PVSymbol.success)
                    .foregroundStyle(objective.checkedAt == nil
                        ? AnyShapeStyle(.ink3) : AnyShapeStyle(PVDesign.accent))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Toggle objective"))
            .accessibilityIdentifier("recording-objective-toggle")
            Text(objective.text)
                .font(.callout)
                .strikethrough(objective.checkedAt != nil)
                .foregroundStyle(objective.checkedAt == nil
                    ? AnyShapeStyle(.primary) : AnyShapeStyle(.ink3))
            if objective.checkedByModel {
                Image(systemName: PVSymbol.generate)
                    .font(.caption2)
                    .foregroundStyle(PVDesign.green)
                    .help(L10n.text("Checked off by Apuntador"))
            }
            Spacer(minLength: 2)
            Button {
                controller.removeObjective(objective.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.ink3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Remove objective"))
            .help(L10n.text("Remove objective"))
            .accessibilityIdentifier("recording-objective-remove-\(objective.id.uuidString)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(objective.text)
        .accessibilityIdentifier(
            "recording-objective-text-\(objective.id.uuidString)")
        .id(objective.id)
    }

    private func add() {
        controller.addObjective(controller.drafts.objective)
    }

    private func objectiveIssue(
        _ issue: RecordingObjectivesModel.AdmissionIssue
    ) -> String {
        switch issue {
        case .tooLong:
            L10n.format(
                "Keep each objective to %d characters or fewer.",
                RecordingObjectivesModel.maximumObjectiveCharacters)
        case .limitReached:
            L10n.format(
                "This recording supports up to %d objectives.",
                RecordingObjectivesModel.maximumObjectives)
        }
    }
}

/// Transparent, inert proactive coaching from two declared local signals.
/// The view can only disclose or dismiss cards; it owns no generation,
/// navigation, persistence, or external-effect action.
struct RecordingProactiveAssistView: View {
    @Bindable var controller: RecordingController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(L10n.text("Proactive help"), systemImage: PVSymbol.proactive)
                    .font(.headline)
                    .accessibilityIdentifier("recording-proactive-panel")
                Spacer()
                Text(controller.proactiveAssist.isPaused
                    ? L10n.text("Paused") : L10n.text("Watching local signals"))
                    .font(.caption2)
                    .foregroundStyle(.ink3)
                    .accessibilityIdentifier("recording-proactive-status")
                Button {
                    controller.setProactiveAssistPaused(
                        !controller.proactiveAssist.isPaused)
                } label: {
                    Label(
                        L10n.text(controller.proactiveAssist.isPaused
                            ? "Resume proactive help" : "Pause proactive help"),
                        systemImage: controller.proactiveAssist.isPaused
                            ? "play.circle" : "pause.circle")
                }
                .controlSize(.small)
                .accessibilityIdentifier("recording-proactive-pause")
                .accessibilityValue(controller.proactiveAssist.isPaused
                    ? L10n.text("Paused") : L10n.text("Watching local signals"))
            }
            if controller.proactiveAssist.suggestions.isEmpty {
                Text("Suggestions appear only from open objectives or measured recent talk balance.")
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(controller.proactiveAssist.suggestions.reversed()) { suggestion in
                    suggestionCard(suggestion)
                }
            }
            Label(
                L10n.text("Local signals only · no model, Web request, or automatic action"),
                systemImage: PVSymbol.privacy)
                .font(.caption2)
                .foregroundStyle(.ink3)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pvCardSurface()
    }

    private func suggestionCard(
        _ suggestion: ProactiveAssistSuggestion
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(title(for: suggestion), systemImage: icon(for: suggestion))
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 4)
                Button {
                    controller.dismissProactiveSuggestion(suggestion.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Dismiss suggestion"))
                .accessibilityIdentifier(
                    "recording-proactive-dismiss-\(suggestion.id.uuidString)")
            }
            Text(message(for: suggestion))
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(PVFont.timeCoded(source(for: suggestion), time: range(suggestion.evidence), style: .caption2))
                .font(.caption2)
                .foregroundStyle(.ink3)
                .accessibilityIdentifier(
                    "recording-proactive-source-\(suggestion.id.uuidString)")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PVDesign.ink.opacity(PVDesign.offerTint), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(PVDesign.ink.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(
            "recording-proactive-suggestion-\(suggestion.kind.rawValue)")
    }

    private func title(for suggestion: ProactiveAssistSuggestion) -> String {
        switch suggestion.kind {
        case .openObjective:
            L10n.text("Bring this objective back")
        case .talkBalance:
            L10n.text("Invite another voice in")
        }
    }

    private func icon(for suggestion: ProactiveAssistSuggestion) -> String {
        switch suggestion.kind {
        case .openObjective: "target"
        case .talkBalance: "person.2.wave.2"
        }
    }

    private func message(for suggestion: ProactiveAssistSuggestion) -> String {
        switch suggestion.kind {
        case .openObjective:
            suggestion.objective?.text ?? ""
        case .talkBalance:
            L10n.format(
                "You spoke %d%% of the recent measured window.",
                Int(((suggestion.measuredUserFraction ?? 0) * 100).rounded()))
        }
    }

    private func source(for suggestion: ProactiveAssistSuggestion) -> String {
        let evidence = suggestion.evidence
        if suggestion.objective != nil {
            return L10n.format(
                "Source: your open objective + %d closed turns · %@",
                evidence.segmentIDs.count,
                range(evidence))
        }
        return L10n.format(
            "Source: %d recent closed turns · %@",
            evidence.segmentIDs.count,
            range(evidence))
    }

    private func range(_ evidence: ProactiveAssistEvidence) -> String {
        "\(ClockFormat.mmss(evidence.startTime))–\(ClockFormat.mmss(evidence.endTime))"
    }

}

/// The next-question sibling of the catch-up card: same lifecycle, same
/// honesty about capability, dismiss as the only other action.
struct RecordingNextQuestionCard: View {
    let state: RecordingNextQuestionModel.State
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L10n.text("Suggest a question"), systemImage: "lightbulb")
                    .font(.headline)
                    .accessibilityIdentifier("recording-next-question-panel")
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Dismiss suggestion"))
                .accessibilityIdentifier("recording-next-question-dismiss")
            }
            switch state {
            case .generating:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("Thinking of a good question…"))
                        .foregroundStyle(.ink3)
                }
            case .ready(let suggestion):
                MarkdownText(text: suggestion)
                    .font(.callout)
            case .unavailable(let reason):
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pvCardSurface()
    }
}

/// Rolling talk-time balance: your share of the last five
/// minutes as an amber fill. Pure math over closed captions — measured,
/// not judged — with a soft emphasis only when you carry most of the
/// conversation on solid evidence.
///
/// It reads the captions itself, so caption updates stay out of the recording
/// bar's body.
struct RecordingTalkBalanceCue: View {
    let controller: RecordingController
    static let spacing: CGFloat = 10
    static let minimumBar: CGFloat = 60
    static let labelFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let readingFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    /// Its narrowest bar at its widest reading, for the footer to leave free.
    static var minimumWidth: CGFloat {
        PVTextMetrics.width(L10n.text("Talk balance"), labelFont) + 2 * spacing + minimumBar
            + PVTextMetrics.width(reading(100), readingFont)
    }

    static func reading(_ percent: Int) -> String {
        L10n.format("you %d%% · listening %d%%", percent, 100 - percent)
    }

    var body: some View {
        if let balance = LiveTalkTimePolicy.balance(controller.captions) {
            let percent = Int((balance.meFraction * 100).rounded())
            HStack(spacing: Self.spacing) {
                Text("Talk balance")
                    .font(Font(Self.labelFont))
                    .foregroundStyle(PVDesign.ink2)
                    .lineLimit(1)
                    .fixedSize()
                LevelTrackBar(
                    fraction: balance.meFraction,
                    fill: VoicePalette.me.opacity(balance.isNotable ? 1 : 0.55),
                    track: PVDesign.line2)
                    .frame(minWidth: Self.minimumBar, maxWidth: 200)
                Text(Self.reading(percent))
                    .font(Font(Self.readingFont))
                    .foregroundStyle(PVDesign.ink3)
                    .lineLimit(1)
                    .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("recording-talk-balance")
            .accessibilityLabel(L10n.text("Talk balance"))
            .accessibilityValue("\(percent)%")
            .help(L10n.format(
                "You spoke %d%% of the last five minutes.", percent))
        }
    }
}
