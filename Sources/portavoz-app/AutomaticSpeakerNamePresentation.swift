import PortavozCore
import PortavozFeatureKit

/// Copy and identifiers for a name applied without a tap, shared by the
/// People chip and the margin card so both read and test the same.
enum AutomaticSpeakerNamePresentation {
    static func chipText(_ name: SpeakerNameProposal) -> String {
        switch name.source {
        case .calendar: L10n.format("%@ · from your calendar", name.name)
        case .voice, .transcript: L10n.format("%@ · by voice", name.name)
        }
    }

    static func caption(_ name: SpeakerNameProposal) -> String {
        switch name.source {
        case .calendar: L10n.text("Named from your calendar")
        case .voice, .transcript: L10n.text("Named by voice")
        }
    }

    static func help(_ name: SpeakerNameProposal) -> String {
        switch name.source {
        case .calendar: L10n.format("The only other person invited: %@", name.evidence ?? name.name)
        case .voice, .transcript: L10n.format("Matches “%@” from your remembered voices", name.name)
        }
    }

    static func systemImage(_ name: SpeakerNameProposal) -> String {
        name.source == .calendar ? "calendar" : "person.wave.2"
    }

    static func chipKind(_ name: SpeakerNameProposal) -> ChipLabel.Kind {
        name.source == .calendar ? .calendar : .voice
    }

    static func identifier(_ name: SpeakerNameProposal) -> String {
        "detail-voice-auto-\(name.speakerLabel)"
    }

    static func undoIdentifier(_ name: SpeakerNameProposal) -> String {
        "detail-voice-auto-undo-\(name.speakerLabel)"
    }

    static func keepIdentifier(_ name: SpeakerNameProposal) -> String {
        "detail-voice-auto-keep-\(name.speakerLabel)"
    }
}
