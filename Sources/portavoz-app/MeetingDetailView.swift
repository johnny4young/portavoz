import ApplicationKit
import IntelligenceKit
import PortavozCore
import SwiftUI

/// Composition surface for one reviewed meeting.
///
/// Route effects live in `MeetingDetailCoordinator`, modal presentation in
/// `MeetingDetailFlowHost`, and feature rendering in explicit sections. This
/// view retains only observation lifecycle and transcript/playback navigation,
/// whose state spans multiple sections.
struct MeetingDetailView: View {
    let meetingID: MeetingID
    let model: MeetingDetailModel
    let flow: MeetingDetailFlowState
    let presentation: MeetingDetailPresentation
    let sceneValues: MeetingDetailSceneValues
    let sceneActions: MeetingDetailSceneActions
    let navigation: DetailNavigation

    @State private var playbackNavigation = MeetingDetailPlaybackNavigation()
    @State private var railTab = MeetingDetailRailTab.marginalia
    @State private var showingSummaryTodos = false
    @State private var playerStrip = MeetingDetailPlayerStripCache()
    private var detail: MeetingReviewReadModel? { model.state.readModel }
    private var summary: MeetingReviewSummary? { detail?.summary }
    private var player: MeetingPlaybackSession? { model.state.playback?.session }
    private var playbackTaskID: String? { detail?.meeting.audioDirectory }
    private var coordinator: MeetingDetailCoordinator {
        MeetingDetailCoordinator(
            meetingID: meetingID, model: model, flow: flow, sceneValues: sceneValues, sceneActions: sceneActions)
    }
    private var refine: MeetingDetailRefinePresentation { MeetingDetailRefinePresentation(sceneValues.refinePhase) }
    var body: some View {
        Group {
            if let detail, let transcriptPresentation = model.state.transcriptPresentation {
                loaded(detail, transcriptPresentation: transcriptPresentation)
            } else {
                ProgressView()
            }
        }
        .task { await model.observe() }
        .task(id: playbackTaskID) { await refreshPlayback() }
        .task(id: model.state.revision) { await refreshPresentation() }
        .onChange(of: sceneValues.pendingSeek) { _, _ in
            deliverPendingMeetingSeekIfPossible()
        }
        // Names you asked for, and the offers a rename brings, open where they wait,
        // unless processing that needs attention holds Marginalia.
        .onChange(of: coordinator.peopleValues.followUps) { old, new in
            guard !new.isSubset(of: old), detail.flatMap(MeetingDetailTrustValues.make) == nil else { return }
            railTab = .people
        }
        .onDisappear { model.didDisappear() }
    }
}

private extension MeetingDetailView {
    private func loaded(
        _ detail: MeetingReviewReadModel,
        transcriptPresentation: MeetingDetailTranscriptPresentation
    ) -> some View {
        let title = MeetingRowTitle.page(detail.meeting.title)
        return MeetingDetailFlowHost(
            flow: flow,
            values: flowValues(detail),
            actions: flowActions(detail, transcript: transcriptPresentation.current)
        ) {
            loadedBody(detail, title: title, transcriptPresentation: transcriptPresentation)
        }
        .onAppear { model.firstContentDidAppear() }
        .meetingTitleBar(
            title: title, current: .meeting(meetingID), navigation: navigation,
            open: sceneActions.openRoute, step: sceneActions.stepHistory
        ) {
            MeetingDetailScopedContent { actionToolbar(detail) }
        }
        .task(id: mirrorTaskID) { await coordinator.loadMirrorAverageIfNeeded() }
    }

    private func loadedBody(
        _ detail: MeetingReviewReadModel,
        title: String,
        transcriptPresentation: MeetingDetailTranscriptPresentation
    ) -> some View {
        let transcript = transcriptPresentation.current
        let structureProjection = transcriptPresentation.structure
        let marginNotes = model.state.marginNotes
        return ScrollViewReader { scrollProxy in
            VStack(spacing: 0) {
                MeetingDetailViewportLayout {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 12) {
                            headerSection(detail, title: title, transcript: transcript)
                            MeetingMergeBanner(
                                merge: model.state.meetingMerge, onDismiss: coordinator.dismissMergeCandidate,
                                onMerge: { flow.presentMergeMeeting(preselectedPeerID: $0) })
                            if let report = detail.meeting.captureReport, report.requiresAttention {
                                CaptureReportNotice(report: report)
                            }
                            MeetingDetailOperationStatus(
                                progress: refine.status ?? flow.applyingStatus,
                                error: refine.error ?? flow.operationError ?? model.state.lastActionError)
                            MeetingDetailPageLayout {
                                VStack(alignment: .leading, spacing: 10) {
                                    summaryOrGenerate(detail)
                                    if !showingSummaryTodos { commitmentInboxSection(detail, margin: marginNotes) }
                                }.id("detail-anchor-summary")
                                detailRail(detail, transcript: transcript).id("detail-anchor-notes")
                                transcriptSection(
                                    detail, content: transcript, structureProjection: structureProjection,
                                    marginNotes: marginNotes
                                ).id("detail-anchor-transcript").layoutValue(
                                    key: MeetingTranscriptHoldsMarginNotes.self, value: !marginNotes.byRow.isEmpty)
                            }
                        }
                        .padding(.vertical, 16).meetingPageColumn()
                    }
                    .accessibilityIdentifier("detail-page-scroll")
                    // An inset, not a row above: always-visible scroll bars then keep the page on the player's column.
                    .safeAreaInset(edge: .top, spacing: 0) {
                        MeetingDetailSectionJumpBar(transcriptCount: transcript.rows.count, scrollProxy: scrollProxy) {
                            railTab = .marginalia
                        }
                    }
                }
                playerSection(transcript: transcript)
            }
        }
    }

    private func transcriptSection(
        _ detail: MeetingReviewReadModel,
        content: MeetingTranscriptContent,
        structureProjection: MeetingTranscriptStructureProjection,
        marginNotes: MeetingMarginNotes
    ) -> some View {
        MeetingTranscriptSection(
            values: MeetingTranscriptValues(
                meetingID: meetingID,
                content: content,
                speakers: detail.speakers,
                voiceCast: detail.core.voiceCast,
                correctionContext: {
                    detail.transcriptCorrectionEditorContext(for: $0)
                },
                structureProjection: structureProjection,
                player: player,
                focusedRowID: playbackNavigation.focusedRowID,
                revealCount: playbackNavigation.revealCount,
                performanceScrollEnabled: sceneValues.performanceProfile
                    .shouldExerciseTranscriptScroll,
                translation: MeetingTranscriptTranslationState(detail),
                margin: coordinator.marginContext(
                    detail, notes: marginNotes, focusEvidence: focusEvidence)),
            actions: MeetingTranscriptActions(
                seekAndPlay: seekAndPlay,
                renameSpeaker: flow.presentRenameSpeaker,
                presentCorrection: { row in
                    flow.presentTranscriptCorrection(
                        editorContext: detail.transcriptCorrectionEditorContext(for: row),
                        structuralContext: structureProjection.context(for: row),
                        accepted: structureProjection.accepted,
                        baseTranscriptRevision: detail.meeting.transcriptRevision)
                },
                restructure: { operation in
                    await coordinator.restructureTranscript(
                        accepted: structureProjection.accepted,
                        revision: detail.meeting.transcriptRevision,
                        operation: operation)
                },
                translate: { sceneActions.translateTranscript(detail.core, $0) },
                cancelTranslation: sceneActions.cancelTranscriptTranslation,
                openTranslationSettings: { sceneActions.openSettings(.audio) }))
    }

    private func playerSection(transcript: MeetingTranscriptContent) -> some View {
        MeetingDetailPlayerSection(
            values: MeetingDetailPlayerValues(
                player: player,
                strip: playerStrip.strip(for: model.state),
                chapters: transcript.chapters,
                isCompressingAudio: model.state.isCompressingAudio,
                compressionMessage: model.state.audioCompressionMessage,
                isTrimmingAudio: model.state.isTrimmingAudio,
                trimMessage: model.state.audioTrimMessage),
            actions: MeetingDetailPlayerActions(
                didSeek: { playbackNavigation.revealPlayhead(content: transcript, player: player) },
                exportClip: coordinator.exportClip))
    }

    private func detailRail(
        _ detail: MeetingReviewReadModel,
        transcript: MeetingTranscriptContent
    ) -> some View {
        MeetingDetailRailSection(
            values: MeetingDetailRailValues(
                trust: MeetingDetailTrustValues.make(detail: detail),
                notes: notesValues(detail, transcript: transcript),
                segments: detail.segments,
                chapters: transcript.chapters,
                companionCards: detail.companionCards,
                companionFreshness: Dictionary(
                    uniqueKeysWithValues: detail.companionCards.map {
                        ($0.id, detail.companionFreshness($0))
                    }),
                people: coordinator.peopleValues,
                transcriptRevision: detail.meeting.transcriptRevision,
                hasPlayback: player != nil,
                isRefreshingCompanion: flow.isRefreshingCompanion,
                selectedTab: railTab,
                presentation: presentation),
            actions: MeetingDetailRailActions(
                retryProcessing: coordinator.retryProcessing,
                refineSavedAudio: { coordinator.startRefine(detail) },
                openSupportDiagnostics: { sceneActions.openSettings(.data) },
                notes: MeetingDetailNotesActions(
                    enhance: { coordinator.enhanceNotes(language: $0, engine: $1, detail: detail) }),
                people: coordinator.peopleActions(detail),
                seekAndPlay: seekAndPlay,
                focusEvidence: focusEvidence,
                copyAnswer: coordinator.copyAnswer,
                refreshCompanionCards: { coordinator.refreshCompanionCards(detail) },
                removeCompanionCard: coordinator.removeCompanionCard,
                selectTab: { railTab = $0 }))
    }

    @ViewBuilder
    private func summaryOrGenerate(_ detail: MeetingReviewReadModel) -> some View {
        if let summary {
            generatedDocumentSection(summary, detail: detail)
        } else if flow.isRegenerating {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Generating summary…").foregroundStyle(.ink3)
            }
        } else if !detail.segments.isEmpty {
            MeetingDetailSummaryPlaceholder(
                processingJobs: detail.processingJobs,
                generate: {
                    coordinator.regenerate(
                        language: summaryLanguage(in: detail),
                        detail: detail,
                        summary: nil)
                })
        }
    }

    private func generatedDocumentSection(
        _ summary: MeetingReviewSummary,
        detail: MeetingReviewReadModel
    ) -> some View {
        MeetingGeneratedDocumentSection(
            values: MeetingGeneratedDocumentValues(
                summary: summary,
                transcriptRevision: detail.meeting.transcriptRevision,
                segments: detail.segments,
                recipes: coordinator.recipes,
                summaryLanguage: summaryLanguage(summary.draft.language, in: detail),
                suggestedRecipe: model.state.suggestedRecipe,
                showThinSuggestion: coordinator.shouldSuggestThinSummary(
                    summary,
                    detail: detail),
                regenerating: flow.isRegenerating,
                alternateEngine: coordinator.alternateEngine,
                presentation: presentation,
                freshness: detail.summaryFreshness,
                decisionConfirmations: model.state.decisionConfirmations,
                commitmentInbox: MeetingCommitmentInboxValues(
                    candidates: detail.commitmentInboxCandidates(),
                    ownerChoices: detail.commitmentOwnerChoices(),
                    presentation: presentation),
                speakers: detail.speakers, meetingDate: detail.meeting.startedAt),
            actions: coordinator.generatedDocumentActions(
                summary: summary,
                detail: detail,
                focusEvidence: focusEvidence,
                onShowingTodosChanged: { showingSummaryTodos = $0 }))
    }

    private func notesValues(
        _ detail: MeetingReviewReadModel, transcript: MeetingTranscriptContent
    ) -> MeetingDetailNotesValues {
        MeetingDetailNotesValues(
            notes: detail.notes,
            listsNotes: transcript.rows.isEmpty,
            hasTranscript: !detail.segments.isEmpty,
            isEnhancing: flow.isEnhancingNotes,
            notice: flow.notesNotice,
            alternateEngine: coordinator.alternateEngine,
            presentation: presentation)
    }

    /// Commitments that already sit beside their line are not repeated here.
    private func commitmentInboxSection(
        _ detail: MeetingReviewReadModel,
        margin: MeetingMarginNotes
    ) -> some View {
        MeetingCommitmentInboxSection(
            values: MeetingCommitmentInboxValues(
                candidates: margin.inbox(detail.commitmentInboxCandidates()),
                ownerChoices: detail.commitmentOwnerChoices(),
                presentation: presentation),
            actions: coordinator.commitmentInboxActions(focusEvidence: focusEvidence))
    }

    private func headerSection(
        _ detail: MeetingReviewReadModel, title: String, transcript: MeetingTranscriptContent
    ) -> some View {
        MeetingDetailHeaderSection(
            values: headerValues(detail, title: title),
            actions: MeetingDetailHeaderActions(
                renameMeeting: { flow.presentRenameMeeting(title: detail.meeting.title) },
                acceptTitleSuggestion: { coordinator.acceptSuggestedTitle($0, meeting: detail.meeting) },
                dismissTitleSuggestion: coordinator.dismissSuggestedTitle,
                renameSpeaker: flow.presentRenameSpeaker,
                stepThroughTurns: { playbackNavigation.stepThroughTurns(of: $0, content: transcript, player: player) },
                playTurn: { playbackNavigation.playTurn(at: $1, of: $0, content: transcript, player: player) },
                toggleOnly: { player?.toggleFocus(on: $0.speakerID, turns: $0.turns) },
                suggestNames: coordinator.suggestNames,
                acceptVoiceSuggestion: { coordinator.acceptVoiceSuggestion($0, in: detail) },
                dismissVoiceSuggestion: coordinator.dismissVoiceSuggestion,
                voiceMerges: coordinator.voiceMergeActions, calendarLink: coordinator.calendarLinkActions),
            receipt: {
                MeetingDetailActivityLine(values: MeetingDetailActivityValues(
                    privacyReceipt: detail.privacyReceipt, skillReceipts: model.state.skillReceipts,
                    presentation: presentation, excludeFromSystemIndex: detail.meeting.excludeFromSystemIndex))
            })
    }

    private func headerValues(_ detail: MeetingReviewReadModel, title: String) -> MeetingDetailHeaderValues {
        MeetingDetailHeaderValues(
            title: title,
            kicker: presentation.meetingKicker(
                startedAt: detail.meeting.startedAt,
                endedAt: detail.meeting.endedAt,
                language: detail.meeting.language),
            titleSuggestion: model.state.suggestedTitle,
            speakers: detail.speakers,
            hasUnnamedVoice: detail.core.activeSpeakers.contains { !$0.isMe && $0.displayName == nil },
            voiceTable: detail.core.voiceTable,
            health: detail.core.health,
            playback: player.map { MeetingVoicesPlayback(focus: $0.voiceFocus, timeline: $0.timeline) },
            isSuggestingNames: model.state.isSuggestingNames,
            hasNameSuggestions: !model.state.nameSuggestions.isEmpty,
            voiceSuggestions: model.state.voiceSuggestions, voiceMerges: model.voiceMergeValues(detail.core),
            calendarLink: coordinator.calendarLinkValues)
    }

    private func actionToolbar(_ detail: MeetingReviewReadModel) -> some View {
        MeetingDetailActionSection(
            values: MeetingDetailActionValues(
                isRefining: refine.status != nil,
                hasAudio: detail.meeting.audioDirectory != nil,
                trailingSilence: MeetingDetailAudioTrimState.trailingSilence(for: model.state),
                canCompressAudio: MeetingDetailAudioCompressionState.canCompress(model.state),
                isCompressingAudio: model.state.isCompressingAudio,
                hasSummary: summary != nil,
                hasCorrections: !detail.correctionRevision.isAccepted,
                includeCorrectionProvenance: flow.includeCorrectionProvenance,
                exportTranslation: flow.exportTranslation(for: detail),
                skillOffers: model.state.skillOffers,
                excludeFromSystemIndex: detail.meeting.excludeFromSystemIndex),
            actions: MeetingDetailActionActions(
                startRefine: { coordinator.startRefine(detail) },
                startSpanishRefine: { coordinator.startRefine(detail, languagePolicy: .fixed(.spanish)) },
                startEnglishRefine: { coordinator.startRefine(detail, languagePolicy: .fixed(.english)) },
                cancelRefine: sceneActions.cancelRefine,
                setIncludeCorrectionProvenance: { flow.includeCorrectionProvenance = $0 },
                export: { coordinator.handleExportAction($0, detail: detail) },
                renameMeeting: { flow.presentRenameMeeting(title: detail.meeting.title) },
                toggleSpotlightExclusion: { coordinator.toggleSpotlightExclusion(detail.meeting) },
                askToTrimSilence: { flow.dialog = .trimSilence },
                askToMergeMeeting: { flow.presentMergeMeeting() },
                compressAudio: { changeAudio(coordinator.compressAudio) },
                deleteMeeting: { Task { await deleteMeeting() } },
                openSkillOffer: { coordinator.openSkillOffer($0, detail: detail) },
                dismissSkillOffer: coordinator.dismissSkillOffer,
                loadSkillOffers: coordinator.loadSkillOffers))
    }

    private func deleteMeeting() async {
        if await coordinator.deleteMeeting() {
            sceneActions.closeDetail()
        }
    }

    private func flowValues(_ detail: MeetingReviewReadModel) -> MeetingDetailFlowValues {
        MeetingDetailFlowValues(
            detail: detail,
            summary: summary,
            refineDraft: refine.draft,
            mirror: MeetingDetailMirrorValues.qualifying(
                detail: detail,
                enabled: sceneValues.mirrorAfterMeeting,
                justRecorded: sceneValues.justRecorded,
                language: presentation.languageIdentifier,
                averageShare: flow.mirrorAverageShare),
            presentation: presentation, canListenToSpeakers: player != nil)
    }

    private func flowActions(
        _ detail: MeetingReviewReadModel, transcript: MeetingTranscriptContent
    ) -> MeetingDetailFlowActions {
        MeetingDetailFlowActions(
            renameMeeting: { coordinator.renameMeeting(detail.meeting, title: $0) },
            renameSpeaker: coordinator.renameSpeaker,
            rememberVoice: coordinator.rememberVoice,
            speakerNameCandidates: sceneActions.speakerNameCandidates,
            listenToSpeaker: {
                playbackNavigation.stepThroughTurns(
                    of: $0, in: detail.core.voiceTable, content: transcript, player: player)
            },
            createStructure: { coordinator.createStructure($0, detail: detail, summary: summary) },
            publishGist: coordinator.publishGist,
            trimSilence: { changeAudio(coordinator.trimTrailingSilence) },
            linkPerson: coordinator.linkPerson,
            clearRefine: sceneActions.clearRefine,
            applyRefine: { coordinator.applyRefineDraft($0, detail: detail, summary: summary) },
            copyText: coordinator.copyText,
            openURL: coordinator.openURL,
            openIntelligenceSettings: { sceneActions.openSettings(.intelligence) },
            dismissMirror: sceneActions.clearJustRecorded,
            showMirrorTrend: {
                sceneActions.clearJustRecorded()
                sceneActions.showInsights()
            },
            turnOffMirror: {
                sceneActions.disableMirrorAfterMeeting()
                sceneActions.clearJustRecorded()
            },
            confirmDecision: coordinator.confirmDecision,
            linkableTopics: model.state.linkableTopics,
            confirmSkill: coordinator.confirmSkill,
            prepareGitHubIssue: coordinator.prepareGitHubIssueSkill,
            confirmGitHubIssue: coordinator.confirmGitHubIssueSkill,
            hasLinearToken: coordinator.hasLinearToken,
            saveLinearToken: coordinator.saveLinearToken,
            prepareLinearIssue: coordinator.prepareLinearIssueSkill,
            confirmLinearIssue: coordinator.confirmLinearIssueSkill,
            correctTranscript: coordinator.correctTranscript,
            restructureTranscript: coordinator.restructureTranscript,
            loadMergePeers: coordinator.loadMergePeers,
            loadMergePreflight: coordinator.loadMergePreflight,
            confirmMerge: coordinator.mergeWithMeeting)
    }

    private func summaryLanguage(_ stored: String? = nil, in detail: MeetingReviewReadModel) -> LanguageCode {
        coordinator.summaryLanguage(stored, spokenLanguage: detail.meeting.language)
    }

    private func focusEvidence(_ segment: TranscriptSegment) {
        guard let transcript = model.state.transcriptPresentation?.current else { return }
        playbackNavigation.focusEvidence(segment, content: transcript, player: player)
    }

    private func refreshPresentation() async {
        guard detail != nil else { return }
        deliverPendingMeetingSeekIfPossible()
        // Decision cards show their confirmed state without opening the Decisions tab.
        coordinator.loadMarginDecisionConfirmations()
        await coordinator.loadPresentationSuggestions()
    }

    private func deliverPendingMeetingSeekIfPossible() {
        guard let transcript = model.state.transcriptPresentation?.current,
              let request = sceneValues.pendingSeek,
              request.meetingID == meetingID
        else { return }
        if playbackNavigation.requestSeek(to: request.timestamp, content: transcript, player: player) {
            sceneActions.acknowledgePendingSeek(request.id)
        }
    }

    private func refreshPlayback() async {
        guard playbackTaskID != nil else { return }
        await coordinator.loadPlayback()
        guard !Task.isCancelled else { return }
        deliverPendingMeetingSeekIfPossible()
        playbackNavigation.applyPendingSeek(to: player)
        playbackNavigation.runPerformanceSeekIfRequested(profile: sceneValues.performanceProfile, player: player)
        guard !Task.isCancelled else { return }
        await coordinator.refreshAudioCompressionPermission()
    }

    private func seekAndPlay(_ seconds: TimeInterval) {
        guard let transcript = model.state.transcriptPresentation?.current else { return }
        playbackNavigation.seekAndPlay(seconds, content: transcript, player: player)
    }

    private func changeAudio(_ change: @escaping @MainActor () async -> Void) {
        Task {
            await change()
            playbackNavigation.applyPendingSeek(to: player)
        }
    }

    private var mirrorTaskID: MeetingID? { sceneValues.justRecorded }
}
