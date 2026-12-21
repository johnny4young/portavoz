import ApplicationKit
import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

struct MeetingDetailRememberOffer {
    let speakerID: SpeakerID
    let name: String
    let isBusy: Bool
}

struct MeetingDetailPeopleValues {
    let nameSuggestions: [MeetingNameSuggestion]
    /// Automatic names with no visible line to sit beside.
    let unplacedAutomaticNames: [SpeakerNameProposal]
    let resolvingAutomaticNames: Set<SpeakerID>
    let personOffer: MeetingDetailRememberOffer?
    let voiceOffer: MeetingDetailRememberOffer?

    /// What you asked for: suggested names and the offers a rename brings.
    /// Keyed by speaker so an offer replaced for another speaker reads as new.
    var followUps: Set<String> {
        var keys = Set(nameSuggestions.map { "name-\($0.label)" })
        if let personOffer { keys.insert("person-\(personOffer.speakerID.rawValue)") }
        if let voiceOffer { keys.insert("voice-\(voiceOffer.speakerID.rawValue)") }
        return keys
    }

    var count: Int {
        nameSuggestions.count + (personOffer == nil ? 0 : 1) + (voiceOffer == nil ? 0 : 1)
            + unplacedAutomaticNames.count
    }

    var isEmpty: Bool { count < 1 }
}

struct MeetingDetailPeopleActions {
    let acceptNameSuggestion: @MainActor (MeetingNameSuggestion) -> Void
    let dismissNameSuggestion: @MainActor (String) -> Void
    let undoAutomaticName: @MainActor (SpeakerNameProposal) -> Void
    let keepAutomaticName: @MainActor (SpeakerNameProposal) -> Void
    let acceptPersonOffer: @MainActor () -> Void
    let dismissPersonOffer: @MainActor () -> Void
    let acceptVoiceOffer: @MainActor () -> Void
    let dismissVoiceOffer: @MainActor () -> Void
}

/// Tooltip for a suggested name: the line or invitee it was verified against.
enum MeetingNameSuggestionEvidenceText {
    static func help(_ evidence: MeetingNameSuggestionEvidence) -> String {
        switch evidence {
        case .transcript(let quote):
            L10n.format("Transcript: “%@”", quote)
        case .calendarCandidate(let candidate):
            L10n.format("Calendar candidate: %@", candidate)
        }
    }
}

private struct MeetingDetailRememberOfferPresentation {
    let label: String
    let systemImage: String
    let acceptIdentifier: String
    let dismissLabel: String
    let dismissIdentifier: String
    let help: String
}

/// Who spoke, still to confirm: suggested names, names applied without a tap
/// that still offer Undo, and the offers to remember a person or a voice.
struct MeetingDetailPeopleSection: View {
    let values: MeetingDetailPeopleValues
    let actions: MeetingDetailPeopleActions

    var body: some View {
        FlowLayout(spacing: 8, rowSpacing: 8) {
            automaticNameChips
            nameSuggestionChips
            rememberPersonOffer
            rememberVoiceOffer
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-people")
    }

    @ViewBuilder
    private var nameSuggestionChips: some View {
        ForEach(values.nameSuggestions, id: \.label) { suggestion in
            DismissibleSuggestionChip(
                kind: .ai,
                text: "\(suggestion.label) → \(suggestion.name)?",
                acceptAccessibilityIdentifier: "detail-name-suggestion-\(suggestion.label)",
                dismissAccessibilityIdentifier: "detail-name-suggestion-dismiss-\(suggestion.label)",
                accept: { actions.acceptNameSuggestion(suggestion) },
                dismiss: { actions.dismissNameSuggestion(suggestion.label) })
            .help(nameSuggestionHelp(suggestion))
        }
    }

    @ViewBuilder
    private var automaticNameChips: some View {
        ForEach(values.unplacedAutomaticNames, id: \.speakerLabel) { name in
            UndoableAppliedChip(
                kind: AutomaticSpeakerNamePresentation.chipKind(name),
                text: AutomaticSpeakerNamePresentation.chipText(name),
                undoAccessibilityIdentifier: AutomaticSpeakerNamePresentation.undoIdentifier(name),
                keepAccessibilityLabel: L10n.text("Keep name"),
                keepAccessibilityIdentifier: AutomaticSpeakerNamePresentation.keepIdentifier(name),
                isBusy: values.resolvingAutomaticNames.contains(name.speakerID),
                undo: { actions.undoAutomaticName(name) },
                keep: { actions.keepAutomaticName(name) })
            .help(AutomaticSpeakerNamePresentation.help(name))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AutomaticSpeakerNamePresentation.identifier(name))
        }
    }

    private func nameSuggestionHelp(_ suggestion: MeetingNameSuggestion) -> String {
        MeetingNameSuggestionEvidenceText.help(suggestion.evidence)
    }

    @ViewBuilder
    private var rememberPersonOffer: some View {
        if let offer = values.personOffer {
            rememberOffer(
                offer,
                presentation: MeetingDetailRememberOfferPresentation(
                    label: L10n.format("Remember %@ as a person?", offer.name),
                    systemImage: "person.crop.circle.badge.plus",
                    acceptIdentifier: "person-remember-offer",
                    dismissLabel: L10n.text("Dismiss person offer"),
                    dismissIdentifier: "person-dismiss-offer",
                    help: L10n.text(
                        "Links this meeting speaker to local, user-confirmed person memory.")),
                accept: actions.acceptPersonOffer,
                dismiss: actions.dismissPersonOffer)
        }
    }

    @ViewBuilder
    private var rememberVoiceOffer: some View {
        if let offer = values.voiceOffer {
            rememberOffer(
                offer,
                presentation: MeetingDetailRememberOfferPresentation(
                    label: L10n.format("Recognize %@ in future meetings?", offer.name),
                    systemImage: "person.wave.2",
                    acceptIdentifier: "voice-remember-offer",
                    dismissLabel: L10n.text("Dismiss voice offer"),
                    dismissIdentifier: "voice-dismiss-offer",
                    help: L10n.text(
                        // One-line UI help text.
                        // swiftlint:disable:next line_length
                        "Suggests this name when the voice is heard again. The voiceprint stays encrypted on this Mac; remove it in Settings.")),
                accept: actions.acceptVoiceOffer,
                dismiss: actions.dismissVoiceOffer)
        }
    }

    /// An offer wraps inside the margin instead of truncating its question.
    private func rememberOffer(
        _ offer: MeetingDetailRememberOffer,
        presentation: MeetingDetailRememberOfferPresentation,
        accept: @escaping @MainActor () -> Void,
        dismiss: @escaping @MainActor () -> Void
    ) -> some View {
        Group {
            if offer.isBusy {
                ProgressView().controlSize(.small)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Label(presentation.label, systemImage: presentation.systemImage)
                        .font(.caption)
                        .foregroundStyle(PVDesign.chipOfferInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L10n.text("Remember"), action: accept)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(PVDesign.accent)
                        .fixedSize()
                        .accessibilityIdentifier(presentation.acceptIdentifier)
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(PVDesign.chipOfferInk)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(presentation.dismissLabel)
                    .accessibilityIdentifier(presentation.dismissIdentifier)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(PVDesign.chipOfferBg, in: RoundedRectangle(cornerRadius: PVDesign.radiusSmall))
                .help(presentation.help)
            }
        }
    }
}
