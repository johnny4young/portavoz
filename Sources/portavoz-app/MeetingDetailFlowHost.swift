import ApplicationKit
import IntelligenceKit
import PortavozCore
import PortavozDesignKit
import SwiftUI
import TranscriptionKit

struct MeetingDetailRefinePresentation {
    let status: String?
    let error: String?
    let draft: RefineDraft?

    init(_ phase: RefineService.Phase?) {
        if case .running(let status) = phase { self.status = status } else { self.status = nil }
        if case .failed(let message) = phase { error = message } else { error = nil }
        if case .draft(let draft) = phase { self.draft = draft } else { self.draft = nil }
    }
}

struct MeetingDetailMirrorValues {
    let myShare: Double
    let myQuestions: Int
    let myInterruptions: Int
    let language: String
    let averageShare: Double?

    static func qualifying(
        detail: MeetingReviewReadModel,
        enabled: Bool,
        justRecorded: MeetingID?,
        language: String,
        averageShare: Double?
    ) -> Self? {
        guard enabled, justRecorded == detail.meeting.id else { return nil }
        let health = detail.core.health
        guard let me = detail.speakers.first(where: \.isMe),
              let mine = health.stats.first(where: { $0.speakerID == me.id })
        else { return nil }
        let duration = detail.meeting.endedAt?.timeIntervalSince(detail.meeting.startedAt)
            ?? health.totalSpeechSeconds
        guard MirrorStats.qualifies(
            speakerCount: health.stats.count,
            seconds: duration)
        else { return nil }
        return Self(
            myShare: mine.share,
            myQuestions: mine.questions,
            myInterruptions: mine.interruptionsMade,
            language: language,
            averageShare: averageShare)
    }
}

struct MeetingDetailFlowValues {
    let detail: MeetingReviewReadModel
    let summary: MeetingReviewSummary?
    let refineDraft: RefineDraft?
    let mirror: MeetingDetailMirrorValues?
    let presentation: MeetingDetailPresentation
    let canListenToSpeakers: Bool
}

struct MeetingDetailFlowActions {
    let renameMeeting: @MainActor (String) -> Void
    let renameSpeaker: @MainActor (Speaker, String) -> Void
    let rememberVoice: @MainActor (Speaker, VoiceConsent) -> Void
    let speakerNameCandidates: @MainActor () async -> [SpeakerNameCandidate]
    let listenToSpeaker: @MainActor (Speaker) -> Void
    let createStructure: @MainActor (Recipe) -> Void
    let publishGist: @MainActor () -> Void
    let trimSilence: @MainActor () -> Void
    let linkPerson: @MainActor (PersonRememberOffer, CanonicalPersonSelection) -> Void
    let clearRefine: @MainActor () -> Void
    let applyRefine: @MainActor (RefineDraft) -> Void
    let copyText: @MainActor (String) -> Void
    let openURL: @MainActor (URL) -> Void
    let openIntelligenceSettings: @MainActor () -> Void
    let dismissMirror: @MainActor () -> Void
    let showMirrorTrend: @MainActor () -> Void
    let turnOffMirror: @MainActor () -> Void
    let confirmDecision:
        @MainActor (MeetingDetailFlowState.DecisionConfirmTarget, DecisionTopicChoice)
            async -> Bool
    let linkableTopics: [LinkableTopic]
    let confirmSkill:
        @MainActor (MeetingDetailFlowState.SkillConfirmTarget)
            async -> MeetingDetailFlowState.SkillConfirmationResult
    let prepareGitHubIssue:
        @MainActor (MeetingDetailFlowState.GitHubIssueTarget, String)
            async -> MeetingDetailFlowState.GitHubIssueDraftResult
    let confirmGitHubIssue:
        @MainActor (GitHubIssueDraft, UUID, Date)
            async -> MeetingDetailFlowState.GitHubIssueConfirmationResult
    let hasLinearToken: @MainActor () async -> Bool
    let saveLinearToken: @MainActor (String) async throws -> Void
    let prepareLinearIssue:
        @MainActor (MeetingDetailFlowState.LinearIssueTarget, String)
            async -> MeetingDetailFlowState.LinearIssueDraftResult
    let confirmLinearIssue:
        @MainActor (LinearIssueDraft, UUID, Date)
            async -> MeetingDetailFlowState.LinearIssueConfirmationResult
    let correctTranscript: @MainActor (
        MeetingTranscriptContent.Row,
        String,
        SpeakerID?,
        Int
    ) async -> String?
    let restructureTranscript: @MainActor (
        MeetingTranscriptContent,
        Int,
        TranscriptStructuralCorrectionOperation
    ) async -> String?
    let loadMergePeers: @MainActor () async -> [MeetingMergeCandidateInput]
    let loadMergePreflight: @MainActor (MeetingID) async -> Result<MeetingMergePreflightSummary, Error>
    let confirmMerge: @MainActor (MeetingID) async -> String?
}

/// Presentation host for all Meeting Detail sheets, dialogs, alerts, and
/// file-export panels.
///
/// The host consumes scene-owned flow state but receives every application
/// effect as an explicit action. It cannot reach the detail model, services,
/// providers, or storage.
struct MeetingDetailFlowHost<Content: View>: View {
    let flow: MeetingDetailFlowState
    let values: MeetingDetailFlowValues
    let actions: MeetingDetailFlowActions
    @ViewBuilder let content: Content

    var body: some View {
        content
            .sheet(isPresented: refineDraftBinding) {
                if let draft = values.refineDraft {
                    MeetingDetailRefineReviewSheet(
                        values: MeetingDetailRefineReviewValues(
                            draft: draft,
                            presentation: values.presentation),
                        actions: MeetingDetailRefineReviewActions(
                            discard: actions.clearRefine,
                            apply: actions.applyRefine))
                        .pvSheetSurface()
                }
            }
            .sheet(isPresented: mirrorBinding) {
                if let mirror = values.mirror {
                    MirrorCard(
                        myShare: mirror.myShare,
                        myQuestions: mirror.myQuestions,
                        myInterruptions: mirror.myInterruptions,
                        language: mirror.language,
                        averageShare: mirror.averageShare,
                        onSeeTrend: actions.showMirrorTrend,
                        onDismiss: actions.dismissMirror,
                        onTurnOff: actions.turnOffMirror)
                        .pvSheetSurface()
                }
            }
            .sheet(item: sheetRouteBinding) { route in
                sheetContent(route)
                    .portavozLocalized()
                    .pvSheetSurface()
                    .tint(PVDesign.controlTint)
            }
            .fileExporter(
                isPresented: exportBinding,
                document: flow.export?.document,
                contentType: flow.export?.contentType ?? .plainText,
                defaultFilename: flow.export?.defaultFilename ?? "reunion"
            ) { _ in
                flow.export = nil
            }
            .confirmationDialog(
                dialogTitle,
                isPresented: dialogBinding,
                titleVisibility: .visible
            ) {
                dialogButtons
            } message: {
                if let message = dialogMessage {
                    Text(message)
                }
            }
            .alert(alertTitle, isPresented: alertBinding) {
                alertButtons
            } message: {
                Text(alertMessage)
            }
    }

    @ViewBuilder
    private func sheetContent(_ route: MeetingDetailFlowState.SheetRoute) -> some View {
        switch route {
        case .renameMeeting:
            renameSheet
        case .recap:
            recapSheet
        case .newStructure:
            CustomStructureSheet(existing: nil, onSave: actions.createStructure)
        case .confirmDecision:
            confirmDecisionSheet
        case .confirmSkill:
            confirmSkillSheet
        case .githubIssueSkill:
            githubIssueSheet
        case .linearIssueSkill:
            linearIssueSheet
        case .correctTranscript:
            transcriptCorrectionSheet
        case .renameSpeaker:
            speakerRenameSheet
        case .rememberVoiceConsent:
            rememberVoiceConsentSheet
        case .mergeMeeting:
            mergeMeetingSheet
        }
    }

    @ViewBuilder
    private var recapSheet: some View {
        if let summary = values.summary {
            MeetingRecapSheet(
                meeting: values.detail.meeting,
                speakers: values.detail.speakers,
                summary: summary.draft,
                dismiss: { flow.sheet = nil })
        }
    }

    @ViewBuilder
    private var confirmDecisionSheet: some View {
        if let target = flow.decisionConfirmTarget {
            DecisionConfirmSheet(
                target: target,
                topics: actions.linkableTopics,
                confirm: { choice in
                    await actions.confirmDecision(target, choice)
                },
                dismiss: {
                    flow.decisionConfirmTarget = nil
                    flow.sheet = nil
                })
        }
    }

    @ViewBuilder
    private var confirmSkillSheet: some View {
        if let target = flow.skillConfirmTarget {
            SkillConfirmSheet(
                target: target,
                confirm: { await actions.confirmSkill(target) },
                copyText: actions.copyText,
                openURL: actions.openURL,
                dismiss: {
                    flow.skillConfirmTarget = nil
                    flow.sheet = nil
                })
        }
    }

    @ViewBuilder
    private var rememberVoiceConsentSheet: some View {
        if let speaker = flow.pendingVoiceConsentSpeaker, let name = speaker.displayName {
            RememberVoiceConsentSheet(
                name: name,
                confirm: { actions.rememberVoice(speaker, $0) },
                cancel: { flow.sheet = nil })
                .id(speaker.id)
        }
    }

    @ViewBuilder
    private var speakerRenameSheet: some View {
        if let speaker = flow.renamingSpeaker {
            SpeakerRenameSheet(
                speaker: speaker,
                takenKeys: Set(values.detail.speakers.compactMap { other in
                    guard other.id != speaker.id else { return nil }
                    return other.displayName.flatMap(PersonAliasNormalizer.normalize)
                }),
                canListen: values.canListenToSpeakers,
                loadCandidates: actions.speakerNameCandidates,
                listen: { actions.listenToSpeaker(speaker) },
                save: { name in
                    flow.sheet = nil
                    actions.renameSpeaker(speaker, name)
                },
                cancel: { flow.sheet = nil })
                .id(speaker.id)
        }
    }

    @ViewBuilder
    private var githubIssueSheet: some View {
        if let target = flow.githubIssueTarget {
            GitHubIssueSkillSheet(
                target: target,
                prepare: { repository in
                    await actions.prepareGitHubIssue(target, repository)
                },
                confirm: actions.confirmGitHubIssue,
                copyText: actions.copyText,
                openURL: actions.openURL,
                dismiss: {
                    flow.githubIssueTarget = nil
                    flow.sheet = nil
                })
        }
    }

    @ViewBuilder
    private var linearIssueSheet: some View {
        if let target = flow.linearIssueTarget {
            LinearIssueSkillSheet(
                target: target,
                hasToken: actions.hasLinearToken,
                saveToken: actions.saveLinearToken,
                prepare: { teamID in
                    await actions.prepareLinearIssue(target, teamID)
                },
                confirm: actions.confirmLinearIssue,
                copyText: actions.copyText,
                openURL: actions.openURL,
                dismiss: {
                    flow.linearIssueTarget = nil
                    flow.sheet = nil
                })
        }
    }

    @ViewBuilder
    private var transcriptCorrectionSheet: some View {
        if let target = flow.transcriptCorrectionTarget,
           let editorContext = target.editorContext {
            TranscriptCorrectionEditor(
                context: editorContext,
                structuralContext: target.structuralContext,
                speakers: values.detail.speakers,
                save: { text, speakerID in
                    await actions.correctTranscript(
                        editorContext.original,
                        text,
                        speakerID,
                        target.baseTranscriptRevision)
                },
                undo: {
                    await actions.correctTranscript(
                        editorContext.original,
                        editorContext.original.text,
                        editorContext.original.speakerID,
                        target.baseTranscriptRevision)
                },
                restructure: {
                    await actions.restructureTranscript(
                        target.accepted,
                        target.baseTranscriptRevision,
                        $0)
                },
                onRememberCorrection: { correction in
                    LearnedVocabularyLibrary.shared.remember(correction.scoped(
                        to: editorContext.current.language ?? values.detail.meeting.language))
                })
        } else if let target = flow.transcriptCorrectionTarget,
                  let structuralContext = target.structuralContext {
            TranscriptStructuralCorrectionEditor(
                context: structuralContext,
                perform: {
                    await actions.restructureTranscript(
                        target.accepted,
                        target.baseTranscriptRevision,
                        $0)
                })
        } else {
            ContentUnavailableView(
                "Couldn’t complete",
                systemImage: PVSymbol.warning,
                description: Text(
                    "This transcript line no longer matches the accepted recording."))
                .accessibilityIdentifier("transcript-correction-unavailable")
        }
    }

    private var renameSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename meeting").font(.headline)
            AutoSelectTextField(
                text: Binding(
                    get: { flow.renameMeetingTitle },
                    set: { flow.renameMeetingTitle = $0 }),
                identifier: "rename-meeting-field",
                onSubmit: { actions.renameMeeting(flow.renameMeetingTitle) })
                .frame(width: 340, height: 22)
            HStack {
                Spacer()
                Button("Cancel") { flow.sheet = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("rename-meeting-cancel")
                Button("Save") { actions.renameMeeting(flow.renameMeetingTitle) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.pvPrimary)
                    .accessibilityIdentifier("rename-meeting-save")
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var dialogTitle: String {
        switch flow.dialog {
        case .publishGist:
            L10n.text(
                "The full transcript will leave your Mac for GitHub as a SECRET (unlisted) gist.")
        case .choosePerson(let offer, _):
            L10n.format("Who is %@?", offer.speaker.displayName ?? "")
        case .trimSilence:
            L10n.text("Remove the silence at the end?")
        case nil:
            ""
        }
    }

    private var dialogMessage: String? {
        switch flow.dialog {
        case .choosePerson:
            L10n.text(
                // swiftlint:disable:next line_length
                "Choose an existing person or keep this as a separate person. Portavoz never merges people automatically.")
        case .trimSilence:
            L10n.text("The audio after the last phrase is deleted for good, and transcript edits are reset.")
        case .publishGist, nil:
            nil
        }
    }

    @ViewBuilder
    private var dialogButtons: some View {
        switch flow.dialog {
        case .publishGist:
            Button("Publish secret gist", action: actions.publishGist)
            Button("Cancel", role: .cancel) {}
        case .choosePerson:
            personChoiceButtons
        case .trimSilence:
            Button("Remove", role: .destructive, action: actions.trimSilence)
                .accessibilityIdentifier("detail-trim-silence-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("detail-trim-silence-cancel")
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var personChoiceButtons: some View {
        if let choice = flow.personChoice {
            ForEach(Array(choice.candidates.enumerated()), id: \.element.id) { index, person in
                Button(personCandidateLabel(person, index: index)) {
                    actions.linkPerson(choice.offer, .existing(person.id))
                }
                .accessibilityIdentifier("person-link-existing-\(index)")
            }
            Button(L10n.text("Create a separate person")) {
                actions.linkPerson(choice.offer, .createDistinct)
            }
            .accessibilityIdentifier("person-create-distinct")
        }
        Button(L10n.text("Cancel"), role: .cancel) {}
            .accessibilityIdentifier("person-link-cancel")
    }

    private func personCandidateLabel(_ person: Person, index: Int) -> String {
        if flow.personChoice?.candidates.count == 1 {
            return L10n.format("Use %@", person.preferredName)
        }
        return L10n.format("Use %@ (person %d)", person.preferredName, index + 1)
    }

    private var alertTitle: String {
        switch flow.alert {
        case .gistPublished: L10n.text("Gist published")
        case .summaryNotice: L10n.text("Summary")
        case .summarySetup(let issue): issue.title
        case .failure: L10n.text("Couldn’t complete")
        case nil: ""
        }
    }

    private var alertMessage: String {
        switch flow.alert {
        case .gistPublished(let url):
            return url.absoluteString
        case .summaryNotice(let message), .failure(let message):
            return message
        case .summarySetup(let issue):
            return issue.message
        case nil:
            return ""
        }
    }

    @ViewBuilder
    private var alertButtons: some View {
        switch flow.alert {
        case .gistPublished(let url):
            Button("Copy link") { actions.copyText(url.absoluteString) }
                .accessibilityIdentifier("gist-result-copy-link")
            Button("Open") { actions.openURL(url) }
                .accessibilityIdentifier("gist-result-open-link")
            Button("OK", role: .cancel) {}
                .accessibilityIdentifier("gist-result-dismiss")
        case .summaryNotice, .failure:
            Button("OK", role: .cancel) {}
        case .summarySetup:
            Button("Open Intelligence Settings", action: actions.openIntelligenceSettings)
                .accessibilityIdentifier("detail-summary-open-settings")
            Button("Not now", role: .cancel) {}
                .accessibilityIdentifier("detail-summary-not-now")
        case nil:
            EmptyView()
        }
    }

    private var sheetRouteBinding: Binding<MeetingDetailFlowState.SheetRoute?> {
        Binding(get: { flow.sheet }, set: { flow.sheet = $0 })
    }

    private var dialogBinding: Binding<Bool> {
        Binding(get: { flow.dialog != nil }, set: { if !$0 { flow.dialog = nil } })
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { flow.alert != nil }, set: { if !$0 { flow.dismissAlert() } })
    }

    private var exportBinding: Binding<Bool> {
        Binding(get: { flow.export != nil }, set: { if !$0 { flow.export = nil } })
    }

    private var refineDraftBinding: Binding<Bool> {
        Binding(
            get: { values.refineDraft != nil },
            set: { if !$0 { actions.clearRefine() } })
    }

    private var mirrorBinding: Binding<Bool> {
        Binding(
            get: { values.mirror != nil },
            set: { if !$0 { actions.dismissMirror() } })
    }
}

private extension MeetingDetailFlowHost {
    var mergeMeetingSheet: some View {
        MeetingMergeSheet(
            currentMeetingID: values.detail.meeting.id,
            preselectedPeerID: flow.mergePreselectedPeerID,
            loadPeers: actions.loadMergePeers,
            loadPreflight: actions.loadMergePreflight,
            confirmMerge: actions.confirmMerge,
            dismiss: { flow.sheet = nil })
    }
}
