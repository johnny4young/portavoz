import Foundation
import IntelligenceKit
import Observation
import PortavozCore
import SwiftUI

/// Quick 1-click note markers that stamp anchored notes with clear structure
/// for the live feed and the final structured summary.
enum LiveNoteMarker: String, CaseIterable, Identifiable, Sendable {
    case decision
    case action
    case question

    var id: String { rawValue }

    var prefix: String {
        switch self {
        case .decision: "[Decision]"
        case .action: "[Action]"
        case .question: "[Question]"
        }
    }

    var shortLabel: String {
        switch self {
        case .decision: L10n.text("Decision")
        case .action: L10n.text("Action")
        case .question: L10n.text("Question")
        }
    }

    var symbol: String {
        switch self {
        case .decision: "diamond.fill"
        case .action: "checkmark.square"
        case .question: "questionmark.circle"
        }
    }

    var accessibilityIdentifier: String {
        "recording-marker-\(rawValue)"
    }

    var shortcutKey: KeyEquivalent {
        switch self {
        case .decision: "d"
        case .action: "a"
        case .question: "q"
        }
    }

    static func parse(_ content: String) -> (marker: LiveNoteMarker, body: String)? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        for marker in allCases {
            if trimmed == marker.prefix {
                return (marker, "")
            }
            if trimmed.hasPrefix(marker.prefix) {
                let remainder = trimmed.dropFirst(marker.prefix.count)
                if let first = remainder.first, first.isWhitespace || first.isNewline {
                    let body = String(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
                    return (marker, body)
                }
            }
        }
        return nil
    }
}

/// Recording-scoped owner for the single calm proactive signal slot.
/// Auto-expires after 35 s and suppresses new whispers while the user is typing a note.
@MainActor
@Observable
final class RecordingProactiveSignalModel {
    private static let enabledKey = "apuntadorProactiveSignalsEnabled"

    private(set) var activeSignal: LiveProactiveSignal?
    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { dismiss() }
        }
    }
    var eventEndDate: Date?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var detector = LiveProactiveSignalDetector()
    @ObservationIgnored private var expirationTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.enabledKey) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: Self.enabledKey)
        }
    }

    func observe(
        apuntadorEnabled: Bool,
        isTypingNote: Bool,
        context: LiveProactiveSignalContext
    ) {
        guard apuntadorEnabled, isEnabled, !isTypingNote else { return }
        guard activeSignal == nil else { return }
        guard let next = detector.evaluate(context) else { return }
        present(next)
    }

    func dismiss(_ id: UUID? = nil) {
        if let id, activeSignal?.id != id { return }
        expirationTask?.cancel()
        expirationTask = nil
        activeSignal = nil
    }

    func reset() {
        dismiss()
        eventEndDate = nil
        detector.reset()
    }

    private func present(_ signal: LiveProactiveSignal) {
        activeSignal = signal
        let signalID = signal.id
        expirationTask?.cancel()
        expirationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(LiveProactiveSignalDetector.expirationSeconds))
            guard !Task.isCancelled else { return }
            if self?.activeSignal?.id == signalID {
                self?.activeSignal = nil
                self?.expirationTask = nil
            }
        }
    }
}

/// Shared localized copy and styling for calm proactive signals in both the
/// full recording stage and the compact floating HUD.
enum RecordingSignalPresentation {
    static func symbol(for kind: LiveProactiveSignal.Kind) -> String {
        switch kind {
        case .commitment: PVSymbol.commitment
        case .decision: "diamond.fill"
        case .languageSwitch: PVSymbol.translate
        case .talkBalanceHigh, .talkBalanceLow: "person.2.wave.2"
        case .meetingEndingSoon: PVSymbol.history
        }
    }

    static func tint(for kind: LiveProactiveSignal.Kind) -> Color {
        switch kind {
        case .commitment, .decision: PVDesign.green
        case .languageSwitch: PVDesign.accent
        case .talkBalanceHigh, .talkBalanceLow, .meetingEndingSoon: PVDesign.caution
        }
    }

    static func headline(for signal: LiveProactiveSignal) -> String {
        switch signal.kind {
        case .commitment:
            if let dueDate = signal.dueDate {
                let formatted = dueDate.formatted(
                    .dateTime.month(.abbreviated).day().locale(AppLanguage.current.locale))
                return L10n.format("Commitment detected · %@", formatted)
            }
            return L10n.text("Commitment detected")
        case .decision:
            return L10n.text("Decision detected")
        case .languageSwitch:
            if signal.text == "es" {
                return L10n.text("Spanish speech detected")
            }
            if signal.text == "en" {
                return L10n.text("English speech detected")
            }
            return L10n.text("Language change detected")
        case .talkBalanceHigh:
            return L10n.format("You spoke %@%% recently — room to invite others", signal.text)
        case .talkBalanceLow:
            let count = Int(signal.detail ?? "") ?? 0
            if count == 1 {
                return L10n.text("Listening quietly · 1 open objective")
            }
            return L10n.format("Listening quietly · %d open objectives", max(count, 2))
        case .meetingEndingSoon:
            let count = Int(signal.detail ?? "") ?? 0
            if count == 1 {
                return L10n.format("%@ min left · 1 open objective", signal.text)
            }
            return L10n.format("%@ min left · %d open objectives", signal.text, max(count, 2))
        }
    }

    static func subtitle(for signal: LiveProactiveSignal) -> String? {
        switch signal.kind {
        case .commitment, .decision:
            signal.text
        case .languageSwitch:
            L10n.text("Turn on live captions translation?")
        case .talkBalanceHigh, .talkBalanceLow, .meetingEndingSoon:
            nil
        }
    }

    static func actionLabel(for signal: LiveProactiveSignal) -> String? {
        switch signal.kind {
        case .commitment: L10n.text("Mark action")
        case .decision: L10n.text("Mark decision")
        case .languageSwitch: L10n.text("Translate live")
        case .talkBalanceLow, .meetingEndingSoon: L10n.text("View objectives")
        case .talkBalanceHigh: nil
        }
    }

    static func needsMainWindowExpansion(for kind: LiveProactiveSignal.Kind) -> Bool {
        switch kind {
        case .talkBalanceLow, .meetingEndingSoon: true
        case .commitment, .decision, .languageSwitch, .talkBalanceHigh: false
        }
    }
}

/// Single-slot calm proactive whisper bar (4-sided hairline border + subtle tint,
/// zero left accent bars). Appears only when one actionable signal is active.
struct RecordingSignalStrip: View {
    let controller: RecordingController

    var body: some View {
        if let signal = controller.liveSignals.activeSignal {
            let tint = RecordingSignalPresentation.tint(for: signal.kind)
            HStack(spacing: 10) {
                Image(systemName: RecordingSignalPresentation.symbol(for: signal.kind))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(RecordingSignalPresentation.headline(for: signal))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PVDesign.ink)
                        .lineLimit(2)
                    if let subtitle = RecordingSignalPresentation.subtitle(for: signal) {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(PVDesign.ink2)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let actionTitle = RecordingSignalPresentation.actionLabel(for: signal) {
                    Button(actionTitle) {
                        controller.acceptLiveProactiveSignal(signal)
                    }
                    .buttonStyle(.pvSecondary)
                    .controlSize(.small)
                    .disabled(controller.inputPersistence.isSaving || controller.inputPersistence.hasFailure)
                    .accessibilityIdentifier("recording-signal-action")
                }
                Button {
                    controller.liveSignals.dismiss(signal.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(PVDesign.ink3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("Dismiss signal"))
                .accessibilityLabel(L10n.text("Dismiss signal"))
                .accessibilityIdentifier("recording-signal-dismiss")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                tint.opacity(0.08),
                in: RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous)
                    .strokeBorder(tint.opacity(0.24), lineWidth: 1))
            .padding(.horizontal, 20)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("recording-signal-strip")
        }
    }
}
