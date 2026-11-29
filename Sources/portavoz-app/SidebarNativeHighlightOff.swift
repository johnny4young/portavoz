import AppKit
import SwiftUI

/// Turns off the sidebar table's own selection highlight. The selected row draws
/// its raised card; while the list has focus AppKit painted the system accent over it.
/// Selection, arrow keys and VoiceOver's selected state stay native.
struct SidebarNativeHighlightOff: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view = superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            (view as? NSTableView)?.selectionHighlightStyle = .none
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
