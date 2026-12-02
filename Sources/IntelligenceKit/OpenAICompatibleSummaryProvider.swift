import Foundation
import PortavozCore

/// BYOK cloud and local OpenAI-compatible `/chat/completions` provider
/// (OpenAI, Anthropic gateway, Groq, OpenRouter, Ollama…).
///
/// D8 applies in full: using this is an explicit, visibly-labeled user
/// choice — never a silent default — and the API key comes from the
/// caller. Large cloud contexts run in one pass (`contextCharacterBudget == nil`);
/// bounded local endpoints (such as Ollama) supply a character budget so long
/// meetings map-reduce cleanly instead of overflowing `num_ctx`.
public struct OpenAICompatibleSummaryProvider: SummaryProvider {
    private static let maximumCondensePasses = 3
    public static let cloudNotesBudget = 16_000
    public static let cloudPerNoteLimit = 600
    public static let localNotesBudget = TranscriptFormatter.onDeviceNotesBudget
    public static let localPerNoteLimit = TranscriptFormatter.onDevicePerNoteLimit

    private let client: OpenAICompatibleSummaryClient
    public let contextCharacterBudget: Int?

    public init(
        endpoint: URL,
        model: String,
        apiKey: String,
        gateway: any DataEgressGateway,
        consentSource: DataEgressConsentSource = .explicitSummaryProvider,
        requestTimeout: TimeInterval = OpenAICompatibleSummaryClient.defaultRequestTimeout,
        contextCharacterBudget: Int? = nil
    ) {
        client = OpenAICompatibleSummaryClient(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            gateway: gateway,
            consentSource: consentSource,
            requestTimeout: requestTimeout)
        self.contextCharacterBudget = contextCharacterBudget.map { max(1_000, $0) }
    }

    public func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        let usesCloudNotesBudget = !client.isLocalDeviceEndpoint && contextCharacterBudget == nil
        let rawNotesBudget = usesCloudNotesBudget
            ? Self.cloudNotesBudget
            : Self.localNotesBudget
        let notesBudget = contextCharacterBudget.map { min(rawNotesBudget, $0 / 4) } ?? rawNotesBudget
        let perNoteLimit = usesCloudNotesBudget
            ? Self.cloudPerNoteLimit
            : Self.localPerNoteLimit
        let effectiveNotes = PromptFactory.notesBlock(
            request.contextItems,
            perNoteLimit: perNoteLimit,
            budget: notesBudget)
        let materialBudget = contextCharacterBudget.map { max(500, $0 - effectiveNotes.count) }
        let maxTokens = responseTokenCap(for: request.detail)
        let material = try await preparedMaterial(
            for: request,
            budget: materialBudget,
            maxTokens: maxTokens)
        let prompt = Self.prompt(
            for: request,
            materialText: material,
            notesBudget: notesBudget,
            perNoteLimit: perNoteLimit)
        let content = try await completeSummary(
            system: prompt.system,
            user: prompt.user,
            meetingID: request.meetingID,
            maxTokens: maxTokens)
        var draft = try Self.parseStructured(content).draft(for: request)
        draft.fingerprint = SummaryFingerprint.compute(
            request: request, providerID: "\(client.providerLabel)/\(client.model)")
        return draft
    }

    /// Loopback servers (Ollama) get the same cap as MLX; remote BYOK APIs do
    /// not, because some reject `max_tokens` in favor of newer fields.
    private func responseTokenCap(for detail: SummaryDetail) -> Int? {
        client.isLocalDeviceEndpoint ? detail.maximumResponseTokens : nil
    }

    /// A cut-off answer must fail loudly, and local models also get the
    /// repetition-loop check MLX applies while streaming.
    private func completeSummary(
        system: String,
        user: String,
        meetingID: MeetingID,
        maxTokens: Int?
    ) async throws -> String {
        let content = try await client.completeSummary(
            system: system,
            user: user,
            meetingID: meetingID,
            maxTokens: maxTokens,
            rejectsTruncatedOutput: true)
        if client.isLocalDeviceEndpoint, MLXRepetitionLoopDetector.containsLoop(in: content) {
            throw SummaryGenerationError.repetitionLoop
        }
        return content
    }

    private func preparedMaterial(
        for request: SummaryRequest,
        budget: Int?,
        maxTokens: Int?
    ) async throws -> String {
        let transcript = TranscriptFormatter.formatWithEvidence(
            segments: request.segments, speakers: request.speakers).text
        guard let budget, transcript.count > budget else {
            return transcript
        }
        let mapSystem = PromptFactory.notesInstructions(
            targetLanguage: request.targetLanguage,
            glossary: request.glossary,
            detail: request.detail)
        var current = transcript
        for _ in 0..<Self.maximumCondensePasses where current.count > budget {
            let chunks = TranscriptFormatter.chunk(current, budget: budget)
            var notes: [String] = []
            notes.reserveCapacity(chunks.count)
            for (index, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                let raw = try await completeSummary(
                    system: mapSystem,
                    user: PromptFactory.notesPrompt(
                        chunk: chunk, index: index, total: chunks.count),
                    meetingID: request.meetingID,
                    maxTokens: maxTokens)
                // Never fall back to raw unfinished reasoning blocks (`<think>...`),
                // which would inject chain-of-thought into the reduce pass.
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
        // Sending it anyway would let the server truncate silently and summarize a fragment.
        guard current.count <= budget else {
            throw SummaryGenerationError.contextOverflow
        }
        return current
    }

    // MARK: - Prompt/response contract (static + pure for tests)

    /// Defaults remain conservative (`localNotesBudget`) so on-device callers
    /// such as `MLXSummaryProvider` never inherit a cloud-sized notes window.
    static func prompt(
        for request: SummaryRequest,
        materialText: String? = nil,
        notesBudget: Int = OpenAICompatibleSummaryProvider.localNotesBudget,
        perNoteLimit: Int = OpenAICompatibleSummaryProvider.localPerNoteLimit
    ) -> (system: String, user: String) {
        let material = materialText ?? TranscriptFormatter.formatWithEvidence(
            segments: request.segments, speakers: request.speakers).text
        let notes = PromptFactory.notesBlock(
            request.contextItems,
            perNoteLimit: perNoteLimit,
            budget: notesBudget)
        let schemaNote = """
            Respond with ONLY a JSON object shaped exactly like:
            {"overview": "…", "overviewEvidence": ["E1"], \
            "sections": [{"heading": "…", "bullets": ["…"], \
            "bulletEvidence": [["E2"]]}], \
            "actionItems": [{"text": "…", "owner": "…", "deadline": "…", "evidence": ["E3"]}]}
            Set "overviewEvidence" to the exact E-tags that directly support the overview, \
            at most 4. Use only tags present in the material; use [] when none apply. \
            For every section, "bulletEvidence" must have exactly one array per bullet, \
            in the same order. Use up to 4 exact E-tags for every directly supported \
            bullet across all sections (decisions, blockers, risks, open questions, etc.), \
            and [] when no direct source applies. Use "" for an unknown action-item owner \
            or unstated deadline. Every "bullets" item is a plain string — never an object \
            or key/value pair. Return one "sections" entry for every instructed recipe \
            section, in the instructed order, using empty arrays when nothing applies. \
            Action items go ONLY in "actionItems"; keep any corresponding recipe-section \
            entry empty rather than omitting it. Give each supported action item up to 4 \
            exact E-tags in "evidence", or [] when no direct source applies. \
            Keep all [E#] tags in the dedicated evidence fields, never inside overview, \
            bullets, or action item text. \
            No markdown fences, no commentary.
            """
        return (
            system: PromptFactory.summaryInstructions(
                recipe: request.recipe,
                targetLanguage: request.targetLanguage,
                glossary: request.glossary,
                hasUserNotes: !notes.isEmpty,
                detail: request.detail) + "\n" + schemaNote,
            user: PromptFactory.summaryPrompt(
                transcriptOrNotes: material,
                targetLanguage: request.targetLanguage,
                userNotes: notes)
        )
    }

    static func parseStructured(_ content: String) throws -> StructuredSummary {
        // Reasoning drafts can hold their own braces, so the prose fallback
        // below would decode the draft instead of the answer.
        guard let answer = ReasoningEnvelope.visibleText(content) else {
            throw SummaryGenerationError.reasoningUnfinished
        }
        // Models love fencing JSON in ```json blocks despite instructions.
        let stripped = answer
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var firstDecodeError: Error?
        var candidates = [stripped]
        // Smaller local models also wrap the object in prose ("Here is the
        // summary: {…} Let me know…") — add the outermost-braces slice.
        if let first = stripped.firstIndex(of: "{"), let last = stripped.lastIndex(of: "}"),
            first < last {
            candidates.append(String(stripped[first...last]))
        }
        for candidate in candidates {
            // Qwen3-4B (MLX) emits Python-style \' escapes inside strings —
            // invalid JSON that fails the whole document. Repairing them is
            // safe: \' never appears in valid JSON.
            let unescaped = candidate.replacingOccurrences(of: "\\'", with: "'")
            let repaired = Self.repairJSONStructure(unescaped)
            let attempts = [candidate, unescaped, repaired]
            for text in attempts {
                guard let json = text.data(using: .utf8) else { continue }
                do {
                    return try JSONDecoder().decode(StructuredSummary.self, from: json)
                } catch {
                    if firstDecodeError == nil { firstDecodeError = error }
                }
            }
        }
        // Keep errors content-free so raw summary text never leaks into logs or alerts.
        let decoderReason = firstDecodeError.map(Self.contentFreeReason) ?? "none"
        throw SummaryGenerationError.invalidJSONShape(
            characterCount: stripped.count,
            unterminated: !stripped.hasSuffix("}"),
            decoderReason: decoderReason)
    }

    /// Deterministic JSON bracket/comma repair for common local-LLM syntax
    /// glitches (trailing commas, missing `]` before `}` in nested arrays,
    /// or extra trailing `}` after the root object closes). Only tried after
    /// strict decoding fails. A cut-off tail is never closed: only a final
    /// missing root `}` after a complete value is supplied, so a truncated
    /// answer cannot decode as a shorter, complete-looking summary.
    static func repairJSONStructure(_ input: String) -> String {
        guard let start = input.firstIndex(of: "{") else { return input }
        let slice = input[start...]
        var output = ""
        output.reserveCapacity(slice.count + 8)
        var stack: [Character] = []
        var inString = false
        var escaped = false

        for ch in slice {
            if inString {
                output.append(ch)
                advanceStringState(ch, inString: &inString, escaped: &escaped)
                continue
            }
            if ch == "\"" {
                inString = true
                output.append(ch)
                continue
            }
            if applyStructuralCharacter(ch, output: &output, stack: &stack) {
                return output
            }
        }
        if !inString, stack == ["}"], endsWithCompleteValue(output) {
            output.append("}")
        }
        return output
    }

    private static func endsWithCompleteValue(_ buffer: String) -> Bool {
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        return "\"]}".contains(last) || last.isNumber
            || ["true", "false", "null"].contains { trimmed.hasSuffix($0) }
    }

    private static func advanceStringState(
        _ ch: Character,
        inString: inout Bool,
        escaped: inout Bool
    ) {
        if escaped {
            escaped = false
        } else if ch == "\\" {
            escaped = true
        } else if ch == "\"" {
            inString = false
        }
    }

    /// Returns true once the root JSON object has cleanly closed.
    private static func applyStructuralCharacter(
        _ ch: Character,
        output: inout String,
        stack: inout [Character]
    ) -> Bool {
        switch ch {
        case "{":
            stack.append("}")
            output.append(ch)
        case "[":
            stack.append("]")
            output.append(ch)
        case "}", "]":
            return closeStructuralCharacter(ch, output: &output, stack: &stack)
        default:
            output.append(ch)
        }
        return false
    }

    private static func closeStructuralCharacter(
        _ ch: Character,
        output: inout String,
        stack: inout [Character]
    ) -> Bool {
        trimTrailingComma(in: &output)
        guard let expected = stack.last else { return true }
        if expected == ch {
            stack.removeLast()
            output.append(ch)
            return stack.isEmpty
        }
        guard stack.contains(ch) else { return false }
        while let top = stack.last, top != ch {
            stack.removeLast()
            output.append(top)
        }
        if stack.last == ch {
            stack.removeLast()
            output.append(ch)
        }
        return stack.isEmpty
    }

    private static func trimTrailingComma(in buffer: inout String) {
        var idx = buffer.endIndex
        while idx > buffer.startIndex {
            let prev = buffer.index(before: idx)
            if buffer[prev].isWhitespace {
                idx = prev
            } else if buffer[prev] == "," {
                buffer.remove(at: prev)
                return
            } else {
                return
            }
        }
    }

    /// Decoding case plus schema coding path; never the decoder's debug text,
    /// which can quote model output.
    static func contentFreeReason(_ error: any Error) -> String {
        guard let decoding = error as? DecodingError else {
            return String(describing: type(of: error))
        }
        let (name, context): (String, DecodingError.Context?) = switch decoding {
        case .keyNotFound(let key, let context): ("keyNotFound \(key.stringValue)", context)
        case .typeMismatch(_, let context): ("typeMismatch", context)
        case .valueNotFound(_, let context): ("valueNotFound", context)
        case .dataCorrupted(let context): ("dataCorrupted", context)
        @unknown default: ("DecodingError", nil)
        }
        let path = context?.codingPath
            .map { $0.intValue.map(String.init) ?? $0.stringValue }
            .joined(separator: ".") ?? ""
        return path.isEmpty ? name : "\(name) at \(path)"
    }
}
