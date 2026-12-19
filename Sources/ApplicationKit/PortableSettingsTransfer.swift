import Foundation
import PortavozCore
import TranscriptionKit

public struct PortableSettingsReview: Equatable, Sendable {
    public let before: [PortableSettingsKey: PortableSettingsValue]
    public let changes: [PortableSettingsKey: PortableSettingsValue]
}

/// Prepare a review from bounded bytes, then revalidate at the actual write seam.
/// This neither reads defaults nor grants permission to start a capability.
public enum PortableSettingsTransfer {
    private struct File: Codable {
        let format: String
        let version: Int
        let settings: [String: PortableSettingsValue]
    }

    public static func export(_ values: [PortableSettingsKey: PortableSettingsValue]) throws -> Data {
        try PortableSettingsValidation.validate(values)
        var values = values
        // Bare terms already travel in `vocabulary`; leaving the key out keeps older builds able to import.
        if case .text(let json)? = values[.glossary],
           GlossaryStore.decode(entriesJSON: json, fallbackFlat: "").allSatisfy(\.isBareTerm) {
            values[.glossary] = nil
        }
        let file = File(
            format: "portavoz-settings", version: 1,
            settings: Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) }))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(file)
        guard data.count <= PortableSettingsValidation.maximumFileBytes else { throw PortableSettingsFailure.tooLarge }
        return data
    }

    public static func review(
        _ data: Data, current: [PortableSettingsKey: PortableSettingsValue]
    ) throws -> PortableSettingsReview {
        guard data.count <= PortableSettingsValidation.maximumFileBytes else { throw PortableSettingsFailure.tooLarge }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["format", "version", "settings"],
              let file = try? JSONDecoder().decode(File.self, from: data), file.format == "portavoz-settings"
        else { throw PortableSettingsFailure.invalidFile }
        guard file.version == 1 else { throw PortableSettingsFailure.unsupportedVersion }
        var incoming: [PortableSettingsKey: PortableSettingsValue] = [:]
        for (key, value) in file.settings where !PortableSettingsKey.retiredRawValues.contains(key) {
            guard let key = PortableSettingsKey(rawValue: key) else { throw PortableSettingsFailure.unsupportedSetting }
            incoming[key] = value
        }
        try PortableSettingsValidation.validate(current)
        try PortableSettingsValidation.validate(incoming)
        mergeVocabulary(&incoming, current: current)
        mergeGlossary(&incoming, current: current)
        try PortableSettingsValidation.validate(incoming)
        return PortableSettingsReview(before: current, changes: incoming.filter { current[$0.key] != $0.value })
    }

    public static func approvedChanges(
        _ review: PortableSettingsReview,
        current: [PortableSettingsKey: PortableSettingsValue],
        captureActive: Bool
    ) throws -> [PortableSettingsKey: PortableSettingsValue] {
        guard !captureActive else { throw PortableSettingsFailure.captureActive }
        guard current == review.before else { throw PortableSettingsFailure.staleReview }
        return review.changes
    }

    private static func mergeGlossary(
        _ incoming: inout [PortableSettingsKey: PortableSettingsValue],
        current: [PortableSettingsKey: PortableSettingsValue]
    ) {
        guard case .text(let new)? = incoming[.glossary], case .text(let old)? = current[.glossary] else { return }
        let existing = GlossaryStore.decode(entriesJSON: old, fallbackFlat: "")
        let merged = GlossaryStore.merged(
            existing, with: GlossaryStore.decode(entriesJSON: new, fallbackFlat: ""))
        incoming[.glossary] = .text(merged == existing ? old : GlossaryStore.encode(merged))
    }

    private static func mergeVocabulary(
        _ incoming: inout [PortableSettingsKey: PortableSettingsValue],
        current: [PortableSettingsKey: PortableSettingsValue]
    ) {
        if case .text(let new)? = incoming[.vocabulary], case .text(let old)? = current[.vocabulary] {
            var seen = Set<String>()
            let existing = VocabularyPrompt.parse(old).filter {
                seen.insert($0.lowercased()).inserted
            }
            let combined = existing + VocabularyPrompt.parse(new).filter {
                seen.insert($0.lowercased()).inserted
            }
            incoming[.vocabulary] = .text(combined == existing ? old : combined.joined(separator: ", "))
        }
    }
}
