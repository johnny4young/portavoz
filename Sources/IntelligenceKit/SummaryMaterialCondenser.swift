import Foundation
import PortavozCore

/// Shared map-reduce condensation for summary providers with a finite prompt
/// character budget (MLX and OpenAI-compatible).
enum SummaryMaterialCondenser {
    static func prepare(
        for request: SummaryRequest,
        budget: Int?,
        maximumPasses: Int,
        complete: (_ system: String, _ user: String) async throws -> String
    ) async throws -> String {
        let transcript = TranscriptFormatter.formatWithEvidence(
            segments: request.segments, speakers: request.speakers).text
        guard let budget, transcript.count > budget else {
            return transcript
        }
        let mapSystem = PromptFactory.notesInstructions(
            targetLanguage: request.targetLanguage,
            glossary: request.glossary,
            glossaryEntries: request.glossaryEntries,
            detail: request.detail)
        var current = transcript
        for _ in 0..<maximumPasses where current.count > budget {
            let chunks = TranscriptFormatter.chunk(current, budget: budget)
            var notes: [String] = []
            notes.reserveCapacity(chunks.count)
            for (index, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                let raw = try await complete(
                    mapSystem,
                    PromptFactory.notesPrompt(
                        chunk: chunk, index: index, total: chunks.count))
                // Unfinished reasoning blocks (`<think>...`) must never enter the reduce pass.
                guard let visible = ReasoningEnvelope.visibleText(raw)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !visible.isEmpty
                else {
                    throw SummaryGenerationError.reasoningUnfinished
                }
                notes.append(visible)
            }
            let combined = notes.joined(separator: "\n\n")
            guard !combined.isEmpty, combined.count < current.count else { break }
            current = combined
        }
        // Sending it anyway would let a server truncate silently and summarize a fragment.
        guard current.count <= budget else {
            throw SummaryGenerationError.contextOverflow
        }
        return current
    }
}
