import CryptoKit
import Foundation
import PortavozCore

/// Identity of a summary's MATERIAL and method (D25 cache-by-material
/// pattern): transcript + user notes + glossary + recipe + provider +
/// prompt version, deliberately EXCLUDING the output language. Same
/// fingerprint + same language stored → regenerating is free (greedy
/// decoding makes the model repeat itself anyway). Same fingerprint in
/// another language → that snapshot is a translation pivot: translating
/// ~2k chars of summary costs a fraction of re-summarizing the transcript.
public enum SummaryFingerprint {
    /// Bump when PromptFactory changes enough that a cached summary no
    /// longer represents what a fresh run would produce.
    static let promptVersion = "p3"
    /// Earlier values; "p2" added the agreed-only decision rule, "p3" who owns each action item.
    static let retiredPromptVersions = ["p1", "p2"]

    public static func compute(request: SummaryRequest, providerID: String) -> String {
        compute(request: request, providerID: providerID, promptVersion: promptVersion)
    }

    static func compute(
        request: SummaryRequest,
        providerID: String,
        promptVersion: String
    ) -> String {
        // The formatted transcript carries speaker names on purpose:
        // renaming S1 → José changes the attributions a faithful summary
        // must make, so it must invalidate the cache.
        let transcript = TranscriptFormatter.format(
            segments: request.segments, speakers: request.speakers)
        let notes = PromptFactory.notesBlock(
            request.contextItems,
            perNoteLimit: OpenAICompatibleSummaryProvider.cloudPerNoteLimit,
            budget: OpenAICompatibleSummaryProvider.cloudNotesBudget)
        var canonical = [
            promptVersion,
            providerID,
            request.recipe.id,
            // The glossary carries typed roles, aliases, and notes (`g3`); empty requests keep their identity.
            request.glossary.isEmpty && request.glossaryEntries.isEmpty
                ? ""
                : "\(PromptFactory.glossaryDirectiveVersion):"
                    + GlossaryStore.fingerprintPayload(
                        entries: request.glossaryEntries,
                        flatTerms: request.glossary),
            notes,
            transcript
        ].joined(separator: "\u{1F}")  // unit separator: fields can't bleed
        // Standard keeps its historical identity so existing snapshots stay cached.
        if request.detail != .standard {
            canonical += "\u{1F}detail=\(request.detail.rawValue)"
        }
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
