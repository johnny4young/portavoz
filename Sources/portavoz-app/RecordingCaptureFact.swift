import CoreGraphics
import PortavozCore
import PortavozFeatureKit

/// One fact the stage footer states about the capture: the input, call-safe
/// capture or the spoken language.
struct RecordingCaptureFact: Equatable, Sendable {
    enum Kind: Hashable, Sendable { case input, callSafe, language }

    let kind: Kind
    let text: String

    var identifier: String {
        switch kind {
        case .input: "recording-footer-input"
        case .callSafe: "recording-footer-call-safe"
        case .language: "recording-footer-language"
        }
    }

    /// In the board's order: input, call-safe capture, language.
    static func all(input: String?, callSafe: Bool, language: String) -> [Self] {
        var facts: [Self] = []
        if let input, !input.isEmpty { facts.append(Self(kind: .input, text: input)) }
        if callSafe { facts.append(Self(kind: .callSafe, text: L10n.text("call-safe capture on"))) }
        facts.append(Self(kind: .language, text: language))
        return facts
    }

    /// The widest variant that fits `width`, or none. `measure` returns a text's width.
    static func fitting(
        _ facts: [Self], width: CGFloat, separator: CGFloat, measure: (String) -> CGFloat
    ) -> [Self] {
        let widths = Dictionary(uniqueKeysWithValues: facts.map { ($0.kind, measure($0.text)) })
        return variants(facts).first { variant in
            let texts = variant.reduce(0) { $0 + (widths[$1.kind] ?? 0) }
            return texts + CGFloat(max(0, variant.count - 1)) * separator <= width
        } ?? []
    }

    /// Widest first. Call-safe goes first because it never changes, then the
    /// language; a name too long to stand alone gives way to the language.
    static func variants(_ facts: [Self]) -> [[Self]] {
        [
            facts,
            facts.filter { $0.kind != .callSafe },
            facts.filter { $0.kind == .input },
            facts.filter { $0.kind == .language }
        ]
    }

    /// "English, auto" once auto-detect hears one language, the pinned
    /// language by its own name, otherwise "Auto-detect".
    static func language(policy: TranscriptLanguagePolicy, spoken: String?) -> String {
        switch policy {
        case .fixed(let code):
            return MeetingDetailPresentation.spokenLanguageName(code.identifier) ?? code.identifier
        case .automatic:
            guard let name = MeetingDetailPresentation.spokenLanguageName(spoken) else {
                return L10n.text("Auto-detect")
            }
            return L10n.format("%@, auto", name)
        }
    }
}
