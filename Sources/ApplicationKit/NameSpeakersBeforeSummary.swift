import Foundation
import PortavozCore

/// What the post-capture workflow asks for once diarization settles the cast.
public protocol PostCaptureSpeakerNaming: Sendable {
    /// Optional work: a failure or timeout is skipped, never thrown, so the
    /// summary always runs. Returns what still holds naming back, if anything.
    @discardableResult
    func nameSpeakersBeforeSummary(_ meetingID: MeetingID) async -> SpeakerNamingDeferral?
    /// Runs the pass again only while the diarization that owed it left its
    /// marker: a quit or crash before the summary lost it. Returns what still
    /// holds naming back, if anything.
    @discardableResult
    func resumeSpeakerNamingIfPending(_ meetingID: MeetingID) async -> SpeakerNamingDeferral?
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
        /// The resource governor held the step back past its deadline, as
        /// during a back-to-back capture; the pass stays owed.
        case deferred(Stage)
        /// Host pressure refused the model; the pass stays owed and its
        /// summary's own attempts bound the retries.
        case heldBack(Stage, retryAfter: TimeInterval)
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
    /// Passes the governor may hold back for one diarization before the pass
    /// settles with what it has: the rest stay chips.
    public static let maxDeferredPasses = 3

    /// How long the pass waits on each step. A deadline cancels the wait, but
    /// work that ignores cancellation (a synchronous calendar read, one voice's
    /// extraction) still finishes before the pass moves on.
    public struct Budget: Sendable {
        public let deterministic: Duration
        public let voicePerSpeaker: Duration
        public let voiceCap: Duration
        public let model: Duration

        public init(
            deterministic: Duration,
            voicePerSpeaker: Duration = .zero,
            voiceCap: Duration? = nil,
            model: Duration
        ) {
            self.deterministic = deterministic
            self.voicePerSpeaker = voicePerSpeaker
            self.voiceCap = voiceCap ?? deterministic
            self.model = model
        }

        /// Voice extraction reads up to 20 s of audio per unnamed voice, so its
        /// wait grows with the cast, up to the cap.
        public func voice(unnamedVoices: Int) -> Duration {
            min(deterministic + voicePerSpeaker * max(unnamedVoices, 0), max(voiceCap, deterministic))
        }

        public static let standard = Self(
            deterministic: .seconds(30), voicePerSpeaker: .seconds(10), voiceCap: .seconds(120), model: .seconds(90))
    }

    private let library: QueryMeetingLibrary
    private let voices: (any MeetingVoiceMatching)?
    private let candidates: any MeetingNameCandidateProviding
    private let proposer: (any MeetingSpeakerNameProposing)?
    private let proposals: any SpeakerNameProposalStore
    private let ownerName: @Sendable () async -> String?
    private let budget: Budget
    private let clock: AskAnswerClock
    private let now: @Sendable () -> Date
    private let isDeferred: @Sendable (AutomaticSpeakerNamingReport.Stage) async -> Bool
    private let autoNameByVoiceEnabled: @Sendable () -> Bool
    private let excludedEntityNames: @Sendable () async -> Set<String>
    private let onReport: @Sendable (AutomaticSpeakerNamingReport) -> Void

    public init(
        library: QueryMeetingLibrary,
        voices: (any MeetingVoiceMatching)?,
        candidates: any MeetingNameCandidateProviding,
        proposer: (any MeetingSpeakerNameProposing)?,
        proposals: any SpeakerNameProposalStore,
        ownerName: @escaping @Sendable () async -> String?,
        budget: Budget = .standard,
        now: @escaping @Sendable () -> Date = { Date() },
        isDeferred: @escaping @Sendable (AutomaticSpeakerNamingReport.Stage) async -> Bool = { _ in false },
        autoNameByVoiceEnabled: @escaping @Sendable () -> Bool = { true },
        excludedEntityNames: @escaping @Sendable () async -> Set<String> = { [] },
        onReport: @escaping @Sendable (AutomaticSpeakerNamingReport) -> Void = { _ in }
    ) {
        self.init(
            library: library, voices: voices, candidates: candidates, proposer: proposer,
            proposals: proposals, ownerName: ownerName, budget: budget,
            clock: .continuous, now: now, isDeferred: isDeferred,
            autoNameByVoiceEnabled: autoNameByVoiceEnabled,
            excludedEntityNames: excludedEntityNames,
            onReport: onReport)
    }

    init(
        library: QueryMeetingLibrary,
        voices: (any MeetingVoiceMatching)?,
        candidates: any MeetingNameCandidateProviding,
        proposer: (any MeetingSpeakerNameProposing)?,
        proposals: any SpeakerNameProposalStore,
        ownerName: @escaping @Sendable () async -> String?,
        budget: Budget,
        clock: AskAnswerClock,
        now: @escaping @Sendable () -> Date,
        isDeferred: @escaping @Sendable (AutomaticSpeakerNamingReport.Stage) async -> Bool = { _ in false },
        autoNameByVoiceEnabled: @escaping @Sendable () -> Bool = { true },
        excludedEntityNames: @escaping @Sendable () async -> Set<String> = { [] },
        onReport: @escaping @Sendable (AutomaticSpeakerNamingReport) -> Void
    ) {
        self.library = library
        self.voices = voices
        self.candidates = candidates
        self.proposer = proposer
        self.proposals = proposals
        self.ownerName = ownerName
        self.budget = budget
        self.clock = clock
        self.now = now
        self.isDeferred = isDeferred
        self.autoNameByVoiceEnabled = autoNameByVoiceEnabled
        self.excludedEntityNames = excludedEntityNames
        self.onReport = onReport
    }

    @discardableResult
    public func nameSpeakersBeforeSummary(_ meetingID: MeetingID) async -> SpeakerNamingDeferral? {
        await runAndReport(meetingID)
    }

    @discardableResult
    public func resumeSpeakerNamingIfPending(_ meetingID: MeetingID) async -> SpeakerNamingDeferral? {
        guard (try? await proposals.pendingSpeakerNamingRevision(for: meetingID)) != nil else {
            return nil
        }
        return await runAndReport(meetingID)
    }

    private func runAndReport(_ meetingID: MeetingID) async -> SpeakerNamingDeferral? {
        let report = await execute(meetingID)
        onReport(report)
        let retryDelay = report.skips.compactMap(\.pressureRetryDelay).first
        guard retryDelay != nil || report.skips.contains(where: \.isDeferral),
              (try? await proposals.pendingSpeakerNamingRevision(for: meetingID)) != nil
        else { return nil }
        return SpeakerNamingDeferral(postCaptureRetryDelay: retryDelay)
    }

    /// A pass that reaches its end settles the marker its diarization left;
    /// a cancelled or unreadable one leaves it for a later resume, and so does
    /// a deferred one, up to `maxDeferredPasses`, or one held back by pressure.
    public func execute(_ meetingID: MeetingID) async -> AutomaticSpeakerNamingReport {
        var report = AutomaticSpeakerNamingReport()
        let owed = try? await proposals.pendingSpeakerNamingRevision(for: meetingID)
        guard let initial = await currentDetail(meetingID, report: &report) else { return report }
        guard !Self.unnamedRemote(initial.speakers).isEmpty else {
            report.hadNothingToName = true
            await finish(meetingID, owed: owed, report: &report)
            return report
        }
        let pass = Pass(
            owner: await ownerName(),
            declined: (try? await proposals.declinedSpeakerNames(for: meetingID)) ?? [],
            excludedEntities: await excludedEntityNames())

        await applyVoiceMatches(initial, pass: pass, report: &report)
        guard !Task.isCancelled, let afterVoice = await currentDetail(meetingID, report: &report) else {
            return report
        }
        await applyCalendarOneOnOne(afterVoice, pass: pass, report: &report)
        guard !Task.isCancelled else { return report }
        await suggestTheRest(meetingID, pass: pass, report: &report)
        guard !Task.isCancelled else { return report }
        await finish(meetingID, owed: owed, report: &report)
        return report
    }
}

private extension NameSpeakersBeforeSummary {
    /// What every automatic name in one run is checked against.
    struct Pass {
        let owner: String?
        /// Read once for an early skip; the write checks again in its transaction.
        let declined: [String]
        let excludedEntities: Set<String>
    }

    func applyVoiceMatches(
        _ detail: MeetingLibraryDetail,
        pass: Pass,
        report: inout AutomaticSpeakerNamingReport
    ) async {
        guard let voices, autoNameByVoiceEnabled() else { return }
        let unnamed = Self.unnamedRemote(detail.speakers)
        let matches: [MeetingVoiceSuggestion]
        do {
            matches = try await bounded(budget.voice(unnamedVoices: unnamed.count)) {
                try await voices.voiceMatches(for: detail.meeting.id)
            }
        } catch {
            report.skips.append(await skip(error, stage: .voice))
            return
        }
        for match in matches where match.isAutoAssignable {
            guard let speaker = unnamed.first(where: { $0.label == match.speakerLabel }) else { continue }
            await apply(match.name, to: speaker, source: .voice, evidence: nil, pass: pass, report: &report)
        }
    }

    /// Exactly one matched event whose guests are certain, one eligible invitee
    /// and one unnamed remote voice.
    func applyCalendarOneOnOne(
        _ detail: MeetingLibraryDetail,
        pass: Pass,
        report: inout AutomaticSpeakerNamingReport
    ) async {
        let unnamed = Self.unnamedRemote(detail.speakers)
        guard unnamed.count == 1, let speaker = unnamed.first else { return }
        let linkedEventID: String?
        let matched: MeetingNameCandidates
        do {
            linkedEventID = try await proposals.calendarEventID(for: detail.meeting.id)
            let candidates = candidates
            matched = try await bounded(budget.deterministic) {
                await candidates.candidates(for: detail.meeting.id, around: detail.meeting.startedAt)
            }
        } catch {
            report.skips.append(await skip(error, stage: .calendar))
            return
        }
        guard matched.events.count == 1,
              SuggestMeetingSpeakerNames.namesOnlyWhoJoined(
                matched, ownerName: pass.owner, excludedEntityNames: pass.excludedEntities),
              let suggestion = SuggestMeetingSpeakerNames.deterministicOneOnOneSuggestion(
                unnamedLabels: [speaker.label],
                attendeeCandidates: matched.events[0],
                ownerName: pass.owner,
                takenNames: detail.speakers.compactMap(\.displayName),
                excludedEntityNames: pass.excludedEntities)
        else { return }
        if await voiceContradicts(suggestion.name, for: speaker, report: &report) {
            report.skips.append(.refused(.calendar))
            return
        }
        await apply(suggestion.name, to: speaker, source: .calendar, evidence: suggestion.name,
                    linkedEventID: linkedEventID, pass: pass, report: &report)
    }

    /// With automatic voice naming off, a clear match still outranks the
    /// invite: someone else joined, so the name stays a suggestion.
    func voiceContradicts(
        _ name: String,
        for speaker: Speaker,
        report: inout AutomaticSpeakerNamingReport
    ) async -> Bool {
        guard let voices, !autoNameByVoiceEnabled() else { return false }
        do {
            let matches = try await bounded(budget.voice(unnamedVoices: 1)) {
                try await voices.voiceMatches(for: speaker.meetingID)
            }
            return matches.contains {
                $0.isAutoAssignable && $0.speakerLabel == speaker.label
                    && PersonAliasNormalizer.normalize($0.name) != PersonAliasNormalizer.normalize(name)
            }
        } catch {
            report.skips.append(await skip(error, stage: .voice))
            return false
        }
    }

    func suggestTheRest(
        _ meetingID: MeetingID,
        pass: Pass,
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
        let linkedEventID: String?
        let suggestions: [MeetingNameSuggestion]
        do {
            linkedEventID = try await proposals.calendarEventID(for: meetingID)
            suggestions = try await bounded(budget.model) {
                try await suggester.execute(.init(
                    meetingID: meetingID,
                    ownerName: pass.owner,
                    excludedEntityNames: pass.excludedEntities,
                    declinedNames: pass.declined))
            }
        } catch {
            report.skips.append(await skip(error, stage: .model))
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
        await replaceSuggestions(stored, meetingID: meetingID, linkedEventID: linkedEventID, report: &report)
    }

    func apply(
        _ name: String,
        to speaker: Speaker,
        source: SpeakerNameSource,
        evidence: String?,
        linkedEventID: String? = nil,
        pass: Pass,
        report: inout AutomaticSpeakerNamingReport
    ) async {
        let stage: AutomaticSpeakerNamingReport.Stage = source == .voice ? .voice : .calendar
        guard let shown = PersonAliasNormalizer.displayName(name),
              pass.owner.flatMap(PersonAliasNormalizer.normalize) != PersonAliasNormalizer.normalize(shown),
              !pass.excludedEntities.contains(PersonAliasNormalizer.normalize(shown) ?? ""),
              !SpeakerNameProposalPolicy.isDeclined(shown, in: pass.declined)
        else {
            report.skips.append(.refused(stage))
            return
        }
        let proposal = SpeakerNameProposal(
            meetingID: speaker.meetingID, speakerID: speaker.id, speakerLabel: speaker.label,
            name: shown, source: source, evidence: evidence, state: .applied, createdAt: now())
        do {
            // Compare-and-swap on an unnamed label, written with its Undo: a name
            // the user set is never overwritten, and no name lands without its chip.
            switch try await proposals.applyAutomaticSpeakerName(proposal, linkedEventID: linkedEventID) {
            case .applied: report.applied.append(proposal)
            case .declined, .relinked, .refused: report.skips.append(.refused(stage))
            }
        } catch {
            report.skips.append(.failed(stage))
        }
    }

    func finish(_ meetingID: MeetingID, owed: Int?, report: inout AutomaticSpeakerNamingReport) async {
        guard let owed, !report.skips.contains(where: { $0.pressureRetryDelay != nil }) else { return }
        do {
            if report.skips.contains(where: \.isDeferral),
               let deferrals = try await proposals.deferSpeakerNaming(meetingID: meetingID, transcriptRevision: owed),
               deferrals < Self.maxDeferredPasses {
                return
            }
            try await proposals.completeSpeakerNaming(meetingID: meetingID, transcriptRevision: owed)
        } catch {
            report.skips.append(.failed(.record))
        }
    }

    func replaceSuggestions(
        _ suggestions: [SpeakerNameProposal],
        meetingID: MeetingID,
        linkedEventID: String? = nil,
        report: inout AutomaticSpeakerNamingReport
    ) async {
        do {
            try await proposals.replaceSpeakerNameSuggestions(
                suggestions, for: meetingID, linkedEventID: linkedEventID)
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

    func skip(
        _ error: any Error,
        stage: AutomaticSpeakerNamingReport.Stage
    ) async -> AutomaticSpeakerNamingReport.Skip {
        if let deferral = error as? any PostCaptureDeferrableError {
            return deferral.postCaptureRetryDelay.map { .heldBack(stage, retryAfter: $0) } ?? .deferred(stage)
        }
        guard error is AskTimeoutError else { return .failed(stage) }
        return await isDeferred(stage) ? .deferred(stage) : .timedOut(stage)
    }

    static func unnamedRemote(_ speakers: [Speaker]) -> [Speaker] {
        speakers.filter { !$0.isMe && $0.displayName.flatMap(PersonAliasNormalizer.displayName) == nil }
    }
}

private extension AutomaticSpeakerNamingReport.Skip {
    var isDeferral: Bool {
        if case .deferred = self { return true }
        return false
    }

    var pressureRetryDelay: TimeInterval? {
        if case .heldBack(_, let delay) = self { return delay }
        return nil
    }
}
