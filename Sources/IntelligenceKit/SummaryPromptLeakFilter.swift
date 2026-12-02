import Foundation
import PortavozCore

/// Rewrites prompt wording a model echoed into the summary ("'Me' (the device
/// owner)") back to the speaker's label or the owner's configured name.
enum SummaryPromptLeakFilter {
    private static let ownerPhrases = [
        "the device owner", "the owner of the device",
        "el propietario del dispositivo", "la propietaria del dispositivo"
    ]

    private static let leakPatterns: [String] = {
        let phrases = ownerPhrases.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        return [
            #"["'“‘]?\bMe\b["'”’]?\s*\(\s*(?:"# + phrases + #")\s*\)"#,
            #"\b(?:"# + phrases + #")\b"#
        ]
    }()

    static func cleaned(_ text: String, ownerName: String) -> String {
        let template = NSRegularExpression.escapedTemplate(for: ownerName)
        return leakPatterns.reduce(text) { current, pattern in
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
    func replacingPromptLeaks(ownerName: String) -> StructuredSummary {
        var copy = self
        copy.overview = SummaryPromptLeakFilter.cleaned(overview, ownerName: ownerName)
        copy.sections = sections.map { section in
            var updated = section
            updated.heading = SummaryPromptLeakFilter.cleaned(section.heading, ownerName: ownerName)
            updated.bullets = section.bullets.map {
                SummaryPromptLeakFilter.cleaned($0, ownerName: ownerName)
            }
            return updated
        }
        copy.actionItems = actionItems.map { item in
            var updated = item
            updated.text = SummaryPromptLeakFilter.cleaned(item.text, ownerName: ownerName)
            return updated
        }
        return copy
    }
}
