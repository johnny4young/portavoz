import AppKit
import SwiftUI

/// Borderless nonactivating floating panel used by pre-meeting and active-call
/// nudge banners so clicks land without stealing focus from an active call.
final class FloatingNudgePanel: NSPanel {
    override var canBecomeKey: Bool { true }

    @MainActor
    static func present<Content: View>(
        size: NSSize,
        topRightInset: CGFloat = 16,
        content: Content
    ) -> FloatingNudgePanel {
        let panel = FloatingNudgePanel(
            contentRect: NSRect(origin: .zero, size: size),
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
            panel.setFrameOrigin(NSPoint(
                x: frame.maxX - size.width - topRightInset,
                y: frame.maxY - size.height - topRightInset))
        }
        panel.orderFrontRegardless()
        return panel
    }
}
