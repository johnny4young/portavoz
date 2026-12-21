import Foundation
import PortavozCore
import StorageKit
import TranscriptionKit

public enum ApplyRefinedMeetingProgress: Equatable, Sendable {
    case applyingTranscript
    case namingSpeakers
    case refreshingCompanion
}

public typealias ApplyRefinedMeetingProgressHandler =
    @Sendable (ApplyRefinedMeetingProgress) async -> Void

public enum ApplyRefinedMeetingError: Error, Equatable, Sendable {
    case emptyDraft
}

public enum RefinedCompanionOutcome: Equatable, Sendable {
    case skipped
    case preserved
    case replaced(count: Int)
    case persistenceFailed
}

public struct ApplyRefinedMeetingResult: Sendable {
    public let transcriptRevision: Int
    public let companion: RefinedCompanionOutcome
    /// The cast after any naming pass, for work that reads it right away.
    public let speakers: [Speaker]
    /// The transcript after that pass, which may have folded voices together.
    public let material: MeetingTranscriptGenerationMaterial

    public init(
        transcriptRevision: Int,
        companion: RefinedCompanionOutcome,
        speakers: [Speaker],
        material: MeetingTranscriptGenerationMaterial
    ) {
        self.transcriptRevision = transcriptRevision
        self.companion = companion
        self.speakers = speakers
        self.material = material
    }
}

public struct ApplyRefinedMeetingRequest: Sendable {
    public let meetingID: MeetingID
    public let draft: RefineDraft
    public let progress: ApplyRefinedMeetingProgressHandler

    public init(
        meetingID: MeetingID,
        draft: RefineDraft,
        progress: @escaping ApplyRefinedMeetingProgressHandler = { _ in }
    ) {
        self.meetingID = meetingID
        self.draft = draft
        self.progress = progress
    }
}

/// Accepts one reviewed draft. Language, revision, cast, and transcript commit
/// together; immutable summaries remain history. Companion refresh is optional
/// and can never turn an accepted transcript into a failed apply.
public struct ApplyRefinedMeeting: ApplicationUseCase {
    private let store: any RefineMeetingStore
    private let companion: any RefineMeetingCompanion
    private let naming: (any PostCaptureSpeakerNaming)?
    private let reader: (any PersistedMeetingRefineReading)?

    /// With `naming`, voices the install did not carry a name to get the same
    /// pass a new diarization gets, before the companion and summary read them.
    public init(
        store: any RefineMeetingStore,
        companion: any RefineMeetingCompanion,
        naming: (any PostCaptureSpeakerNaming)? = nil,
        reader: (any PersistedMeetingRefineReading)? = nil
    ) {
        self.store = store
        self.companion = companion
        self.naming = naming
        self.reader = reader
    }

    public func execute(
        _ request: ApplyRefinedMeetingRequest
    ) async throws -> ApplyRefinedMeetingResult {
        guard !request.draft.segments.isEmpty else {
            throw ApplyRefinedMeetingError.emptyDraft
        }
        await request.progress(.applyingTranscript)
        try await store.installRefinedCast(
            meetingID: request.meetingID,
            expectedTranscriptRevision: request.draft.sourceTranscriptRevision,
            language: request.draft.language,
            speakers: request.draft.speakers,
            segments: request.draft.segments,
            generationRun: request.draft.generationRun)

        let speakers = await nameUnnamedVoices(request)
        let material = await currentMaterial(request)
        let outcome = await refreshCompanionIfAvailable(request, material: material)
        return ApplyRefinedMeetingResult(
            transcriptRevision: request.draft.sourceTranscriptRevision + 1,
            companion: outcome,
            speakers: speakers,
            material: material)
    }

    private func currentMaterial(
        _ request: ApplyRefinedMeetingRequest
    ) async -> MeetingTranscriptGenerationMaterial {
        if let reader, let material = try? await reader.persistedGenerationMaterial(request.meetingID) {
            return material
        }
        let segments = request.draft.segments
        return MeetingTranscriptGenerationMaterial(
            segments: segments,
            sourceSegmentIDsByGeneratedID: Dictionary(
                uniqueKeysWithValues: segments.map { ($0.id, [$0.id]) }),
            baseTranscriptRevision: request.draft.sourceTranscriptRevision + 1,
            correctionRevision: .accepted)
    }

    /// Runs even when every voice kept a name, so the pass settles the marker the install left.
    private func nameUnnamedVoices(_ request: ApplyRefinedMeetingRequest) async -> [Speaker] {
        let installed = await installedSpeakers(request)
        guard let naming else { return installed }
        let unnamed = installed.contains { !$0.isMe && $0.displayName == nil }
        if unnamed { await request.progress(.namingSpeakers) }
        await naming.nameSpeakersBeforeSummary(request.meetingID)
        return unnamed ? await installedSpeakers(request) : installed
    }

    private func installedSpeakers(_ request: ApplyRefinedMeetingRequest) async -> [Speaker] {
        guard let reader, let detail = try? await reader.persistedMeetingDetail(request.meetingID) else {
            return request.draft.speakers
        }
        return detail.speakers
    }

    private func refreshCompanionIfAvailable(
        _ request: ApplyRefinedMeetingRequest,
        material: MeetingTranscriptGenerationMaterial
    ) async -> RefinedCompanionOutcome {
        guard await companion.isRefreshAvailable() else { return .skipped }
        await request.progress(.refreshingCompanion)
        let refreshed = await companion.refresh(
            from: material,
            meetingID: request.meetingID)
        for run in refreshed.terminalRuns {
            try? await store.saveRefinedCompanionGenerationRun(
                run,
                sourceTranscriptRevision: request.draft.sourceTranscriptRevision + 1)
        }
        guard refreshed.completed else { return .preserved }
        do {
            try await store.replaceRefinedCompanionCards(
                refreshed.cards,
                generated: refreshed.artifacts,
                for: request.meetingID)
            return .replaced(count: refreshed.cards.count + refreshed.artifacts.count)
        } catch {
            return .persistenceFailed
        }
    }
}
