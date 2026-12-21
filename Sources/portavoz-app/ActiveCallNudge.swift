import AppKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

enum ActiveCallNudgePreferences {
    static let enabledKey = "activeCallNudgeEnabled"

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: enabledKey) == nil { return true }
        return defaults.bool(forKey: enabledKey)
    }
}

enum ActiveCallCalendarMatcher {
    /// The calendar event the nudge names: underway or starting within the
    /// nudge window, handed to the next meeting near a back-to-back boundary,
    /// never one that already ended.
    static func matchingEvent(
        in events: [UpcomingEvent],
        at now: Date,
        window: CalendarEventMatchPolicy.Window = CalendarEventMatchPolicy.activeCallNudge
    ) -> UpcomingEvent? {
        CalendarEventMatchPolicy.matchingValues(
            in: events.map { CalendarEventMatchPolicy.Candidate($0) },
            at: now,
            window: window
        ).first
    }
}

/// Passive active-call detector and floating one-click banner. Watches Core
/// Audio's process-object list for meeting apps actively using the microphone
/// without reading audio samples or requiring calendar access.
@MainActor
final class ActiveCallNudgeController {
    private var loop: Task<Void, Never>?
    private var autoDismissTask: Task<Void, Never>?
    private var detector = ActiveCallDetector()
    private var panel: NSPanel?
    private var shownNudge: ActiveCallNudge?
    private weak var services: AppServices?
    private let signalSource: @MainActor () -> [ActiveCallSignal]
    private let autoDismissDelay: @Sendable () async throws -> Void

    init(
        signalSource: @escaping @MainActor () -> [ActiveCallSignal] = MeetingAppDetector.activeCallSignals,
        autoDismissDelay: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(120)) }
    ) {
        self.signalSource = signalSource
        self.autoDismissDelay = autoDismissDelay
    }

    func start(services: AppServices) {
        guard loop == nil else { return }
        self.services = services
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollOnce()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func pollOnce() async {
        guard let services else { return }
        let recording = services.recording
        let now = Date()
        let nudge = poll(
            enabled: ActiveCallNudgePreferences.isEnabled(in: services.defaults),
            isRecording: recording.phase == .recording || recording.phase == .preparing,
            canOffer: recording.canStart(services: services)
                && !services.meetingReminder.isShowingBanner,
            at: now)
        if let nudge {
            if shownNudge != nudge {
                let matchedEvent = await services.matchingActiveCalendarEvent(at: now)
                // Re-verify every guard after the async calendar read.
                guard !Task.isCancelled,
                      ActiveCallNudgePreferences.isEnabled(in: services.defaults),
                      !services.meetingReminder.isShowingBanner,
                      detector.activeNudge == nudge,
                      recording.canStart(services: services),
                      recording.phase != .recording,
                      recording.phase != .preparing
                else { return }
                show(nudge, matchedEvent: matchedEvent)
            }
        } else if panel != nil {
            close()
        }
    }

    /// One detection step. Signals are read even while recording so the
    /// detector keeps the recorded call suppressed after the recording stops.
    /// When `canOffer` is false the nudge is hidden, not dismissed, and comes
    /// back once Record can start and the calendar banner is gone.
    func poll(enabled: Bool, isRecording: Bool, canOffer: Bool, at now: Date) -> ActiveCallNudge? {
        guard enabled else {
            detector = ActiveCallDetector()
            return nil
        }
        let nudge = detector.observe(signals: signalSource(), isRecording: isRecording, at: now)
        return canOffer ? nudge : nil
    }

    func accept(at now: Date) {
        detector.recordAccepted(at: now)
        close()
    }

    func dismiss(at now: Date) {
        detector.dismiss(at: now)
        close()
    }

    private func show(_ nudge: ActiveCallNudge, matchedEvent: UpcomingEvent?) {
        close()
        shownNudge = nudge
        let content = ActiveCallBannerView(
            appName: nudge.appName,
            eventTitle: matchedEvent?.title,
            onRecord: { [weak self] in
                guard let self else { return }
                self.services?.presentRecording(for: matchedEvent, startInHUD: false)
                self.accept(at: Date())
            },
            onRecordHUD: { [weak self] in
                guard let self else { return }
                self.services?.presentRecording(for: matchedEvent, startInHUD: true)
                self.accept(at: Date())
            },
            onDismiss: { [weak self] in self?.dismiss(at: Date()) })

        let panel = ActiveCallBannerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.level = UITestWindowPlacement.floatingPanelLevel()
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.sharingType = .none
        panel.contentView = NSHostingView(
            rootView: AnyView(
                content
                    .portavozLocalized()
                    .portavozSurfaceAppearance()
                    .tint(PVDesign.controlTint)))
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.maxX - 436, y: frame.maxY - 84))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        armAutoDismiss(for: panel)
    }

    /// Dismisses only the banner it was armed for. A cancelled timer means the
    /// banner was hidden or replaced, which must not silence the call.
    @discardableResult
    func armAutoDismiss(for panel: AnyObject) -> Task<Void, Never> {
        autoDismissTask?.cancel()
        let delay = autoDismissDelay
        let task = Task { [weak self, weak panel] in
            do { try await delay() } catch { return }
            guard !Task.isCancelled, let self, let panel, self.panel === panel else { return }
            self.dismiss(at: Date())
        }
        autoDismissTask = task
        return task
    }

    private func close() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        panel?.orderOut(nil)
        panel = nil
        shownNudge = nil
    }
}

private final class ActiveCallBannerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct ActiveCallBannerView: View {
    let appName: String
    var eventTitle: String?
    let onRecord: () -> Void
    var onRecordHUD: (() -> Void)?
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "phone.badge.waveform.fill")
                .font(.title3)
                .foregroundStyle(PVDesign.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(eventTitle ?? L10n.format("Call in %@", appName))
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(eventTitle != nil
                    ? L10n.format("%@ · Record call?", appName)
                    : L10n.text("Record call?"))
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .lineLimit(1)
            }
            .overlay { FloatingPanelDragHandle(identifier: "active-call-drag-handle") }
            Spacer(minLength: 6)
            if let onRecordHUD {
                Button(action: onRecordHUD) {
                    Label(L10n.text("Mini-panel"), systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.caption)
                }
                .buttonStyle(.pvSecondary)
                .controlSize(.small)
                .accessibilityIdentifier("active-call-record-hud")
            }
            Button(action: onRecord) {
                Label("Record", systemImage: PVSymbol.record)
                    .font(.caption)
            }
            .buttonStyle(.pvPrimary)
            .controlSize(.small)
            .accessibilityIdentifier("active-call-record")
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.ink3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss call nudge")
            .accessibilityIdentifier("active-call-dismiss")
            .help("Dismiss call nudge")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 420)
        .pvFloatingPanelSurface(cornerRadius: 12, material: .ultraThinMaterial)
    }
}

/// Settings › General › Agenda: pre-meeting calendar banner and passive
/// active-call detection nudge.
struct SettingsAgendaSection: View {
    @AppStorage("meetingReminderMinutes") private var reminderMinutes = 5
    @AppStorage(ActiveCallNudgePreferences.enabledKey) private var activeCallNudgeEnabled = true

    var body: some View {
        Section("Agenda") {
            Picker("Remind me before meetings", selection: $reminderMinutes) {
                Text("Off").tag(0)
                Text("3 minutes before").tag(3)
                Text("5 minutes before").tag(5)
                Text("10 minutes before").tag(10)
            }
            .accessibilityIdentifier("settings-meeting-reminder")
            Text(
                // One-line UI help text.
                // swiftlint:disable:next line_length
                "A floating banner appears before your next calendar meeting — one click starts a recording linked to it. Needs calendar access."
            )
            .font(.caption)
            .foregroundStyle(.ink3)

            Toggle("Offer to record active calls", isOn: $activeCallNudgeEnabled)
                .accessibilityIdentifier("settings-active-call-nudge")
            Text(
                // One-line UI help text.
                // swiftlint:disable:next line_length
                "Shows a one-click banner when Zoom, Teams, Slack, or a browser call starts — even without a calendar event."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
        }
    }
}
