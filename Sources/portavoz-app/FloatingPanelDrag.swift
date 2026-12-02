import AppKit
import SwiftUI

/// Drag region for the borderless floating panels. Their `NSHostingView`
/// takes every mouse-down, so `isMovableByWindowBackground` never moves them;
/// this AppKit view hands the click straight to `performDrag(with:)`, which
/// works in a non-activating panel even before it is key.
struct FloatingPanelDragHandle: NSViewRepresentable {
    let identifier: String

    func makeNSView(context: Context) -> FloatingPanelDragHandleView {
        let view = FloatingPanelDragHandleView()
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityLabel(L10n.text("Move panel"))
        return view
    }

    func updateNSView(_ nsView: FloatingPanelDragHandleView, context: Context) {}
}

final class FloatingPanelDragHandleView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Transparent views default to background dragging; keep one explicit path.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .handle }
}

/// Where the recording mini panel sits. The frame is remembered across
/// recordings and launches, restored against the edge the panel grows from,
/// and kept inside a screen's visible area when displays change.
enum RecordingHUDPlacement {
    static let defaultsKey = "recordingHUDFrame"
    static let margin: CGFloat = 16

    /// Top-right of the visible frame, under the menu bar.
    static func defaultOrigin(size: NSSize, in visible: NSRect) -> NSPoint {
        NSPoint(x: visible.maxX - size.width - margin, y: visible.maxY - size.height - margin)
    }

    /// The origin for a panel of `size` restored from `saved`. In the lower
    /// half the bottom edge stays put (the panel grows up); otherwise the top
    /// does, matching how the panel resizes while recording.
    static func restoredOrigin(saved: NSRect?, size: NSSize, screens: [NSRect], main: NSRect) -> NSPoint {
        guard let saved, saved.width > 0, saved.height > 0 else {
            return defaultOrigin(size: size, in: main)
        }
        let visible = screen(for: saved, among: screens) ?? main
        let y = saved.midY < visible.midY ? saved.minY : saved.maxY - size.height
        let frame = NSRect(origin: NSPoint(x: saved.minX, y: y), size: size)
        return clamped(frame, into: visible).origin
    }

    /// The visible frame the rect overlaps most; nil when it is on no screen.
    static func screen(for frame: NSRect, among screens: [NSRect]) -> NSRect? {
        func overlap(_ screen: NSRect) -> CGFloat {
            let shared = screen.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return screens.filter { overlap($0) > 0 }.max { overlap($0) < overlap($1) }
    }

    /// Moves `frame` fully inside `visible`, top-left first when it can't fit.
    static func clamped(_ frame: NSRect, into visible: NSRect) -> NSRect {
        var result = frame
        result.origin.x = max(min(frame.minX, visible.maxX - frame.width), visible.minX)
        result.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        return result
    }
}

/// The remembered HUD frame. A disposable UI-test launch keeps it for the
/// process only, so automation never writes the user's real defaults.
@MainActor
struct RecordingHUDFrameMemory {
    private static var processFrame: NSRect?
    private let defaults: UserDefaults?

    init(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = arguments.contains("-use-temp-store") ? nil : defaults
    }

    var frame: NSRect? {
        get {
            guard let defaults else { return Self.processFrame }
            return defaults.string(forKey: RecordingHUDPlacement.defaultsKey).map(NSRectFromString)
        }
        nonmutating set {
            guard let defaults else {
                Self.processFrame = newValue
                return
            }
            defaults.set(newValue.map(NSStringFromRect), forKey: RecordingHUDPlacement.defaultsKey)
        }
    }
}
