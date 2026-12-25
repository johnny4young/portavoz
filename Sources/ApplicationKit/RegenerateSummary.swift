import Foundation
import IntelligenceKit
import PortavozCore
import StorageKit

/// User-selectable summary engines. Selection policy remains an app adapter;
/// application workflows receive only this stable value.
public enum SummaryEngine: String, CaseIterable, Sendable, Equatable {
    case appleOnDevice
    case ollama
    case mlx
}

/// Reuse behavior supported by a concrete summary provider.
public enum SummaryRegenerationReusePolicy: String, Sendable {
    /// The released Ollama/MLX path generates directly.
    case none
    /// Apple FM checks exact material first, then translates a language pivot.
    case fingerprintCacheAndTranslationPivot
}

/// Released error UX differs between configured local models and Apple FM.
public enum SummaryRegenerationFailurePresentation: Equatable, Sendable {
    case localModelNotice
    case silent
    /// The model was refused, not broken; the message says what to wait for.
    case resourcesUnavailable(message: String)
    /// The configured local engine points at a model that runs elsewhere.
    case cloudModelRefused

    static func of(
        _ error: any Error,
        provider: any SummaryRegenerationProvider
    ) -> SummaryRegenerationFailurePresentation {
        switch SummaryGenerationFailureCategory.classify(error) {
        case .resourcesUnavailable: .resourcesUnavailable(message: error.localizedDescription)
        case .cloudModelRefused: .cloudModelRefused
        default: provider.failurePresentation
        }
    }
}

/// Why the Apple summary fallback cannot run on this Mac.
public enum SummaryRegenerationUnavailability: Equatable, Sendable {
    case requiresMacOS26
    case appleOnDevice(reason: String)
    case ollamaModelNotSelected
    case mlxModelNotDownloaded
}

/// Provider capability consumed by the regeneration workflow.
///
/// Concrete model construction and availability checks stay in the app. The
/// translation operation is called only for providers that opt into the pivot
/// reuse policy.
public protocol SummaryRegenerationProvider: Sendable {
    var providerID: String { get }
    var modelID: String { get }
    var modelRevision: String? { get }
    var reusePolicy: SummaryRegenerationReusePolicy { get }
    var failurePresentation: SummaryRegenerationFailurePresentation { get }

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft
    func translate(
        _ pivot: SummaryDraft,
        to targetLanguage: String,
        glossary: [String]
    ) async throws -> SummaryDraft
}

public enum SummaryRegenerationProviderResolution: Sendable {
    case available(any SummaryRegenerationProvider)
    case unavailable(SummaryRegenerationUnavailability)
}

/// Resolves the global engine or a one-meeting override without exposing
/// platform preference storage, model locations, or availability policy.
public protocol SummaryRegenerationProviderResolver: Sendable {
    func resolve(
        override: SummaryEngine?
    ) async -> SummaryRegenerationProviderResolution
}

/// Reads app-owned summary preferences without leaking their platform store.
public protocol SummaryRegenerationPreferences: Sendable {
    func glossary() async -> [String]
    func glossaryEntries() async -> [GlossaryEntry]
}

extension SummaryRegenerationPreferences {
    public func glossaryEntries() async -> [GlossaryEntry] { [] }
}

public struct SummaryRegenerationSnapshot: Sendable {
    public let draft: SummaryDraft
    public let version: Int
    public let transcriptSource: TranscriptRevisionArtifactSource
    public let correctionSource: TranscriptCorrectionArtifactSource

    public init(
        draft: SummaryDraft,
        version: Int,
        transcriptSource: TranscriptRevisionArtifactSource = .legacy,
        correctionSource: TranscriptCorrectionArtifactSource = .legacyAccepted
    ) {
        self.draft = draft
        self.version = version
        self.transcriptSource = transcriptSource
        self.correctionSource = correctionSource
    }
}

/// Narrow persistence port for regeneration material, reuse, and snapshots.
public protocol SummaryRegenerationStore: Sendable {
    func regenerationContextItems(for meetingID: MeetingID) async throws -> [ContextItem]
    func regenerationSummary(
        _ meetingID: MeetingID,
        recipeID: String,
        fingerprint: String,
        language: String?,
        sourceTranscriptRevision: Int,
        sourceCorrectionRevision: TranscriptCorrectionRevision
    ) async throws -> SummaryRegenerationSnapshot?
    func saveRegeneratedSummary(
        _ draft: SummaryDraft,
        generationRun: GenerationRun
    ) async throws
    func saveRegenerationRun(_ run: GenerationRun) async throws
}

extension MeetingStore: SummaryRegenerationStore {
    public func regenerationContextItems(for meetingID: MeetingID) async throws -> [ContextItem] {
        try await contextItems(for: meetingID)
    }

    public func regenerationSummary(
        _ meetingID: MeetingID,
        recipeID: String,
        fingerprint: String,
        language: String?,
        sourceTranscriptRevision: Int,
        sourceCorrectionRevision: TranscriptCorrectionRevision
    ) async throws -> SummaryRegenerationSnapshot? {
        guard let stored = try await latestSummary(
            meetingID,
            recipeID: recipeID,
            fingerprint: fingerprint,
            language: language)
        else { return nil }
        let run = try await generationRun(
            forSummary: meetingID,
            recipeID: recipeID,
            version: stored.version)
        guard let run else { return nil }
        let allowsLegacyTranscript = sourceCorrectionRevision.isAccepted
            && sourceTranscriptRevision == 0
        guard run.transcriptRevisionSource.matches(
            sourceTranscriptRevision,
            allowsLegacy: allowsLegacyTranscript),
            run.transcriptCorrectionSource.matches(sourceCorrectionRevision)
        else { return nil }
        return SummaryRegenerationSnapshot(
            draft: stored.draft,
            version: stored.version,
            transcriptSource: run.transcriptRevisionSource,
            correctionSource: run.transcriptCorrectionSource)
    }

    public func saveRegeneratedSummary(
        _ draft: SummaryDraft,
        generationRun: GenerationRun
    ) async throws {
        _ = try await saveSummary(draft, generationRun: generationRun)
    }

    public func saveRegenerationRun(_ run: GenerationRun) async throws {
        try await saveGenerationRun(run)
    }
}

public struct RegenerateSummaryRequest: Sendable {
    public let meetingID: MeetingID
    public let segments: [TranscriptSegment]
    public let speakers: [Speaker]
    public let recipe: Recipe
    public let targetLanguage: String
    public let providerOverride: SummaryEngine?
    public let sourceTranscriptRevision: Int
    public let sourceCorrectionRevision: TranscriptCorrectionRevision
    public let evidenceSourceIDsByGeneratedID: [UUID: [UUID]]
    public let detail: SummaryDetail
    public let meetingDate: Date?

    public init(
        meetingID: MeetingID,
        segments: [TranscriptSegment],
        speakers: [Speaker],
        recipe: Recipe,
        targetLanguage: String,
        sourceTranscriptRevision: Int,
        sourceCorrectionRevision: TranscriptCorrectionRevision,
        providerOverride: SummaryEngine? = nil,
        evidenceSourceIDsByGeneratedID: [UUID: [UUID]] = [:],
        detail: SummaryDetail = .standard,
        meetingDate: Date? = nil
    ) {
        self.meetingID = meetingID
        self.segments = segments
        self.speakers = speakers
        self.recipe = recipe
        self.targetLanguage = targetLanguage
        self.providerOverride = providerOverride
        self.sourceTranscriptRevision = sourceTranscriptRevision
        self.sourceCorrectionRevision = sourceCorrectionRevision
        self.evidenceSourceIDsByGeneratedID = evidenceSourceIDsByGeneratedID
        self.detail = detail
        self.meetingDate = meetingDate
    }
}

/// Explicit outcome consumed by Meeting Detail's existing notice/error UX.
public enum SummaryRegenerationResult: Equatable, Sendable {
    /// Generation completed. Persistence is explicit even though the released
    /// presentation path invalidates the library after either value.
    case completed(persisted: Bool)
    case unchanged(version: Int)
    case unavailable(SummaryRegenerationUnavailability)
    case generationFailed(SummaryRegenerationFailurePresentation)
}

/// Rebuilds one summary while preserving provider overrides, notes, glossary,
/// Apple fingerprint reuse, translation pivot, and released failure behavior.
public struct RegenerateSummary: ApplicationUseCase {
    private let store: any SummaryRegenerationStore
    private let preferences: any SummaryRegenerationPreferences
    private let providers: any SummaryRegenerationProviderResolver
    private let makeGenerationRunID: @Sendable () -> GenerationRunID
    private let now: @Sendable () -> Date
    private let onFailure: (@Sendable (SummaryGenerationFailureEvent) -> Void)?

    public init(
        store: any SummaryRegenerationStore,
        preferences: any SummaryRegenerationPreferences,
        providers: any SummaryRegenerationProviderResolver,
        makeGenerationRunID: @escaping @Sendable () -> GenerationRunID = {
            GenerationRunID()
        },
        now: @escaping @Sendable () -> Date = { Date() },
        onFailure: (@Sendable (SummaryGenerationFailureEvent) -> Void)? = nil
    ) {
        self.store = store
        self.preferences = preferences
        self.providers = providers
        self.makeGenerationRunID = makeGenerationRunID
        self.now = now
        self.onFailure = onFailure
    }

    /// The `workflow` its generation runs record.
    static let workflow = "manual-regeneration"

    public func execute(_ request: RegenerateSummaryRequest) async -> SummaryRegenerationResult {
        let contextItems = (try? await store.regenerationContextItems(for: request.meetingID)) ?? []
        let glossary = await preferences.glossary()
        let glossaryEntries = await preferences.glossaryEntries()
        let summaryRequest = SummaryRequest(
            meetingID: request.meetingID,
            segments: request.segments,
            speakers: request.speakers,
            recipe: request.recipe,
            targetLanguage: request.targetLanguage,
            glossary: glossary,
            glossaryEntries: glossaryEntries,
            contextItems: contextItems,
            detail: request.detail,
            meetingDate: request.meetingDate)

        switch await providers.resolve(override: request.providerOverride) {
        case .unavailable(let reason):
            return .unavailable(reason)
        case .available(let provider):
            let fingerprint = SummaryFingerprint.compute(
                request: summaryRequest,
                providerID: provider.providerID)
            switch provider.reusePolicy {
            case .none:
                return await generate(
                    summaryRequest,
                    fingerprint: fingerprint,
                    with: provider,
                    provenance: request)
            case .fingerprintCacheAndTranslationPivot:
                return await regenerateWithReuse(
                    summaryRequest,
                    fingerprint: fingerprint,
                    provider: provider,
                    provenance: request)
            }
        }
    }

    private func regenerateWithReuse(
        _ request: SummaryRequest,
        fingerprint: String,
        provider: any SummaryRegenerationProvider,
        provenance: RegenerateSummaryRequest
    ) async -> SummaryRegenerationResult {
        if let exact = try? await store.regenerationSummary(
            request.meetingID,
            recipeID: request.recipe.id,
            fingerprint: fingerprint,
            language: request.targetLanguage,
            sourceTranscriptRevision: provenance.sourceTranscriptRevision,
            sourceCorrectionRevision: provenance.sourceCorrectionRevision) {
            return .unchanged(version: exact.version)
        }
        if let pivot = try? await store.regenerationSummary(
            request.meetingID,
            recipeID: request.recipe.id,
            fingerprint: fingerprint,
            language: nil,
            sourceTranscriptRevision: provenance.sourceTranscriptRevision,
            sourceCorrectionRevision: provenance.sourceCorrectionRevision) {
            let attempt = generationAttempt(
                request: request,
                provider: provider,
                operation: .translatePivot,
                fingerprint: fingerprint,
                provenance: provenance)
            do {
                let translated = try await provider.translate(
                    pivot.draft,
                    to: request.targetLanguage,
                    glossary: request.glossary)
                let projected = projectedDraft(translated, provenance: provenance)
                let run = generationRun(
                    attempt: attempt,
                    outcome: .succeeded,
                    draft: projected)
                return .completed(
                    persisted: await persist(projected, generationRun: run))
            } catch {
                await persistFailedRun(attempt: attempt, error: error)
            }
        }
        return await generate(
            request,
            fingerprint: fingerprint,
            with: provider,
            provenance: provenance)
    }

    private func generate(
        _ request: SummaryRequest,
        fingerprint: String,
        with provider: any SummaryRegenerationProvider,
        provenance: RegenerateSummaryRequest
    ) async -> SummaryRegenerationResult {
        let attempt = generationAttempt(
            request: request,
            provider: provider,
            operation: .regenerate,
            fingerprint: fingerprint,
            provenance: provenance)
        do {
            let draft = try await provider.summarize(request)
            let projected = projectedDraft(draft, provenance: provenance)
            let run = generationRun(
                attempt: attempt,
                outcome: .succeeded,
                draft: projected)
            return .completed(persisted: await persist(projected, generationRun: run))
        } catch {
            await persistFailedRun(attempt: attempt, error: error)
            return .generationFailed(.of(error, provider: provider))
        }
    }

    private func persist(
        _ draft: SummaryDraft,
        generationRun: GenerationRun
    ) async -> Bool {
        do {
            try await store.saveRegeneratedSummary(
                draft,
                generationRun: generationRun)
            return true
        } catch {
            return false
        }
    }

    private func generationAttempt(
        request: SummaryRequest,
        provider: any SummaryRegenerationProvider,
        operation: Operation,
        fingerprint: String,
        provenance: RegenerateSummaryRequest
    ) -> GenerationAttempt {
        GenerationAttempt(
            request: request,
            providerID: provider.providerID,
            modelID: provider.modelID,
            modelRevision: provider.modelRevision,
            reusePolicy: provider.reusePolicy,
            operation: operation,
            fingerprint: fingerprint,
            sourceTranscriptRevision: provenance.sourceTranscriptRevision,
            sourceCorrectionRevision: provenance.sourceCorrectionRevision,
            startedAt: now())
    }

    private func persistFailedRun(
        attempt: GenerationAttempt,
        error: any Error
    ) async {
        let finishedAt = now()
        let category = SummaryGenerationFailureCategory.classify(error)
        onFailure?(SummaryGenerationFailureEvent(
            providerID: attempt.providerID,
            modelID: attempt.modelID,
            detail: attempt.request.detail,
            startedAt: attempt.startedAt,
            finishedAt: finishedAt,
            category: category))
        let run = generationRun(
            attempt: attempt,
            outcome: category.outcome,
            draft: nil,
            failureCategory: category,
            finishedAt: finishedAt)
        // Provenance persistence is intentionally best effort because the
        // released generation-failure presentation must remain unchanged.
        let store = self.store
        await persistDetachedFromCancellation {
            try await store.saveRegenerationRun(run)
        }
    }

    private func generationRun(
        attempt: GenerationAttempt,
        outcome: GenerationRunOutcome,
        draft: SummaryDraft?,
        failureCategory: SummaryGenerationFailureCategory? = nil,
        finishedAt: Date? = nil
    ) -> GenerationRun {
        var config: [String: Any] = [
            "operation": attempt.operation.rawValue,
            "recipeID": attempt.request.recipe.id,
            "reusePolicy": attempt.reusePolicy.rawValue,
            "sourceCorrectionRevision": attempt.sourceCorrectionRevision.rawValue,
            "sourceTranscriptRevision": attempt.sourceTranscriptRevision,
            "workflow": Self.workflow
        ]
        // Absent means standard, matching runs recorded before detail levels existed.
        if attempt.request.detail != .standard {
            config["detail"] = attempt.request.detail.rawValue
        }
        let metricsJSON: String?
        if let draft {
            metricsJSON = Self.json([
                "actionItemCount": draft.actionItems.count,
                "outputUTF8Bytes": draft.markdown.utf8.count
            ])
        } else if let failureCategory {
            metricsJSON = Self.json([
                "failureCategory": failureCategory.rawValue
            ])
        } else {
            metricsJSON = nil
        }
        return GenerationRun(
            id: makeGenerationRunID(),
            meetingID: attempt.request.meetingID,
            kind: .summary,
            providerID: attempt.providerID,
            modelID: attempt.modelID,
            modelRevision: attempt.modelRevision,
            inputFingerprint: attempt.fingerprint,
            configJSON: Self.json(config),
            outputLanguage: attempt.request.targetLanguage,
            startedAt: attempt.startedAt,
            finishedAt: finishedAt ?? now(),
            outcome: outcome,
            metricsJSON: metricsJSON)
    }

    private static func json(_ value: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(
                withJSONObject: value,
                options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return "{}" }
        return json
    }

    private enum Operation: String {
        case regenerate
        case translatePivot = "translate-pivot"
    }

    private struct GenerationAttempt {
        let request: SummaryRequest
        let providerID: String
        let modelID: String
        let modelRevision: String?
        let reusePolicy: SummaryRegenerationReusePolicy
        let operation: Operation
        let fingerprint: String
        let sourceTranscriptRevision: Int
        let sourceCorrectionRevision: TranscriptCorrectionRevision
        let startedAt: Date
    }

    private func projectedDraft(
        _ draft: SummaryDraft,
        provenance: RegenerateSummaryRequest
    ) -> SummaryDraft {
        MeetingTranscriptGenerationMaterial(
            segments: provenance.segments,
            sourceSegmentIDsByGeneratedID: provenance.evidenceSourceIDsByGeneratedID,
            baseTranscriptRevision: provenance.sourceTranscriptRevision,
            correctionRevision: provenance.sourceCorrectionRevision)
            .projectingEvidence(in: draft)
    }
}
