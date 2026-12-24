import AppKit
import SwiftUI

/// Plain single-line AppKit search field that exposes Up/Down recall, Submit,
/// and Escape without altering Tab focus traversal or SwiftUI layout sizing.
struct SearchQueryTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var isFocused: Bool
    let identifier: String
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    var onSubmit: () -> Void = {}
    var onMoveUp: () -> Bool = { false }
    var onMoveDown: () -> Bool = { false }
    var onCancel: () -> Bool = { false }

    func makeNSView(context: Context) -> FocusAwareSearchNSTextField {
        let field = FocusAwareSearchNSTextField(string: text)
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setAccessibilityIdentifier(identifier)
        field.setAccessibilityLabel(placeholder)
        field.onWindowAttached = { [weak coordinator = context.coordinator, weak field] in
            guard let coordinator, let field else { return }
            coordinator.attachWindowObserver(for: field)
            coordinator.applyInitialFocusIfNeeded(to: field)
        }
        field.onFocusSignal = { [weak coordinator = context.coordinator, weak field] in
            guard let coordinator, let field else { return }
            coordinator.syncObservedFocus(for: field)
        }
        return field
    }

    func updateNSView(_ nsView: FocusAwareSearchNSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
            nsView.setAccessibilityLabel(placeholder)
        }
        if nsView.font != font {
            nsView.font = font
        }
        nsView.setAccessibilityIdentifier(identifier)

        if let editor = nsView.currentEditor() as? NSTextView {
            if !editor.hasMarkedText(), editor.string != text {
                nsView.stringValue = text
                let end = NSRange(location: (text as NSString).length, length: 0)
                if editor.selectedRange != end {
                    editor.selectedRange = end
                }
            }
        } else if nsView.stringValue != text {
            nsView.stringValue = text
        }

        context.coordinator.attachWindowObserver(for: nsView)
        context.coordinator.applyFocusBindingChangeIfNeeded(to: nsView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        /// About one second, enough for a revealed sidebar to come on screen.
        static let focusAttempts = 20
        var parent: SearchQueryTextField
        private weak var observedWindow: NSWindow?
        private var windowUpdateObserver: (any NSObjectProtocol)?
        private var focusTask: Task<Void, Never>?
        private var lastObservedFocus = false
        private var lastSwiftUIFocus: Bool

        init(_ parent: SearchQueryTextField) {
            self.parent = parent
            self.lastSwiftUIFocus = parent.isFocused
        }

        isolated deinit {
            focusTask?.cancel()
            if let windowUpdateObserver {
                NotificationCenter.default.removeObserver(windowUpdateObserver)
            }
        }

        func attachWindowObserver(for field: NSTextField) {
            guard let window = field.window else {
                clearWindowObserver()
                return
            }
            guard observedWindow !== window else { return }
            clearWindowObserver()
            observedWindow = window
            windowUpdateObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didUpdateNotification,
                object: window,
                queue: .main
            ) { [weak self, weak field] _ in
                MainActor.assumeIsolated {
                    guard let self, let field else { return }
                    self.syncObservedFocus(for: field)
                }
            }
            syncObservedFocus(for: field)
        }

        func applyInitialFocusIfNeeded(to field: NSTextField) {
            guard parent.isFocused, let window = field.window else { return }
            guard !isFieldFocused(field, in: window) else { return }
            scheduleFocus(field, in: window)
        }

        func applyFocusBindingChangeIfNeeded(to field: NSTextField) {
            let changedBySwiftUI = parent.isFocused != lastSwiftUIFocus
            lastSwiftUIFocus = parent.isFocused
            guard let window = field.window else { return }
            let currentlyFocused = isFieldFocused(field, in: window)

            guard changedBySwiftUI else { return }
            if parent.isFocused, !currentlyFocused {
                scheduleFocus(field, in: window)
            } else if !parent.isFocused, currentlyFocused {
                scheduleBlur(field, in: window)
            }
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            syncObservedFocus(for: field)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            syncObservedFocus(for: field)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let updated = field.stringValue
            if parent.text != updated {
                parent.text = updated
            }
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy selector: Selector
        ) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.moveUp(_:)):
                return parent.onMoveUp()
            case #selector(NSResponder.moveDown(_:)):
                return parent.onMoveDown()
            case #selector(NSResponder.cancelOperation(_:)):
                return parent.onCancel()
            default:
                return false
            }
        }

        func syncObservedFocus(for field: NSTextField) {
            let focused = field.window.map { isFieldFocused(field, in: $0) } ?? false
            guard focused != lastObservedFocus else { return }
            lastObservedFocus = focused
            if parent.isFocused != focused {
                lastSwiftUIFocus = focused
                parent.isFocused = focused
            }
        }

        private func clearWindowObserver() {
            if let windowUpdateObserver {
                NotificationCenter.default.removeObserver(windowUpdateObserver)
                self.windowUpdateObserver = nil
            }
            observedWindow = nil
        }

        private func scheduleFocus(_ field: NSTextField, in window: NSWindow) {
            focusTask?.cancel()
            focusTask = Task { @MainActor [weak self, weak field, weak window] in
                for attempt in 0...Self.focusAttempts {
                    if attempt > 0 {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    guard !Task.isCancelled,
                          let self,
                          self.parent.isFocused,
                          let field,
                          let window,
                          field.window === window
                    else { return }
                    if self.isFieldFocused(field, in: window) {
                        self.syncObservedFocus(for: field)
                        return
                    }
                    if !field.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(field) {
                        self.syncObservedFocus(for: field)
                        return
                    }
                }
                // Release a request that never landed so it cannot steal focus later.
                guard !Task.isCancelled, let self else { return }
                self.lastSwiftUIFocus = false
                self.parent.isFocused = false
            }
        }

        private func scheduleBlur(_ field: NSTextField, in window: NSWindow) {
            focusTask?.cancel()
            focusTask = Task { @MainActor [weak self, weak field, weak window] in
                guard !Task.isCancelled, let self, let field, let window, field.window === window else {
                    return
                }
                if self.isFieldFocused(field, in: window) {
                    window.makeFirstResponder(nil)
                    self.syncObservedFocus(for: field)
                }
            }
        }

        private func isFieldFocused(_ field: NSTextField, in window: NSWindow) -> Bool {
            guard let responder = window.firstResponder else { return false }
            if responder === field { return true }
            if let editor = field.currentEditor(), responder === editor { return true }
            return false
        }
    }
}

@MainActor
final class FocusAwareSearchNSTextField: NSTextField {
    var onWindowAttached: (() -> Void)?
    var onFocusSignal: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowAttached?()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            Task { @MainActor [weak self] in
                self?.onFocusSignal?()
            }
        }
        return accepted
    }
}
