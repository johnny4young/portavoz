import Foundation
import PortavozCore

/// What the post-capture workflow asks for once diarization settles the cast.
public protocol PostCaptureSpeakerNaming: Sendable {
    /// Optional work: a failure or timeout is skipped, never thrown, so the
    /// summary always runs.
    func nameSpeakersBeforeSummary(_ meetingID: MeetingID) async
}

/// Remembered-voice matches for a meeting's unnamed speakers.
public protocol MeetingVoiceMatching: Sendable {
    func voiceMatches(for meetingID: MeetingID) async throws -> [MeetingVoiceSuggestion]
}

extension ManageMeetingVoiceMemory: MeetingVoiceMatching {
    public func voiceMatches(for meetingID: MeetingID) async throws -> [MeetingVoiceSuggestion] {
        guard case .suggestions(let suggestions) = try await execute(.init(action: .suggestions(meetingID: meetingID)))
        else { return [] }
        return suggestions
    }
}

/// Content-free outcome of one automatic naming pass, for logs and tests.
public struct AutomaticSpeakerNamingReport: Equatable, Sendable {
    public enum Stage: String, Equatable, Sendable {
        case read, voice, calendar, model, record
    }

    public enum Skip: Equatable, Sendable {
        case timedOut(Stage)
        case failed(Stage)
        /// The rename refused the name (taken, the owner's, already named).
        case refused(Stage)
    }

    public internal(set) var applied: [SpeakerNameProposal] = []
    public internal(set) var suggestedCount = 0
    public internal(set) var skips: [Skip] = []
    public internal(set) var hadNothingToName = false

    public init() {}
}

/// Names a meeting's speakers before its summary is written. Deterministic
/// evidence is applied through the ordinary rename path and recorded with
/// its source so it can be undone: a remembered voice that clears the
/// automatic bar, then the calendar 1:1 rule. Verified model suggestions for
/// whoever is still unnamed are only stored, never applied.
public struct NameSpeakersBeforeSummary: ApplicationUseCase, PostCaptureSpeakerNaming {
    public struct Budget: Sendable {
        public let deterministic: Duration
        public let model: Duration

        public init(deterministic: Duration, model: Duration) {
            self.deterministic = deterministic
            self.model = model
        }

        /// Each deterministic read gets its own budget; the model gets one in total.
        public static let standard = Self(deterministic: .seconds(30), model: .seconds(90))
    }

    private let library: QueryMeetingLibrary
    private let voices: (any MeetingVoiceMatching)?
    private let candidates: any MeetingNameCandidateProviding
    private let proposer: (any MeetingSpeakerNameProposing)?
    private let renamer: RenameMeetingSpeaker
    private let proposals: any SpeakerNameProposalStore
    private let ownerName: @Sendable () async -> String?
    private let budget: Budget
    private let clock: AskAnswerClock
    private let now: @Sendable () -> Date
    private let onReport: @Sendable (AutomaticSpeakerNamingReport) -> Void

    public init(
        library: QueryMeetingLibrary,
        voices: (any MeetingVoiceMatching)?,
        candidates: any MeetingNameCandidateProviding,
        proposer: (any MeetingSpeakerNameProposing)?,
        renamer: RenameMeetingSpeaker,
        proposals: any SpeakerNameProposalStore,
        ownerName: @escaping @Sendable () async -> String?,
        budget: Budget = .standard,
        now: @escaping @Sendable () -> Date = { Date() },
        onReport: @escaping @Sendable (AutomaticSpeakerNamingReport) -> Void = { _ in }
    ) {
        self.init(
            library: library, voices: voices, candidates: candidates, proposer: proposer,
            renamer: renamer, proposals: proposals, ownerName: ownerName, budget: budget,
            clock: .continuous, now: now, onReport: onReport)
    }

    init(
        library: QueryMeetingLibrary,
        voices: (any MeetingVoiceMatching)?,
        candidates: any MeetingNameCandidateProviding,
        proposer: (any MeetingSpeakerNameProposing)?,
        renamer: RenameMeetingSpeaker,
        proposals: any SpeakerNameProposalStore,
        ownerName: @escaping @Sendable () async -> String?,
        budget: Budget,
        clock: AskAnswerClock,
        now: @escaping @Sendable () -> Date,
        onReport: @escaping @Sendable (AutomaticSpeakerNamingReport) -> Void
    ) {
        self.library = library
        self.voices = voices
        self.candidates = candidates
        self.proposer = proposer
        self.renamer = renamer
        self.proposals = proposals
        self.ownerName = ownerName
        self.budget = budget
        self.clock = clock
        self.now = now
        self.onReport = onReport
    }

    public func nameSpeakersBeforeSummary(_ meetingID: MeetingID) async {
        onReport(await execute(meetingID))
    }

    public func execute(_ meetingID: MeetingID) async -> AutomaticSpeakerNamingReport {
        var report = AutomaticSpeakerNamingReport()
        guard let initial = await currentDetail(meetingID, report: &report) else { return report }
        guard !Self.unnamedRemote(initial.speakers).isEmpty else {
            report.hadNothingToName = true
            return report
        }
        let pass = Pass(
            owner: await ownerName(),
            declined: (try? await proposals.speakerNameProposals(for: meetingID)) ?? [])

        await applyVoiceMatches(initial, pass: pass, report: &report)
        guard !Task.isCancelled, let afterVoice = await currentDetail(meetingID, report: &report) else {
            return report
        }
        await applyCalendarOneOnOne(afterVoice, pass: pass, report: &report)
        guard !Task.isCancelled else { return report }
        await suggestTheRest(meetingID, owner: pass.owner, report: &report)
        return report
    }
}

private extension NameSpeakersBeforeSummary {
    /// What every automatic name in one run is checked against.
    struct Pass {
        let owner: String?
        let declined: [SpeakerNameProposal]
    }

    func applyVoiceMatches(
        _ detail: MeetingLibraryDetail,
        pass: Pass,
        report: inout AutomaticSpeakerNamingReport
    ) async {
        guard let voices else { return }
        let matches: [MeetingVoiceSuggestion]
        do {
            matches = try await bounded(budget.deterministic) {
                try await voices.voiceMatches(for: detail.meeting.id)
            }
        } catch {
            report.skips.append(Self.skip(error, stage: .voice))
            return
        }
        let unnamed = Self.unnamedRemote(detail.speakers)
        for match in matches where match.isAutoAssignable {
            guard let speaker = unnamed.first(where: { $0.label == match.speakerLabel }) else { continue }
            await apply(match.name, to: speaker, source: .voice, evidence: nil, pass: pass, report: &report)
        }
    }

    /// Exactly one matched event, one eligible invitee and one unnamed remote voice.
    func applyCalendarOneOnOne(
        _ detail: MeetingLibraryDetail,
        pass: Pass,
        report: inout AutomaticSpeakerNamingReport
    ) async {
        let unnamed = Self.unnamedRemote(detail.speakers)
        guard unnamed.count == 1, let speaker = unnamed.first else { return }
        let matched: MeetingNameCandidates
        do {
            let candidates = candidates
            matched = try await bounded(budget.deterministic) {
                await candidates.candidates(around: detail.meeting.startedAt)
            }
        } catch {
            report.skips.append(Self.skip(error, stage: .calendar))
            return
        }
        guard matched.events.count == 1,
              let suggestion = SuggestMeetingSpeakerNames.deterministicOneOnOneSuggestion(
                unnamedLabels: [speaker.label],
                attendeeCandidates: matched.events[0],
                ownerName: pass.owner,
                takenNames: detail.speakers.compactMap(\.displayName))
        else { return }
        await apply(suggestion.name, to: speaker, source: .calendar, evidence: suggestion.name,
                    pass: pass, report: &report)
    }

    func suggestTheRest(
        _ meetingID: MeetingID,
        owner: String?,
        report: inout AutomaticSpeakerNamingReport
    ) async {
        guard let detail = await currentDetail(meetingID, report: &report) else { return }
        let unnamed = Self.unnamedRemote(detail.speakers)
        guard !unnamed.isEmpty, let proposer else {
            // Nothing left to name: stale suggestions must not outlive the cast.
            if unnamed.isEmpty { await replaceSuggestions([], meetingID: meetingID, report: &report) }
            return
        }
        let suggester = SuggestMeetingSpeakerNames(library: library, candidates: candidates, proposer: proposer)
        let suggestions: [MeetingNameSuggestion]
        do {
            suggestions = try await bounded(budget.model) {
                try await suggester.execute(.init(meetingID: meetingID, ownerName: owner))
            }
        } catch {
            report.skips.append(Self.skip(error, stage: .model))
            return
        }
        let byLabel = Dictionary(unnamed.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
        let timestamp = now()
        let stored = suggestions.compactMap { suggestion -> SpeakerNameProposal? in
            guard let speaker = byLabel[suggestion.label] else { return nil }
            let (source, evidence): (SpeakerNameSource, String) = switch suggestion.evidence {
            case .transcript(let line): (.transcript, line)
            case .calendarCandidate(let candidate): (.calendar, candidate)
            }
            return SpeakerNameProposal(
                meetingID: meetingID, speakerID: speaker.id, speakerLabel: speaker.label,
                name: suggestion.name, source: source, evidence: evidence,
                state: .suggested, createdAt: timestamp)
        }
        await replaceSuggestions(stored, meetingID: meetingID, report: &report)
    }

    func apply(
        _ name: String,
        to speaker: Speaker,
        source: SpeakerNameSource,
        evidence: String?,
        pass: Pass,
        report: inout AutomaticSpeakerNamingReport
    ) async {
        let stage: AutomaticSpeakerNamingReport.Stage = source == .voice ? .voice : .calendar
        guard !SpeakerNameProposalPolicy.isDeclined(name, for: speaker.id, in: pass.declined) else {
            report.skips.append(.refused(stage))
            return
        }
        let renamed: Speaker
        do {
            // Compare-and-swap on an unnamed label: a name the user set is never overwritten.
            renamed = try await renamer.execute(RenameMeetingSpeakerRequest(
                meetingID: speaker.meetingID,
                speakerID: speaker.id,
                expectedLabel: speaker.label,
                expectedDisplayName: nil,
                newName: name,
                ownerName: pass.owner)).speaker
        } catch is RenameMeetingSpeakerError {
            report.skips.append(.refused(stage))
            return
        } catch {
            report.skips.append(.failed(stage))
            return
        }
        let proposal = SpeakerNameProposal(
            meetingID: renamed.meetingID, speakerID: renamed.id, speakerLabel: renamed.label,
            name: renamed.displayName ?? name, source: source, evidence: evidence,
            state: .applied, createdAt: now())
        do {
            try await proposals.saveAutomaticSpeakerName(proposal)
            report.applied.append(proposal)
        } catch {
            // The name stands; only its Undo chip is lost.
            report.skips.append(.failed(.record))
        }
    }

    func replaceSuggestions(
        _ suggestions: [SpeakerNameProposal],
        meetingID: MeetingID,
        report: inout AutomaticSpeakerNamingReport
    ) async {
        do {
            try await proposals.replaceSpeakerNameSuggestions(suggestions, for: meetingID)
            report.suggestedCount = suggestions.count
        } catch {
            report.skips.append(.failed(.record))
        }
    }

    func currentDetail(
        _ meetingID: MeetingID,
        report: inout AutomaticSpeakerNamingReport
    ) async -> MeetingLibraryDetail? {
        do {
            guard let detail = try await library.detail(meetingID) else {
                report.skips.append(.failed(.read))
                return nil
            }
            return detail
        } catch {
            report.skips.append(.failed(.read))
            return nil
        }
    }

    func bounded<Value: Sendable>(
        _ duration: Duration,
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withAskTimeout(
            AskAnswerDeadline(after: duration, clock: clock),
            onTimeout: {},
            operation: operation)
    }

    static func skip(
        _ error: any Error,
        stage: AutomaticSpeakerNamingReport.Stage
    ) -> AutomaticSpeakerNamingReport.Skip {
        error is AskTimeoutError ? .timedOut(stage) : .failed(stage)
    }

    static func unnamedRemote(_ speakers: [Speaker]) -> [Speaker] {
        speakers.filter { !$0.isMe && $0.displayName.flatMap(PersonAliasNormalizer.displayName) == nil }
    }
}
