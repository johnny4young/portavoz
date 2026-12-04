import AppKit
import SwiftUI

/// An NSTextField-backed field that focuses itself and selects all its text
/// the moment it appears — so a rename sheet always opens with the current
/// title highlighted, ready to type over or edit. (A SwiftUI `TextField`
/// inside `.alert` shows a stale/empty value on the second presentation and
/// can't select-all; this sidesteps both.)
struct AutoSelectTextField: NSViewRepresentable {
    @Binding var text: String
    var identifier = "meeting-rename-field"
    var onSubmit: () -> Void = {}
    /// Arrow keys, for a field that drives a list below it; nil keeps the default.
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.bezelStyle = .roundedBezel
        field.font = .systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingTail
        field.setAccessibilityIdentifier(identifier)
        // Focus + select-all after the field joins the window.
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AutoSelectTextField
        init(_ parent: AutoSelectTextField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(
            _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
        ) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.moveUp(_:)) where parent.onMoveUp != nil:
                parent.onMoveUp?()
                return true
            case #selector(NSResponder.moveDown(_:)) where parent.onMoveDown != nil:
                parent.onMoveDown?()
                return true
            default:
                return false
            }
        }
    }
}
