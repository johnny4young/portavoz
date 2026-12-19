import AppKit
import SwiftUI
import PortavozFeatureKit

extension Notification.Name {
    /// Posted with the panel as object when the user releases a handle drag.
    static let floatingPanelDragEnded = Notification.Name("FloatingPanelDragEnded")
}

/// Drag region for the borderless floating panels. Their `NSHostingView`
/// takes every mouse-down, so `isMovableByWindowBackground` never moves them;
/// this AppKit view moves the window itself, so the drop is known exactly.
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
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Transparent views default to background dragging; keep one explicit path.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        dragStart = (NSEvent.mouseLocation, window.frame.origin)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let dragStart else { return }
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(
            x: dragStart.origin.x + mouse.x - dragStart.mouse.x,
            y: dragStart.origin.y + mouse.y - dragStart.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard let window, let dragStart else { return }
        self.dragStart = nil
        guard window.frame.origin != dragStart.origin else { return }
        NotificationCenter.default.post(name: .floatingPanelDragEnded, object: window)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .handle }
}

/// Where the user dropped the recording mini panel: the edge it grows from
/// and that edge's position, so a reopened panel keeps it whatever its height.
struct RecordingHUDAnchor: Codable, Equatable, Sendable {
    enum Edge: String, Codable, Sendable { case top, bottom }

    var x: CGFloat
    var edge: Edge
    /// `maxY` for a top anchor, `minY` for a bottom anchor.
    var y: CGFloat

    init(x: CGFloat, edge: Edge, y: CGFloat) {
        self.x = x
        self.edge = edge
        self.y = y
    }

    /// In the lower half the panel grows up (bottom fixed); otherwise down.
    init(dropped frame: NSRect, in visible: NSRect) {
        let edge: Edge = frame.midY < visible.midY ? .bottom : .top
        self.init(x: frame.minX, edge: edge, y: edge == .top ? frame.maxY : frame.minY)
    }

    func frame(size: NSSize) -> NSRect {
        NSRect(x: x, y: edge == .top ? y - size.height : y, width: size.width, height: size.height)
    }
}

/// Where the recording mini panel sits. The drop is remembered across
/// recordings and launches; every shown frame is clamped into a screen's
/// visible area, but a clamped frame is never remembered.
enum RecordingHUDPlacement {
    static let defaultsKey = "recordingHUDAnchor"
    static let margin: CGFloat = 16

    /// Top-right of the visible frame, under the menu bar.
    static func defaultAnchor(size: NSSize, in visible: NSRect) -> RecordingHUDAnchor {
        RecordingHUDAnchor(x: visible.maxX - size.width - margin, edge: .top, y: visible.maxY - margin)
    }

    /// The frame for a panel of `size` at `anchor` (top-right when nil), on
    /// the screen the anchor overlaps most, or the main screen when it is gone.
    static func frame(
        anchor: RecordingHUDAnchor?, size: NSSize, screens: [NSRect], main: NSRect
    ) -> NSRect {
        let anchor = anchor ?? defaultAnchor(size: size, in: main)
        let frame = anchor.frame(size: size)
        return clamped(frame, into: screen(for: frame, among: screens) ?? main)
    }

    /// `frame` resized to `height`, keeping `edge` fixed, then kept on-screen.
    static func resized(
        _ frame: NSRect, to height: CGFloat, keeping edge: RecordingHUDAnchor.Edge, in visible: NSRect
    ) -> NSRect {
        var result = frame
        result.size.height = height
        if edge == .top { result.origin.y = frame.maxY - height }
        return clamped(result, into: visible)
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

/// The remembered HUD drop. A disposable UI-test launch keeps it for the
/// process only, so automation never writes the user's real defaults.
@MainActor
struct RecordingHUDFrameMemory {
    private static var processAnchor: RecordingHUDAnchor?
    private let defaults: UserDefaults?

    init(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = arguments.contains("-use-temp-store") ? nil : defaults
    }

    var anchor: RecordingHUDAnchor? {
        get {
            guard let defaults else { return Self.processAnchor }
            return defaults.data(forKey: RecordingHUDPlacement.defaultsKey)
                .flatMap { try? JSONDecoder().decode(RecordingHUDAnchor.self, from: $0) }
        }
        nonmutating set {
            guard let defaults else {
                Self.processAnchor = newValue
                return
            }
            defaults.set(
                newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: RecordingHUDPlacement.defaultsKey)
        }
    }
}
