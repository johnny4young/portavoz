import AppKit
import ApplicationKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Proactive pre-meeting banner (M13b, closes the brief loop): a small
/// always-on-top, NON-ACTIVATING panel a few minutes before the next
/// calendar meeting — "starts in 5 min", one click starts the linked
/// recording. No notification permission needed (it's a floating panel,
/// same approach as the recording HUD); calendar access is the only gate.
@MainActor
final class MeetingReminderController {
    private var loop: Task<Void, Never>?
    private var reminded: Set<String> = []
    private var panel: NSPanel?
    private weak var services: AppServices?

    /// Checks every minute; the application workflow selects a typed notice.
    /// One banner per event per app session — dismissing it never re-nags.
    func start(services: AppServices) {
        guard loop == nil else { return }
        self.services = services
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    var isShowingBanner: Bool { panel != nil }

    private func check() async {
        guard let notice = await services?.nextMeetingReminder(
            alreadyReminded: reminded
        ) else { return }
        reminded.insert(notice.event.id)
        show(notice)
    }

    private func show(_ notice: MeetingReminderNotice) {
        close()
        let content = ReminderBannerView(
            event: notice.event,
            minutesLeft: notice.minutesUntilStart,
            onRecord: { [weak self] in
                self?.services?.presentRecording(for: notice.event)
                self?.close()
            },
            onDismiss: { [weak self] in self?.close() })

        let panel = ReminderPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 64),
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
            panel.setFrameOrigin(NSPoint(x: frame.maxX - 396, y: frame.maxY - 80))
        }
        panel.orderFrontRegardless()
        self.panel = panel

        // The banner is a nudge, not a modal: it leaves on its own once the
        // meeting is underway.
        Task { [weak self, weak panel] in
            try? await Task.sleep(for: .seconds(180))
            if let self, self.panel === panel { self.close() }
        }
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Borderless panels refuse key status by default; the banner needs it so
/// its buttons land clicks without activating the app over the meeting.
private final class ReminderPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct ReminderBannerView: View {
    let event: UpcomingEvent
    let minutesLeft: Int
    let onRecord: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "calendar.badge.clock")
                .font(.title3)
                .foregroundStyle(PVDesign.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text("Starts in \(minutesLeft) min")
                    .font(.caption)
                    .foregroundStyle(.ink3)
            }
            .overlay { FloatingPanelDragHandle(identifier: "meeting-reminder-drag-handle") }
            Spacer(minLength: 8)
            Button(action: onRecord) {
                Label("Record this meeting", systemImage: PVSymbol.record)
                    .font(.caption)
            }
            .buttonStyle(.pvPrimary)
            .controlSize(.small)
            .accessibilityIdentifier("meeting-reminder-record")
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.ink3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Dismiss reminder"))
            .accessibilityIdentifier("meeting-reminder-dismiss")
            .help("Dismiss this reminder for this meeting")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 380)
        .pvFloatingPanelSurface(cornerRadius: 12, material: .ultraThinMaterial)
    }
}
