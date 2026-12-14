import AppKit
import SwiftUI

/// The live recording's control row: the Recording kicker, then Translate,
/// Catch me up and More. Its labels give way to glyphs before anything wraps.
struct RecordingToolbar: View {
    let controller: RecordingController
    var proEntitlement: ProEntitlementModel?
    let onCompact: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            RecordingKicker(startedAt: controller.startedAt)
                .fixedSize()
            Spacer(minLength: 12)
            ViewThatFits(in: .horizontal) {
                secondaryControls
                    .fixedSize(horizontal: true, vertical: false)
                secondaryControls
                    .labelStyle(.iconOnly)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    @ViewBuilder
    private var secondaryControls: some View {
        HStack(spacing: 12) {
            Picker("Translate", selection: translationBinding) {
                Text("No translation").tag(String?.none)
                Text("→ Spanish").tag(String?.some("es"))
                Text("→ English").tag(String?.some("en"))
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .controlSize(.small)
            .help(L10n.text(
                "Show an English or Spanish translation below each spoken caption."))
            .accessibilityIdentifier("recording-translation-picker")
            .accessibilityHint(L10n.text(
                "Show an English or Spanish translation below each spoken caption."))
            Button {
                guard proEntitlement?.requestAccess(
                    to: .liveApuntador,
                    meetingID: controller.meetingID) ?? true else { return }
                controller.requestCatchUp()
            } label: {
                Label(L10n.text("Catch me up"), systemImage: PVSymbol.history)
            }
            .controlSize(.small)
            .help(L10n.text(
                "Recap the last few minutes"))
            .accessibilityIdentifier("recording-catch-up")
            .accessibilityHint(L10n.text(
                "Recap the last few minutes"))
            RecordingMoreMenu(
                controller: controller,
                proEntitlement: proEntitlement,
                onCompact: onCompact)
        }
    }

    private var translationBinding: Binding<String?> {
        Binding(
            get: { controller.translationTarget },
            set: { target in
                if target != nil {
                    guard proEntitlement?.requestAccess(
                        to: .liveTranslation,
                        meetingID: controller.meetingID) ?? true else { return }
                }
                controller.translationTarget = target
            }
        )
    }
}

/// "● RECORDING" in the colour of the present. The dot's timeline lives in an
/// overlay of a fixed frame, so its blink never re-measures the row.
struct RecordingKicker: View {
    let startedAt: Date
    var identifier = "recording-kicker"

    var body: some View {
        HStack(spacing: 8) {
            Color.clear
                .frame(width: 8, height: 8)
                .overlay { RecordingKickerDot(startedAt: startedAt) }
            Text("Recording")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.5)
                .textCase(.uppercase)
                .foregroundStyle(PVDesign.now)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}

private struct RecordingKickerDot: View {
    let startedAt: Date

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            RecordingLiveDot(
                elapsed: Int(context.date.timeIntervalSince(startedAt)),
                diameter: 8,
                easing: .easeInOut(duration: 0.6))
        }
    }
}

/// The live recording dot: it blinks each second and holds solid under Reduce Motion.
struct RecordingLiveDot: View {
    let elapsed: Int
    let diameter: CGFloat
    var easing: Animation?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(PVDesign.now)
            .frame(width: diameter, height: diameter)
            .opacity(Self.opacity(elapsed: elapsed, reduceMotion: reduceMotion))
            .pvAnimation(easing, value: elapsed)
    }

    nonisolated static func opacity(elapsed: Int, reduceMotion: Bool) -> Double {
        reduceMotion || elapsed.isMultiple(of: 2) ? 1 : 0.35
    }
}

/// The stage's status line: your share of the last five minutes, then your
/// microphone's mute control and level, its name, call-safe capture and the language.
struct RecordingStageFooter: View {
    let controller: RecordingController
    /// Changes only on resize, so captions never re-render the footer through it.
    @State private var width: CGFloat = 0

    var body: some View {
        HStack(spacing: Metrics.spacing) {
            RecordingTalkBalanceCue(controller: controller)
            Spacer(minLength: Metrics.spacerMinimum)
            HStack(spacing: Metrics.groupSpacing) {
                RecordingLevelMeter(controller: controller)
                RecordingCaptureFacts(model: controller.captureFacts, width: Metrics.factsWidth(footer: width))
            }
        }
        .frame(height: 40)
        .padding(.horizontal, Metrics.padding)
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width = $0 }
        .overlay(alignment: .top) {
            Rectangle().fill(PVDesign.line).frame(height: 1)
        }
    }

    /// The facts take what the talk balance leaves at its narrowest bar; each
    /// view owns the fonts and spacing measured here (the D665 pattern).
    @MainActor
    enum Metrics {
        static let padding: CGFloat = 20
        static let spacing: CGFloat = 16
        static let spacerMinimum: CGFloat = 12
        static let groupSpacing: CGFloat = 8

        static func factsWidth(footer: CGFloat) -> CGFloat {
            footer - 2 * padding - RecordingTalkBalanceCue.minimumWidth - 2 * spacing - spacerMinimum
                - RecordingLevelMeter.width - groupSpacing
        }
    }
}

/// Input, call-safe capture and language: the widest set that fits, dropping
/// call-safe first, then the language. Nothing is truncated.
private struct RecordingCaptureFacts: View {
    let model: RecordingCaptureFactsModel
    let width: CGFloat

    static let font = NSFont.systemFont(ofSize: 12)
    static let spacing: CGFloat = 6

    var body: some View {
        let facts = RecordingCaptureFact.fitting(
            RecordingCaptureFact.all(
                input: model.inputName, callSafe: model.isCallSafe, language: model.languageLabel),
            width: width,
            separator: PVTextMetrics.width("·", Self.font) + 2 * Self.spacing
        ) { PVTextMetrics.width($0, Self.font) }
        HStack(spacing: Self.spacing) {
            ForEach(facts, id: \.kind) { fact in
                if fact.kind != facts.first?.kind {
                    Text(verbatim: "·").accessibilityHidden(true)
                }
                fact.label
            }
        }
        .font(Font(Self.font))
        .foregroundStyle(.ink3)
        .lineLimit(1)
        .fixedSize()
    }
}

/// Mute control and level track. Neither reads the 20 Hz level: a change in
/// this body would re-measure the row around it.
private struct RecordingLevelMeter: View {
    let controller: RecordingController
    /// The board names the input beside its glyph, so the level keeps a short track.
    static let track: CGFloat = 48
    static let glyph: CGFloat = 16
    static let spacing: CGFloat = 6
    static let width = glyph + spacing + track

    var body: some View {
        HStack(spacing: Self.spacing) {
            Button {
                controller.setMicMuted(!controller.micMuted)
            } label: {
                Image(
                    systemName: controller.micMuted
                        ? "mic.slash.fill" : (controller.micLevelLow ? "mic.fill" : "mic")
                )
                .foregroundStyle(
                    controller.micMuted || controller.micLevelLow ? PVDesign.caution : PVDesign.ink3)
                .font(.caption)
                .frame(width: Self.glyph)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text(controller.micMuted
                ? "Your mic is muted for Portavoz" : "Mute your mic for Portavoz"))
            .accessibilityIdentifier("recording-mute-mic")
            .help(L10n.text(controller.micMuted
                    ? "Your mic is muted for Portavoz" : "Mute your mic for Portavoz"))
            Capsule()
                .fill(PVDesign.line)
                .frame(width: Self.track, height: 5)
                .overlay { RecordingLevelMeterFill(controller: controller) }
                .opacity(controller.micMuted ? 0.4 : 1)
        }
    }
}

/// The only reader of the 20 Hz level. It lives in an overlay, with its
/// animation inside, so each sample redraws the fill and nothing else.
private struct RecordingLevelMeterFill: View {
    let controller: RecordingController

    var body: some View {
        LevelBarFill(
            fraction: controller.micMuted
                ? 0 : LevelBarFill.fraction(forLevel: controller.micLevel))
            .fill(controller.micLevelLow ? PVDesign.ink3 : VoicePalette.me)
            .pvAnimation(.easeOut(duration: 0.15), value: controller.micLevel)
    }
}

/// The rest of the bar's actions live in one panel. It reads only the two
/// opt-in flags, so caption updates that re-render the bar never rebuild it
/// under the pointer, and its switches show their state plainly.
private struct RecordingMoreMenu: View {
    private enum TimelineCopyFeedback {
        case idle
        case copied
        case empty
    }

    let controller: RecordingController
    var proEntitlement: ProEntitlementModel?
    let onCompact: () -> Void

    @State private var showsPanel = false
    @State private var timelineCopyFeedback: TimelineCopyFeedback = .idle
    @State private var feedbackResetTask: Task<Void, Never>?

    var body: some View {
        Button {
            showsPanel.toggle()
        } label: {
            Label(L10n.text("More"), systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
        }
        .controlSize(.small)
        .help(L10n.text("Proactive help, interview mode, a suggested question and the mini panel"))
        .accessibilityIdentifier("recording-more")
        .popover(isPresented: $showsPanel, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: proactiveAssistBinding) {
                    Label(L10n.text("Proactive"), systemImage: PVSymbol.proactive)
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("recording-proactive-assist")
                Toggle(isOn: interviewAssistBinding) {
                    Label(L10n.text("Interview"), systemImage: "person.crop.rectangle.stack")
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("recording-interview-assist")
                Divider()
                Button {
                    showsPanel = false
                    guard proEntitlement?.requestAccess(
                        to: .liveApuntador,
                        meetingID: controller.meetingID) ?? true else { return }
                    controller.requestNextQuestion()
                } label: {
                    Label(L10n.text("Suggest a question"), systemImage: "lightbulb")
                }
                .accessibilityIdentifier("recording-next-question")
                Button {
                    copyTimelineSoFar()
                } label: {
                    Label(timelineCopyLabel, systemImage: timelineCopySymbol)
                }
                .accessibilityIdentifier("recording-copy-timeline-so-far")
                Button {
                    showsPanel = false
                    onCompact()
                } label: {
                    Label(L10n.text("Floating mini panel"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .accessibilityIdentifier("recording-hud")
            }
            .controlSize(.small)
            .padding(14)
            .frame(width: 260, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("recording-more-panel")
        }
        .onChange(of: showsPanel) { _, presented in
            if !presented {
                resetCopyFeedback()
            }
        }
        .onDisappear {
            resetCopyFeedback()
        }
    }

    private var timelineCopyLabel: String {
        switch timelineCopyFeedback {
        case .idle: L10n.text("Copy timeline so far")
        case .copied: L10n.text("Timeline copied")
        case .empty: L10n.text("Nothing to copy yet")
        }
    }

    private var timelineCopySymbol: String {
        switch timelineCopyFeedback {
        case .idle, .empty: "doc.on.doc"
        case .copied: "checkmark"
        }
    }

    private func copyTimelineSoFar() {
        let copied = controller.copyLiveTimelineToPasteboard()
        timelineCopyFeedback = copied ? .copied : .empty
        feedbackResetTask?.cancel()
        feedbackResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            timelineCopyFeedback = .idle
            feedbackResetTask = nil
        }
    }

    private func resetCopyFeedback() {
        feedbackResetTask?.cancel()
        feedbackResetTask = nil
        timelineCopyFeedback = .idle
    }

    private var interviewAssistBinding: Binding<Bool> {
        Binding(
            get: { controller.interviewAssist.isEnabled },
            set: { enabled in
                if enabled {
                    guard proEntitlement?.requestAccess(
                        to: .liveApuntador,
                        meetingID: controller.meetingID) ?? true else { return }
                }
                controller.interviewAssist.setEnabled(enabled, captions: controller.captions)
            })
    }

    private var proactiveAssistBinding: Binding<Bool> {
        Binding(
            get: { controller.proactiveAssist.isEnabled },
            set: { enabled in
                if enabled {
                    guard proEntitlement?.requestAccess(
                        to: .liveApuntador,
                        meetingID: controller.meetingID) ?? true else { return }
                }
                controller.setProactiveAssistEnabled(enabled)
            })
    }
}

private extension RecordingCaptureFact {
    @ViewBuilder
    var label: some View {
        let label = Text(text).accessibilityIdentifier(identifier)
        if kind == .callSafe {
            label.help(L10n.text(
                // swiftlint:disable:next line_length
                "Portavoz leaves macOS voice processing to your meeting app and never enables call-audio ducking while it records. Duplicate speaker bleed is removed from the transcript after capture."))
        } else {
            label
        }
    }
}
