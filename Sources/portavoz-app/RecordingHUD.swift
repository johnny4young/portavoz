import AppKit
import IntelligenceKit
import PortavozCore
import SwiftUI

/// Floating compact HUD for recording (GAPS #4): a small always-on-top,
/// NON-ACTIVATING panel with the timer, the latest caption, the mic meter
/// and Stop — recording stays visible without the full window covering the
/// meeting you're attending. Clicks never steal focus from Zoom/Meet.
@MainActor
final class RecordingHUDController {
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []
    private let memory = RecordingHUDFrameMemory()
    /// Where the panel is pinned: the user's last drop, else top-right.
    private var anchor: RecordingHUDAnchor?

    var isVisible: Bool { panel != nil }

    static let width: CGFloat = 448
    private static let baseHeight: CGFloat = 88
    private static let maxHeight: CGFloat = 340

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func show(content: some View) {
        guard panel == nil else { return }
        let panel = HUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.baseHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.level = UITestWindowPlacement.floatingPanelLevel()
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Only the handle moves it, so every move is a drop the anchor records.
        panel.isMovableByWindowBackground = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        // Keep live Apuntador answers and notes private when sharing screen.
        panel.sharingType = .none
        let hosting = NSHostingView(rootView: Self.wrapHUDContent(content))
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.panel = panel
        if let main = NSScreen.main?.visibleFrame {
            anchor = memory.anchor ?? RecordingHUDPlacement.defaultAnchor(size: panel.frame.size, in: main)
        }
        place(height: panel.frame.height)
        panel.orderFrontRegardless()
        observe(panel)
    }

    static func wrapHUDContent(_ content: some View) -> AnyView {
        AnyView(
            content
                .portavozLocalized()
                .portavozSurfaceAppearance()
                .tint(PVDesign.controlTint))
    }

    /// Remembers only the user's drops; display changes re-place the panel
    /// from the remembered anchor without overwriting it.
    private func observe(_ panel: NSPanel) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .floatingPanelDragEnded, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rememberDrop() }
        })
        observers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                self.place(height: panel.frame.height)
            }
        })
    }

    private func rememberDrop() {
        guard let panel, let main = NSScreen.main?.visibleFrame else { return }
        let visible = RecordingHUDPlacement.screen(
            for: panel.frame, among: NSScreen.screens.map(\.visibleFrame)) ?? main
        let dropped = RecordingHUDPlacement.clamped(panel.frame, into: visible)
        let anchor = RecordingHUDAnchor(dropped: dropped, in: visible)
        self.anchor = anchor
        memory.anchor = anchor
        place(height: panel.frame.height)
    }

    /// Lays the panel out at `height` from its anchor, clamped on-screen.
    private func place(height: CGFloat) {
        guard let panel, let main = NSScreen.main?.visibleFrame else { return }
        let frame = RecordingHUDPlacement.frame(
            anchor: anchor,
            size: NSSize(width: panel.frame.width, height: height),
            screens: NSScreen.screens.map(\.visibleFrame),
            main: main)
        if frame != panel.frame { panel.setFrame(frame, display: true, animate: false) }
    }

    /// Resizes the HUD to fit its content, growing away from the anchored
    /// edge: dropped in the lower half it grows UPWARD, otherwise downward, so
    /// the newest caption stays visible. Clamped in height so a long caption
    /// can't run off-screen.
    func setContentHeight(_ height: CGFloat) {
        guard let panel else { return }
        let clamped = max(Self.baseHeight, min(Self.maxHeight, height))
        guard abs(clamped - panel.frame.height) > 0.5 else { return }
        place(height: clamped)
    }

    func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Borderless panels refuse key status by default; the HUD needs it so its
/// buttons land clicks (the `.nonactivatingPanel` mask still keeps the
/// meeting app frontmost).
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The HUD's content: the clock, who is speaking beside a mini strip, Note,
/// Return and Stop, then the latest caption and the mic meter. Auto-expands
/// back to the window as soon as the recording leaves the `.recording`
/// phase, so processing/errors are never hidden in a mini panel.
struct RecordingHUDView: View {
    let controller: RecordingController
    let onExpand: () -> Void
    let onStop: () -> Void
    /// The panel resizes to this content height so a long, unbroken caption
    /// grows the HUD (up to a cap) instead of clipping — see `captionLineCap`.
    var onHeight: (CGFloat) -> Void = { _ in }

    /// How many lines a single ongoing utterance may grow the HUD to before it
    /// stops growing and shows only the newest lines (head truncation). A pause
    /// or a new speaker starts a fresh coalesced line, resetting it to one.
    private let captionLineCap = 6

    private enum TimelineCopyFeedback {
        case idle
        case copied
        case empty
    }

    @State private var showsNote = false
    @State private var timelineCopyFeedback: TimelineCopyFeedback = .idle
    @State private var timelineCopyResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Color.clear
                            .frame(width: 8, height: 8)
                            .overlay {
                                TimelineView(.periodic(from: controller.startedAt, by: 1)) { context in
                                    RecordingLiveDot(
                                        elapsed: Int(context.date.timeIntervalSince(controller.startedAt)), diameter: 8)
                                }
                            }
                        ElapsedClockText(
                            startedAt: controller.startedAt, style: .clock(size: 19), identifier: "recording-hud-clock")
                    }
                    RecordingHUDSpeaker(controller: controller)
                    Spacer(minLength: 0)
                }
                // The clock and speaker row moves the panel; its buttons stay clickable.
                .overlay { FloatingPanelDragHandle(identifier: "recording-hud-drag-handle") }
                hudButton(
                    systemImage: "pencil", label: L10n.text("Add a note…"), identifier: "recording-hud-note",
                    fill: showsNote ? PVDesign.line2 : PVDesign.line
                ) { showsNote.toggle() }
                hudButton(
                    systemImage: timelineCopyFeedback == .copied ? "checkmark" : "doc.on.doc",
                    label: hudTimelineCopyLabel,
                    identifier: "recording-hud-copy-timeline",
                    fill: timelineCopyFeedback == .copied ? PVDesign.green.opacity(0.18) : PVDesign.line,
                    foreground: timelineCopyFeedback == .copied ? PVDesign.green : PVDesign.ink
                ) { copyHUDTimeline() }
                hudButton(
                    systemImage: "arrow.up.left.and.arrow.down.right", label: L10n.text("Return to the full window"),
                    identifier: "recording-hud-expand", fill: PVDesign.line, action: onExpand)
                hudButton(
                    systemImage: PVSymbol.stop, label: L10n.text("Stop recording"), identifier: "recording-hud-stop",
                    fill: PVDesign.now, foreground: PVDesign.onNow, action: onStop)
            }
            VStack(alignment: .leading, spacing: 6) {
                if controller.isDiskFull {
                    PVStatusLabel(
                        L10n.text("Disk full. Stop now to keep what was recorded."),
                        status: .error)
                        .font(.caption2.weight(.semibold))
                        .accessibilityIdentifier("recording-hud-disk-space")
                } else if let minutes = controller.lowDiskSpaceMinutes {
                    PVStatusLabel(
                        minutes > 0
                            ? L10n.format("Low disk space — about %d min left.", minutes)
                            : L10n.text("Disk space is running low for recording."),
                        status: .warning)
                        .font(.caption2.weight(.semibold))
                        .accessibilityIdentifier("recording-hud-disk-space")
                }
                if controller.microphoneCaptureFailed {
                    Label(L10n.text("Microphone capture failed. Stop and start a new recording."),
                          systemImage: "mic.slash.fill")
                        .foregroundStyle(PVDesign.caution)
                        .accessibilityIdentifier("recording-hud-microphone-capture-failure")
                }
                if case .asking(let secondsUntilStop) = controller.callEnd {
                    Label(
                        L10n.format(
                            "Call ended? Stopping in %@",
                            Duration.seconds(secondsUntilStop).formatted(.time(pattern: .minuteSecond))),
                        systemImage: PVSymbol.warning)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PVDesign.caution)
                        .accessibilityIdentifier("recording-hud-call-ended")
                }
                if controller.systemCaptureHealth != .healthy,
                   controller.systemCaptureHealth != .diskFull {
                    PVStatusLabel(hudCaptureHealthMessage, status: controller.systemCaptureHealth.status)
                        .font(.caption2.weight(.semibold))
                    .accessibilityIdentifier("recording-hud-system-capture-health")
                }
                if showsNote {
                    RecordingNoteField(controller: controller, showsQuickMarkers: true, enableShortcuts: false)
                }
                hudAssistDrawer
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(controller.captions.last?.text ?? "…")
                            .pvScaledFont(size: 12, relativeTo: .callout)
                            .foregroundStyle(PVDesign.ink2)
                            // Grow with the current utterance, but keep the NEWEST words
                            // visible: past the cap, truncate the head (what was said
                            // earliest), never the tail (what's being said now).
                            .lineLimit(captionLineCap)
                            .truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if controller.translationTarget != nil,
                           let translated = latestHUDTranslation {
                            Text(translated)
                                .pvScaledFont(size: 11.5, weight: .medium, relativeTo: .caption)
                                .foregroundStyle(PVDesign.green)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("recording-hud-translation")
                        }
                    }
                    hudMeter
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 4)
            .overlay(alignment: .top) {
                Rectangle().fill(PVDesign.line).frame(height: 1).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: RecordingHUDController.width)
        .fixedSize(horizontal: false, vertical: true)
        .pvFloatingPanelSurface(cornerRadius: 20, material: .regularMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-hud-panel")
        .background(
            GeometryReader { geo in
                Color.clear
                    .onChange(of: geo.size.height) { _, height in onHeight(height) }
                    .onAppear { onHeight(geo.size.height) }
            }
        )
        .onChange(of: controller.phase) { _, phase in
            if phase != .recording { onExpand() }
        }
        // A saved note closes the field; a removal or an item added elsewhere mid-draft does not.
        .onChange(of: controller.contextItems.count) { old, new in
            if new > old, controller.drafts.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                showsNote = false
            }
        }
        .onDisappear {
            timelineCopyResetTask?.cancel()
            timelineCopyResetTask = nil
        }
    }

    private var hudTimelineCopyLabel: String {
        switch timelineCopyFeedback {
        case .idle: L10n.text("Copy timeline so far")
        case .copied: L10n.text("Timeline copied")
        case .empty: L10n.text("Nothing to copy yet")
        }
    }

    private func copyHUDTimeline() {
        let copied = controller.copyLiveTimelineToPasteboard()
        timelineCopyFeedback = copied ? .copied : .empty
        timelineCopyResetTask?.cancel()
        timelineCopyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            timelineCopyFeedback = .idle
            timelineCopyResetTask = nil
        }
    }

    private func hudButton(
        systemImage: String, label: String, identifier: String, fill: Color,
        foreground: Color = PVDesign.ink, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 28, height: 28)
                .background(fill, in: Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private var hudMeter: some View {
        Capsule()
            .fill(PVDesign.line)
            .frame(width: 44, height: 4)
            .overlay { RecordingHUDMeterFill(controller: controller) }
    }

    private var latestHUDTranslation: String? {
        for segment in controller.captions.suffix(4).reversed() {
            if let translated = controller.translations[segment.id] {
                return translated
            }
        }
        return nil
    }

    @ViewBuilder
    private var hudAssistDrawer: some View {
        if let card = activeHUDCompanionCard {
            hudCompanionCard(card)
        } else if let signal = controller.liveSignals.activeSignal {
            hudSignalBanner(signal)
        }
    }

    private var activeHUDCompanionCard: CompanionCard? {
        if let focused = CompanionCardWindow.focusCard(controller.companionCards) {
            return focused
        }
        guard let latest = controller.companionCards.last else { return nil }
        let elapsed = max(0, Date().timeIntervalSince(controller.startedAt))
        return elapsed - latest.askedAt <= 60 ? latest : nil
    }

    private func hudCompanionCard(_ card: CompanionCard) -> some View {
        let tint: Color = card.directed ? PVDesign.youInk : PVDesign.accent
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label(card.question, systemImage: PVSymbol.apuntador)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PVDesign.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !card.answer.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(card.answer, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption2)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(PVDesign.ink3)
                    .accessibilityLabel(L10n.text("Copy response"))
                    .accessibilityIdentifier("recording-hud-apuntador-copy")
                }
                Button {
                    controller.dismissCompanionCard(card.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PVDesign.ink3)
                .accessibilityLabel(L10n.text("Dismiss this card"))
                .accessibilityIdentifier("recording-hud-apuntador-dismiss")
            }
            if !card.answer.isEmpty {
                Text(card.answer)
                    .font(.caption)
                    .foregroundStyle(PVDesign.ink2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.24), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-hud-apuntador-card")
    }

    private func hudSignalBanner(_ signal: LiveProactiveSignal) -> some View {
        let tint = RecordingSignalPresentation.tint(for: signal.kind)
        return HStack(spacing: 8) {
            Image(systemName: RecordingSignalPresentation.symbol(for: signal.kind))
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(RecordingSignalPresentation.headline(for: signal))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PVDesign.ink)
                    .lineLimit(2)
                if let subtitle = RecordingSignalPresentation.subtitle(for: signal) {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(PVDesign.ink2)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle = RecordingSignalPresentation.actionLabel(for: signal) {
                Button(actionTitle) {
                    controller.acceptLiveProactiveSignal(signal)
                    if RecordingSignalPresentation.needsMainWindowExpansion(for: signal.kind) {
                        onExpand()
                    }
                }
                .buttonStyle(.pvSecondary)
                .controlSize(.mini)
                .disabled(controller.inputPersistence.isSaving || controller.inputPersistence.hasFailure)
                .accessibilityIdentifier("recording-hud-signal-action")
            }
            Button {
                controller.liveSignals.dismiss(signal.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(PVDesign.ink3)
            .accessibilityLabel(L10n.text("Dismiss signal"))
            .accessibilityIdentifier("recording-hud-signal-dismiss")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.24), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-hud-signal")
    }

    private var hudCaptureHealthMessage: String {
        if controller.shouldSuggestStopForRemoteOutage {
            return L10n.text("Call may have ended — stop recording")
        }
        return L10n.text(controller.systemCaptureHealth.compactStatusMessageKey)
    }

}

/// The only reader of the 20 Hz level in the HUD, behind an overlay so a
/// sample redraws the fill without rebuilding the panel.
private struct RecordingHUDMeterFill: View {
    let controller: RecordingController

    var body: some View {
        LevelBarFill(fraction: LevelBarFill.fraction(forLevel: controller.micLevel))
            .fill(controller.micLevelLow ? PVDesign.ink3 : VoicePalette.me)
    }
}
