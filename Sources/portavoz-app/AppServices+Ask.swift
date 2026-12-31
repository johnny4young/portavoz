import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit

typealias AppAskAnswering = AskMeetingAnswering & AskNoteAnswering & AskWebAnswering
    & AskFollowUpSuggesting

@MainActor
final class AppAskModelClient: AskModelClient {
    private let useCase: AskMeetings
    private let noteUseCase: AskNotes
    private let webUseCase: AskWeb
    private let evidence: LoadAskEvidence
    private let followUps: SuggestAskFollowUps
    private let memoryEntities: LoadAutomationEntities
    private let memoryCommitments: LoadPersonCommitments
    private let memoryCommitmentBlockers: LoadCommitmentBlockers
    private let memoryTopics: LoadConfirmedTopicCatalog
    private let memoryDecisionHistory: LoadDecisionHistory
    private let memoryTopicFirstDiscussion: LoadTopicFirstDiscussion
    private let memoryDecisionConflicts: LoadDecisionConflicts
    private let memoryChangesSince: LoadChangeSince

    init(
        useCase: AskMeetings,
        noteUseCase: AskNotes,
        webUseCase: AskWeb,
        followUps: SuggestAskFollowUps,
        store: MeetingStore,
        graphTelemetry: MeetingMemoryGraphQueryTelemetry =
            AppMeetingMemoryGraphQueryTelemetry.shared.telemetry
    ) {
        self.useCase = useCase
        self.noteUseCase = noteUseCase
        self.webUseCase = webUseCase
        self.followUps = followUps
        evidence = LoadAskEvidence(reader: store)
        memoryEntities = LoadAutomationEntities(catalog: store)
        memoryCommitments = LoadPersonCommitments(
            repository: store,
            telemetry: graphTelemetry)
        memoryCommitmentBlockers = LoadCommitmentBlockers(
            repository: store,
            telemetry: graphTelemetry)
        memoryTopics = LoadConfirmedTopicCatalog(catalog: store)
        memoryDecisionHistory = LoadDecisionHistory(
            repository: store,
            telemetry: graphTelemetry)
        memoryTopicFirstDiscussion = LoadTopicFirstDiscussion(
            repository: store,
            telemetry: graphTelemetry)
        memoryDecisionConflicts = LoadDecisionConflicts(
            repository: store,
            telemetry: graphTelemetry)
        memoryChangesSince = LoadChangeSince(
            repository: store,
            telemetry: graphTelemetry)
    }

    func searchAskMeetings(
        _ query: String,
        source: AskSourceScope,
        limit: Int
    ) async throws -> [AskSearchResult] {
        try await useCase.search(query, source: source, limit: limit)
    }

    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int
    ) async throws -> AskMeetingAnswer {
        try await useCase.answer(question, source: source, limit: limit)
    }

    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> AskMeetingAnswer {
        try await useCase.answer(
            question,
            source: source,
            limit: limit,
            onEvidence: onEvidence)
    }

    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int,
        onEvidence: @escaping AskEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskMeetingAnswer {
        try await useCase.answer(
            question,
            source: source,
            limit: limit,
            dateScope: .auto,
            onEvidence: onEvidence,
            onAnswer: onAnswer)
    }

    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int,
        dateScope: AskDateScope,
        onEvidence: @escaping AskEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskMeetingAnswer {
        try await useCase.answer(
            question,
            source: source,
            limit: limit,
            dateScope: dateScope,
            onEvidence: onEvidence,
            onAnswer: onAnswer)
    }

    func loadAskSourceMeetings(
        limit: Int
    ) async throws -> [AskSourceMeetingOption] {
        try await memoryEntities.meetings(AutomationEntityLookup(limit: limit))
            .map {
                AskSourceMeetingOption(
                    id: $0.id,
                    title: $0.title,
                    startedAt: $0.startedAt)
            }
    }

    func answerAskNotes(
        _ question: String,
        limit: Int,
        onEvidence: @escaping AskNoteEvidenceReceiver
    ) async throws -> AskNoteAnswer {
        try await noteUseCase.answer(question, limit: limit, dateScope: .auto, onEvidence: onEvidence)
    }

    func answerAskNotes(
        _ question: String,
        limit: Int,
        dateScope: AskDateScope,
        onEvidence: @escaping AskNoteEvidenceReceiver
    ) async throws -> AskNoteAnswer {
        try await noteUseCase.answer(question, limit: limit, dateScope: dateScope, onEvidence: onEvidence)
    }

    func answerAskWeb(
        _ request: AskWebRequest,
        onEvidence: @escaping AskWebEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskWebAnswer {
        try await webUseCase.answer(
            request,
            onEvidence: onEvidence,
            onAnswer: onAnswer)
    }

    func loadAskEvidence(
        _ citations: [AskCitation],
        answer: String?
    ) async throws -> AskEvidence {
        try await evidence(citations: citations, answer: answer)
    }

    func suggestAskFollowUps(
        question: String,
        answer: String,
        citations: [AskCitation]
    ) async throws -> [String] {
        try await followUps(question: question, answer: answer, citations: citations)
    }
}

extension AppAskModelClient: AskMemoryModelClient {
    func searchAskMemoryPeople(
        _ query: String,
        limit: Int
    ) async throws -> [Person] {
        try await memoryEntities.people(AutomationEntityLookup(
            matching: query,
            limit: limit))
    }

    func loadAskMemoryPersonCommitments(
        personID: PersonID,
        limit: Int
    ) async throws -> MeetingMemoryGraphQueryResult {
        try await memoryCommitments.execute(PersonCommitmentsQuery(
            personID: personID,
            itemLimit: limit))
    }

    func loadAskMemoryCommitmentBlockers(
        commitmentID: CommitmentID,
        limit: Int
    ) async throws -> MeetingMemoryGraphQueryResult {
        try await memoryCommitmentBlockers.execute(CommitmentBlockerQuery(
            commitmentID: commitmentID,
            itemLimit: limit))
    }

    func searchAskMemoryTopics(
        _ query: String,
        limit: Int
    ) async throws -> [Topic] {
        try await memoryTopics.execute(ConfirmedTopicCatalogLookup(
            matching: query,
            limit: limit))
    }

    func searchAskMemoryMeetingAnchors(
        _ query: String,
        limit: Int
    ) async throws -> [Meeting] {
        try await memoryEntities.meetings(AutomationEntityLookup(
            matching: query,
            limit: limit))
    }

    func loadAskMemoryDecisionHistory(
        topicID: TopicID,
        limit: Int
    ) async throws -> MeetingMemoryGraphQueryResult {
        try await memoryDecisionHistory.execute(DecisionHistoryQuery(
            topicID: topicID,
            itemLimit: limit))
    }

    func loadAskMemoryTopicFirstDiscussion(
        topicID: TopicID
    ) async throws -> MeetingMemoryGraphQueryResult {
        try await memoryTopicFirstDiscussion.execute(TopicFirstDiscussionQuery(
            topicID: topicID))
    }

    func loadAskMemoryDecisionConflicts(
        topicID: TopicID,
        limit: Int
    ) async throws -> MeetingMemoryGraphQueryResult {
        try await memoryDecisionConflicts.execute(DecisionConflictsQuery(
            topicID: topicID,
            itemLimit: limit))
    }

    func loadAskMemoryChangesSince(
        topicID: TopicID,
        sinceMeetingID: MeetingID,
        limit: Int
    ) async throws -> MeetingMemoryGraphQueryResult {
        try await memoryChangesSince.execute(ChangeSinceQuery(
            topicID: topicID,
            sinceMeetingID: sinceMeetingID,
            itemLimit: limit))
    }
}

struct AppSemanticSearchComposition {
    let coordinator: SemanticCorpusIndexingCoordinator
    let ask: AskMeetings
    let notesAsk: AskNotes
    let webAsk: AskWeb
    let followUps: SuggestAskFollowUps
    let library: LocalLibrarySemanticSearch
    let background: SemanticCorpusIndexingSupervisor
    let memoryGraphBackground: MeetingMemoryGraphProjectionSupervisor
}

struct AppBackgroundWorkComposition {
    let model: BackgroundWorkCenterModel
    let captureState: AppResourceCaptureState
    let enablesFixture: Bool
}

extension AppServices {
    static func makeAskModelClient(
        composition: AppSemanticSearchComposition,
        store: MeetingStore
    ) -> AppAskModelClient {
        AppAskModelClient(
            useCase: composition.ask,
            noteUseCase: composition.notesAsk,
            webUseCase: composition.webAsk,
            followUps: composition.followUps,
            store: store)
    }

    /// Wires the one Pro check into the recording and keeps the license checked while the app runs.
    func startProEntitlement() {
        recording.proAccess = proEntitlement
        markdownVaultAutoSync.proAccess = proEntitlement
        mcpLiveWindowModel.proAccess = proEntitlement
        meetingSync.proAccess = proEntitlement
        // Features left on are checked once the license is read and whenever Pro ends.
        proEntitlement.onPlanChanged = { [weak self] in await self?.enforceProFeatures() }
        Task { [proEntitlement] in await proEntitlement.keepValidated() }
    }

    func enforceProFeatures() async {
        markdownVaultAutoSync.enforcePro()
        await mcpLiveWindowModel.enforcePro()
        await meetingSync.enforcePro()
    }

    func makeAskModel() -> AskModel {
        let model = AskModel(
            client: askClient,
            memoryClient: askClient,
            webSourcePolicy: usesTemporaryMeetingStore
                ? .loopbackFixture
                : .publicHTTPS)
        model.proAccess = proEntitlement
        return model
    }

    static func makeSemanticSearchComposition(
        store: MeetingStore,
        usesTemporaryStore: Bool,
        semanticRuntime: any SemanticEmbeddingRuntimeClient,
        selectedAnswering: any AppAskAnswering,
        telemetry: ResourceWorkloadTelemetry,
        backgroundWork: AppBackgroundWorkComposition
    ) -> AppSemanticSearchComposition {
        let pipelineTelemetry = AppAskPipelineTelemetry.shared.telemetry
        let maintenanceGate = AppResourceGovernorMaintenanceGate.make(
            captureState: backgroundWork.captureState)
        let coordinator = SemanticCorpusIndexingCoordinator(
            operation: IndexSemanticCorpus(
                store: store,
                telemetry: telemetry,
                maintenanceGate: maintenanceGate))
        let maintenanceState = SemanticCorpusMaintenanceState()
        let readiness = ResolveSemanticCorpusReadiness(
            store: store,
            runtime: semanticRuntime,
            maintenanceState: maintenanceState)
        let (ask, notesAsk, webAnswering) = makeAskUseCases(
            store: store,
            usesTemporaryStore: usesTemporaryStore,
            semanticRuntime: semanticRuntime,
            readiness: readiness,
            pipelineTelemetry: pipelineTelemetry,
            selectedAnswering: selectedAnswering)
        let webAsk = makeWebAsk(
            store: store,
            usesTemporaryStore: usesTemporaryStore,
            answering: webAnswering)
        let library = LocalLibrarySemanticSearch(
            store: store,
            runtime: semanticRuntime,
            semanticReadiness: readiness)
        let background = makeSemanticBackground(
            store: store,
            usesTemporaryStore: usesTemporaryStore,
            runtime: semanticRuntime,
            coordinator: coordinator,
            maintenanceState: maintenanceState,
            backgroundWork: backgroundWork)
        let memoryGraphBackground = makeMemoryGraphBackground(
            store: store,
            usesTemporaryStore: usesTemporaryStore,
            telemetry: telemetry,
            maintenanceGate: maintenanceGate,
            backgroundWork: backgroundWork)
        return AppSemanticSearchComposition(
            coordinator: coordinator,
            ask: ask,
            notesAsk: notesAsk,
            webAsk: webAsk,
            followUps: SuggestAskFollowUps(
                suggesting: usesTemporaryStore
                    ? UITestAskMeetingAnswering()
                    : selectedAnswering),
            library: library,
            background: background,
            memoryGraphBackground: memoryGraphBackground)
    }

    private static func makeAskUseCases(
        store: MeetingStore,
        usesTemporaryStore: Bool,
        semanticRuntime: any SemanticEmbeddingRuntimeClient,
        readiness: ResolveSemanticCorpusReadiness,
        pipelineTelemetry: AskPipelineTelemetry,
        selectedAnswering: any AppAskAnswering
    ) -> (AskMeetings, AskNotes, any AskWebAnswering) {
        if usesTemporaryStore {
            return (
                AskMeetings(
                    retrieval: UITestAskMeetingRetrieval(store: store),
                    answering: UITestAskMeetingAnswering()),
                AskNotes(
                    retrieval: LocalAskNoteRetrieval(store: store),
                    answering: UITestAskNoteAnswering()),
                UITestAskWebAnswering())
        }
        return (
            .local(
                store: store,
                semanticRuntime: semanticRuntime,
                semanticReadiness: readiness,
                pipelineTelemetry: pipelineTelemetry,
                answering: selectedAnswering),
            AskNotes(
                retrieval: LocalAskNoteRetrieval(store: store),
                answering: selectedAnswering,
                telemetry: pipelineTelemetry),
            selectedAnswering)
    }

    private static func makeWebAsk(
        store: MeetingStore,
        usesTemporaryStore: Bool,
        answering: any AskWebAnswering
    ) -> AskWeb {
        let (session, servesFixture) = makeAskWebSession(
            usesTemporaryStore: usesTemporaryStore)
        // The fixture's dates are fixed, so its retrieval instant must be too.
        let fixedDate = servesFixture
            ? UITestAskWebFixtureURLProtocol.retrievalDate
            : nil
        return AskWeb(
            retrieval: URLSessionAskWebSourceRetrieval(
                gateway: URLSessionDataEgressGateway(
                    session: session,
                    receiptRecorder: store),
                policy: usesTemporaryStore
                    ? .loopbackFixture
                    : .publicHTTPS,
                now: { fixedDate ?? Date() }),
            answering: answering)
    }

    private static func makeSemanticBackground(
        store: MeetingStore,
        usesTemporaryStore: Bool,
        runtime: any SemanticEmbeddingRuntimeClient,
        coordinator: SemanticCorpusIndexingCoordinator,
        maintenanceState: SemanticCorpusMaintenanceState,
        backgroundWork: AppBackgroundWorkComposition
    ) -> SemanticCorpusIndexingSupervisor {
        let indexer = AppSemanticCorpusBackgroundIndexer(
            store: store,
            runtime: runtime,
            coordinator: coordinator,
            captureState: backgroundWork.captureState)
        return SemanticCorpusIndexingSupervisor(
            isEnabled: !usesTemporaryStore || backgroundWork.enablesFixture,
            maintenanceState: maintenanceState,
            didStart: {
                backgroundWork.model.begin(
                    .semanticIndex,
                    stage: .semanticIndexing)
            },
            didObserve: { token, run in
                backgroundWork.model.observeSemantic(token, run: run)
            },
            didSettle: { token, run in
                backgroundWork.model.finishSemantic(token, run: run)
            },
            drain: indexer.drain(owner:))
    }

    private static func makeMemoryGraphBackground(
        store: MeetingStore,
        usesTemporaryStore: Bool,
        telemetry: ResourceWorkloadTelemetry,
        maintenanceGate: DurableMaintenanceGate,
        backgroundWork: AppBackgroundWorkComposition
    ) -> MeetingMemoryGraphProjectionSupervisor {
        let projector = AppMeetingMemoryGraphBackgroundProjector(
            store: store,
            projector: ProjectMeetingMemoryGraph(
                store: store,
                telemetry: telemetry,
                maintenanceGate: maintenanceGate),
            captureState: backgroundWork.captureState)
        return MeetingMemoryGraphProjectionSupervisor(
            isEnabled: !usesTemporaryStore || backgroundWork.enablesFixture,
            didStart: {
                backgroundWork.model.begin(
                    .memoryGraph,
                    stage: .projectingMemoryGraph)
            },
            didObserve: { token, run in
                backgroundWork.model.observeMemoryGraph(token, run: run)
            },
            didSettle: { token, run in
                backgroundWork.model.finishMemoryGraph(token, run: run)
            },
            drain: projector.drain(owner:))
    }

    private static func makeAskWebSession(
        usesTemporaryStore: Bool
    ) -> (session: URLSession, servesFixture: Bool) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpMaximumConnectionsPerHost = AskWeb.maximumSources
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 10
        configuration.waitsForConnectivity = false
        let servesFixture = usesTemporaryStore
            && UITestAskWebFixtureURLProtocol.install(
                into: configuration,
                environment: ProcessInfo.processInfo.environment)
        return (URLSession(configuration: configuration), servesFixture)
    }
}

/// Disposable UI-test adapter: exercises the real temporary FTS library while
/// avoiding model downloads. Production composition never selects it.
private struct UITestAskMeetingRetrieval: AskMeetingRetrieving {
    let store: MeetingStore

    func search(query: String, limit: Int) async throws -> [AskSearchResult] {
        try await store.search(query, limit: limit).map(Self.searchResult)
    }

    func retrieve(question: String, limit: Int) async throws -> [AskCitation] {
        try await store.search(
            question,
            limit: limit,
            requireAll: false
        ).map { hit in
            AskCitation(
                segmentID: hit.segmentID,
                meetingID: hit.meetingID,
                meetingTitle: hit.meetingTitle,
                timestamp: hit.startTime,
                transcriptRevision: hit.transcriptRevision,
                text: hit.text)
        }
    }

    func retrieve(
        question: String,
        limit: Int,
        trace _: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> [AskCitation] {
        let citations = try await retrieve(question: question, limit: limit)
        await onEvidence(AskEvidenceUpdate(
            phase: .lexical,
            citations: citations))
        try await Self.pauseAfterLexicalEvidenceIfRequested(
            hasEvidence: !citations.isEmpty)
        await onEvidence(AskEvidenceUpdate(
            phase: .fused,
            citations: citations))
        return citations
    }

    func search(
        query: String,
        source: AskSourceScope,
        limit: Int,
        trace _: AskPipelineTrace
    ) async throws -> [AskSearchResult] {
        try await store.search(
            query,
            meetingID: try LocalAskMeetingRetrieval.meetingID(for: source),
            limit: limit)
            .map(Self.searchResult)
    }

    func retrieve(
        question: String,
        source: AskSourceScope,
        limit: Int,
        trace: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> [AskCitation] {
        try await retrieve(
            question: question,
            source: source,
            limit: limit,
            filter: AskQueryFilter(),
            trace: trace,
            onEvidence: onEvidence)
    }

    func retrieve(
        question: String,
        source: AskSourceScope,
        limit: Int,
        filter: AskQueryFilter,
        trace _: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> [AskCitation] {
        let meetingID = try LocalAskMeetingRetrieval.meetingID(for: source)
        let query = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let hits: [SearchHit] = if !query.isEmpty {
            try await store.search(
                query,
                meetingID: meetingID,
                limit: limit,
                requireAll: false,
                dateRange: filter.dateRange)
        } else if let dateRange = filter.dateRange {
            try await store.dateRangeFallbackHits(
                in: dateRange,
                meetingID: meetingID,
                limit: limit)
        } else { [] }
        let citations = hits.map { hit in
            AskCitation(
                segmentID: hit.segmentID,
                meetingID: hit.meetingID,
                meetingTitle: hit.meetingTitle,
                timestamp: hit.startTime,
                transcriptRevision: hit.transcriptRevision,
                meetingStartedAt: hit.meetingStartedAt,
                text: hit.text)
        }
        await onEvidence(AskEvidenceUpdate(phase: .lexical, citations: citations))
        try await Self.pauseAfterLexicalEvidenceIfRequested(hasEvidence: !citations.isEmpty)
        await onEvidence(AskEvidenceUpdate(phase: .fused, citations: citations))
        return citations
    }

    private static func searchResult(_ hit: SearchHit) -> AskSearchResult {
        AskSearchResult(
            meetingID: hit.meetingID,
            meetingTitle: hit.meetingTitle,
            segmentID: hit.segmentID,
            snippet: hit.snippet,
            timestamp: hit.startTime)
    }

    private static func pauseAfterLexicalEvidenceIfRequested(
        hasEvidence: Bool
    ) async throws {
        try await UITestFeatureHandshake.pauseIfRequested(
            argument: "-simulate-ask-progressive-handshake",
            readyEnvironmentKey: hasEvidence
                ? "PORTAVOZ_UI_TEST_ASK_EVIDENCE_READY_PATH"
                : "PORTAVOZ_UI_TEST_ASK_EMPTY_READY_PATH",
            continueEnvironmentKey: hasEvidence
                ? "PORTAVOZ_UI_TEST_ASK_EVIDENCE_CONTINUE_PATH"
                : "PORTAVOZ_UI_TEST_ASK_EMPTY_CONTINUE_PATH")
    }
}

private struct UITestAskNoteAnswering: AskNoteAnswering {
    func answer(
        question _: String,
        citations _: [AskNoteCitation]
    ) async throws -> String? {
        try await UITestFeatureHandshake.pauseIfRequested(
            argument: "-simulate-ask-progressive-handshake",
            readyEnvironmentKey:
                "PORTAVOZ_UI_TEST_ASK_NOTES_READY_PATH",
            continueEnvironmentKey:
                "PORTAVOZ_UI_TEST_ASK_NOTES_CONTINUE_PATH")
        return "Debes revisar el budget Q3 [1]."
    }
}

private struct UITestAskMeetingAnswering: AskMeetingAnswering, AskFollowUpSuggesting {
    func followUps(
        question _: String,
        answer _: String,
        citations _: [AskCitation]
    ) async throws -> [String] {
        ["Who owns the rollout?", "What else is due Friday?"]
    }

    func answer(
        question _: String,
        citations _: [AskCitation]
    ) async throws -> String? {
        return "El presupuesto se revisó y el rollout quedó para el viernes [1]."
    }

    func answer(
        question _: String,
        citations _: [AskCitation],
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> String? {
        await onAnswer(AskAnswerUpdate(text: "El presupuesto se revisó"))
        try await UITestFeatureHandshake.pauseIfRequested(
            argument: "-simulate-ask-progressive-handshake",
            readyEnvironmentKey:
                "PORTAVOZ_UI_TEST_ASK_ANSWER_READY_PATH",
            continueEnvironmentKey:
                "PORTAVOZ_UI_TEST_ASK_ANSWER_CONTINUE_PATH")
        let final = "El presupuesto se revisó y el rollout quedó para el viernes [1]."
        await onAnswer(AskAnswerUpdate(text: final))
        return final
    }
}

private struct UITestAskWebAnswering: AskWebAnswering {
    func answer(
        question: String,
        citations _: [AskWebCitation]
    ) async throws -> String? {
        Self.answer(for: question)
    }

    func answer(
        question: String,
        citations _: [AskWebCitation],
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> String? {
        let answer = Self.answer(for: question)
        await onAnswer(AskAnswerUpdate(text: answer))
        return answer
    }

    private static func answer(for question: String) -> String {
        question.localizedCaseInsensitiveContains("Harbor")
            ? "Harbor launches September 14 at 09:00 UTC [1]."
            : "Costa se lanza el 18 de septiembre a las 10:00 UTC [1]."
    }
}
