import Foundation
import PortavozCore

/// Rewrites prompt wording a model echoed into the summary ("'Me' (the device
/// owner)") back to the speaker's label or the owner's configured name.
enum SummaryPromptLeakFilter {
    private static let ownerPhrases = [
        "the device owner", "the owner of the device",
        "el propietario del dispositivo", "la propietaria del dispositivo"
    ]

    private static let appositionPattern: String = {
        let phrases = ownerPhrases.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        return #"["'“‘]?\bMe\b["'”’]?\s*\(\s*(?:"# + phrases + #")\s*\)"#
    }()

    /// The apposition form is always prompt wording; a bare phrase is rewritten
    /// only when nobody said it, so real speech about a device owner survives.
    static func cleaned(_ text: String, ownerName: String, transcript: String) -> String {
        let template = NSRegularExpression.escapedTemplate(for: ownerName)
        let spokenText = transcript.lowercased()
        let unspoken = ownerPhrases.filter { !spokenText.contains($0) }
        var patterns = [appositionPattern]
        if !unspoken.isEmpty {
            let phrases = unspoken.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            patterns.append(#"\b(?:"# + phrases + #")\b"#)
        }
        return patterns.reduce(text) { current, pattern in
            current.replacingOccurrences(
                of: pattern,
                with: template,
                options: [.regularExpression, .caseInsensitive])
        }
    }

    /// The owner's configured name on the "Me" speaker, else the label itself.
    static func ownerName(in speakers: [Speaker]) -> String {
        let me = speakers.first { $0.isMe || $0.label == "Me" }
        let name = me?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Me" : name
    }
}

extension StructuredSummary {
    func replacingPromptLeaks(ownerName: String, transcript: String) -> StructuredSummary {
        let clean = { (text: String) in
            SummaryPromptLeakFilter.cleaned(text, ownerName: ownerName, transcript: transcript)
        }
        var copy = self
        copy.overview = clean(overview)
        copy.sections = sections.map { section in
            var updated = section
            updated.heading = clean(section.heading)
            updated.bullets = section.bullets.map(clean)
            return updated
        }
        copy.actionItems = actionItems.map { item in
            var updated = item
            updated.text = clean(item.text)
            return updated
        }
        return copy
    }
}
