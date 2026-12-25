import ApplicationKit
import IntegrationsKit
import IntelligenceKit
import PortavozCore
import TranscriptionKit
import UniformTypeIdentifiers

extension MeetingDetailCoordinator {
    var recipes: [Recipe] {
        CustomRecipeStore.all()
    }

    func createStructure(
        _ recipe: Recipe,
        detail: MeetingReviewReadModel,
        summary: MeetingReviewSummary?
    ) {
        guard sceneActions.checkProAccess(.automaticRecipes) else { return }
        CustomRecipeStore.upsert(recipe)
        regenerate(
            language: summaryLanguage(
                summary?.draft.language,
                spokenLanguage: detail.meeting.language),
            recipe: recipe,
            detail: detail,
            summary: summary)
    }

    func handleExportAction(
        _ action: MeetingDetailExportAction,
        detail: MeetingReviewReadModel
    ) {
        switch action {
        case .recap:
            flow.sheet = .recap
        case .markdown:
            export(as: .markdown)
        case .pdf:
            export(as: .pdf)
        case .srt:
            export(as: .srt)
        case .vtt:
            export(as: .vtt)
        case .meetingBundle(let includeAudio):
            Task { await exportBundle(detail, includeAudio: includeAudio) }
        case .gist:
            flow.dialog = .publishGist
        }
    }

    func generatedDocumentActions(
        summary: MeetingReviewSummary,
        detail: MeetingReviewReadModel,
        focusEvidence: @escaping @MainActor (TranscriptSegment) -> Void,
        onShowingTodosChanged: @escaping @MainActor (Bool) -> Void
    ) -> MeetingGeneratedDocumentActions {
        MeetingGeneratedDocumentActions(
            copy: { format in
                let exportFormat: MeetingExporter.SummaryFormat = switch format {
                case .plainText: .plainText
                case .markdown: .markdown
                case .slack: .slack
                case .notion: .notion
                case .email: .email
                }
                copySummary(summary.draft, speakers: detail.speakers, as: exportFormat)
            },
            regenerate: { language, engine, recipe in
                regenerate(
                    language: language,
                    engine: engine,
                    recipe: recipe,
                    detail: detail,
                    summary: summary)
            },
            regenerateDetail: { regenerate(level: $0, detail: detail, summary: summary) },
            createStructure: {
                guard sceneActions.checkProChoice(.automaticRecipes) else { return }
                flow.sheet = .newStructure
            },
            dismissRecipeSuggestion: model.dismissSuggestedRecipe,
            dismissThinSuggestion: {
                model.dismissThinSummarySuggestion(version: summary.version)
                flow.thinSummarySuggestionSpent = true
            },
            setActionItem: setActionItem,
            createGitHubIssue: openGitHubIssueSkill,
            createLinearIssue: openLinearIssueSkill,
            focusEvidence: focusEvidence,
            setClaimFeedback: { claimID, feedback in
                let effect = await model.send(.setSummaryClaimFeedback(claimID, feedback))
                guard case .summaryClaimFeedbackSaved(let savedID) = effect else {
                    return false
                }
                return savedID == claimID
            },
            confirmDecision: { presentDecisionConfirmation($0, statement: $1, meetingID: detail.meeting.id) },
            retractDecisionTopic: retractDecisionTopic,
            decisionsDidAppear: loadDecisionConfirmations,
            commitmentActions: commitmentInboxActions(focusEvidence: focusEvidence),
            onShowingTodosChanged: onShowingTodosChanged)
    }

    func setActionItem(_ item: ActionItem, done: Bool) {
        Task { await model.send(.setActionItem(item.id, done: done)) }
    }

    func retractDecisionTopic(_ link: DecisionObservationConfirmationState.TopicLink) {
        Task { await model.send(.retractDecisionTopic(DecisionTopicLinkRetraction(linkID: link.id))) }
    }

    func loadDecisionConfirmations() {
        Task { await model.send(.loadDecisionConfirmations) }
    }

    /// Once per summary version; confirming and retracting reload on their own.
    func loadMarginDecisionConfirmations() {
        guard model.state.marginNotes.hasDecisions,
              let version = model.state.readModel?.summary?.version,
              flow.marginDecisionsLoadedFor != version
        else { return }
        flow.marginDecisionsLoadedFor = version
        loadDecisionConfirmations()
    }

    /// Both coordinates are required or the affordance was never offered:
    /// confirm renders only over current, resolvable evidence.
    func presentDecisionConfirmation(
        _ evidence: SummaryDecisionEvidence, statement: String, meetingID: MeetingID
    ) {
        guard let segmentID = evidence.evidenceSegmentIDs.first,
              let revision = evidence.sourceTranscriptRevision
        else { return }
        flow.decisionConfirmTarget = MeetingDetailFlowState.DecisionConfirmTarget(
            observationID: evidence.id,
            statement: statement,
            meetingID: meetingID,
            evidenceSegmentID: segmentID,
            sourceTranscriptRevision: revision)
        flow.sheet = .confirmDecision
    }

    func commitmentInboxActions(
        focusEvidence: @escaping @MainActor (TranscriptSegment) -> Void
    ) -> MeetingCommitmentInboxActions {
        MeetingCommitmentInboxActions(
            focusEvidence: focusEvidence,
            confirm: confirmCommitment,
            dismiss: dismissCommitment,
            deferUntil: deferCommitment)
    }

    /// Runs the composed gesture and reports success so the sheet can close
    /// only when the confirmation actually landed.
    func confirmDecision(
        _ target: MeetingDetailFlowState.DecisionConfirmTarget,
        _ choice: DecisionTopicChoice
    ) async -> Bool {
        let effect = await model.send(.confirmDecision(
            ConfirmDecisionAboutTopicRequest(
                observationID: target.observationID,
                meetingID: target.meetingID,
                evidenceSegmentID: target.evidenceSegmentID,
                sourceTranscriptRevision: target.sourceTranscriptRevision,
                topic: choice)))
        guard case .decisionConfirmed = effect else { return false }
        return true
    }

    func shouldSuggestThinSummary(
        _ summary: MeetingReviewSummary,
        detail: MeetingReviewReadModel
    ) -> Bool {
        guard !flow.isRegenerating,
              !flow.thinSummarySuggestionSpent,
              detail.summaryFreshness == .current,
              model.state.dismissedThinSummaryVersion != summary.version,
              let ended = detail.meeting.endedAt
        else { return false }
        return ThinSummaryPolicy.isThin(
            summaryCharacters: summary.draft.markdown.count,
            actionItems: summary.draft.actionItems.count,
            meetingSeconds: ThinSummaryPolicy.meetingSeconds(
                wallClock: ended.timeIntervalSince(detail.meeting.startedAt),
                lastSpeechEnd: detail.segments.map(\.endTime).max()))
    }

    var alternateEngine: MeetingGeneratedDocumentAlternateEngine? {
        switch sceneValues.summaryEngine {
        case .appleOnDevice:
            if let model = sceneValues.ollamaModel {
                return MeetingGeneratedDocumentAlternateEngine(
                    engine: .ollama,
                    label: L10n.format("Regenerate with Ollama · %@", model))
            }
            return nil
        case .ollama, .mlx:
            if sceneValues.appleSummaryAvailable {
                return MeetingGeneratedDocumentAlternateEngine(
                    engine: .appleOnDevice,
                    label: L10n.text("Regenerate with Apple (on-device)"))
            }
            return nil
        }
    }

    func summaryLanguage(
        _ stored: String? = nil,
        spokenLanguage: String?
    ) -> LanguageCode {
        LanguageCode(stored)
            ?? MeetingLanguagePreferences.resolvedSummaryLanguage(
                spokenLanguage: spokenLanguage)
    }

    func regenerate(
        language: LanguageCode,
        engine: SummaryEngine? = nil,
        recipe: Recipe? = nil,
        detail: MeetingReviewReadModel,
        summary: MeetingReviewSummary?,
        segments: [TranscriptSegment]? = nil,
        speakers: [Speaker]? = nil,
        sourceTranscriptRevision: Int? = nil,
        summaryDetail: SummaryDetail? = nil
    ) {
        guard !flow.isRegenerating else { return }
        guard let activeRecipe = RegenerationRecipe.resolve(
            chosen: recipe,
            current: summary.flatMap { CustomRecipeStore.byID($0.draft.recipeID) },
            checkAccess: sceneActions.checkProAccess,
            admitsQuietly: sceneActions.admitsProQuietly)
        else { return }
        model.dismissSuggestedRecipe()
        let material: MeetingTranscriptGenerationMaterial
        if let segments {
            material = MeetingTranscriptGenerationMaterial(
                segments: segments,
                sourceSegmentIDsByGeneratedID: Dictionary(
                    uniqueKeysWithValues: segments.map { ($0.id, [$0.id]) }),
                baseTranscriptRevision: sourceTranscriptRevision
                    ?? detail.meeting.transcriptRevision,
                correctionRevision: .accepted)
        } else {
            material = detail.transcriptGenerationMaterial()
        }
        let sourceSpeakers = speakers ?? detail.speakers
        flow.isRegenerating = true
        let level = summaryDetail ?? SummaryDetailPreference.current()
        Task {
            defer { flow.isRegenerating = false }
            let request = RegenerateSummaryRequest(
                meetingID: meetingID,
                segments: material.segments,
                speakers: sourceSpeakers,
                recipe: activeRecipe,
                targetLanguage: language.identifier,
                sourceTranscriptRevision: material.baseTranscriptRevision,
                sourceCorrectionRevision: material.correctionRevision,
                providerOverride: engine,
                evidenceSourceIDsByGeneratedID: material.sourceSegmentIDsByGeneratedID,
                detail: level,
                meetingDate: detail.meeting.startedAt)
            await applyRegenerateResult(await sceneActions.regenerateSummary(request))
        }
    }

    private func regenerate(
        level: SummaryDetail,
        detail: MeetingReviewReadModel,
        summary: MeetingReviewSummary
    ) {
        regenerate(
            language: summaryLanguage(summary.draft.language, spokenLanguage: nil),
            detail: detail,
            summary: summary,
            summaryDetail: level)
    }

    func enhanceNotes(
        language: LanguageCode,
        engine: SummaryEngine? = nil,
        detail: MeetingReviewReadModel
    ) {
        guard !flow.isEnhancingNotes else { return }
        flow.isEnhancingNotes = true
        flow.notesNotice = nil
        Task {
            defer { flow.isEnhancingNotes = false }
            let request = EnhanceMeetingNotesRequest(
                meetingID: meetingID,
                segments: detail.segments,
                speakers: detail.speakers,
                targetLanguage: language.identifier,
                providerOverride: engine)
            applyEnhanceNotesResult(await sceneActions.enhanceNotes(request))
        }
    }

    func startRefine(
        _ detail: MeetingReviewReadModel,
        languagePolicy: TranscriptLanguagePolicy? = nil
    ) {
        sceneActions.startRefine(detail, languagePolicy)
    }

    func applyRefineDraft(
        _ draft: RefineDraft,
        detail: MeetingReviewReadModel,
        summary: MeetingReviewSummary?
    ) {
        sceneActions.clearRefine()
        flow.applyingStatus = L10n.text("Applying the refined transcript…")
        Task {
            defer { flow.applyingStatus = nil }
            do {
                let result = try await sceneActions.applyRefine(
                    ApplyRefinedMeetingRequest(meetingID: meetingID, draft: draft) { phase in
                        let status: String? = switch phase {
                        case .namingSpeakers: L10n.text("Naming the voices…")
                        case .refreshingCompanion: L10n.text("Re-checking the Apuntador's answers…")
                        case .applyingTranscript: nil
                        }
                        if let status {
                            await MainActor.run { flow.applyingStatus = status }
                        }
                    })
                if result.companion == .persistenceFailed {
                    flow.operationError = L10n.text(
                        "The transcript was refined, but Apuntador cards could not be refreshed.")
                }
                await model.send(.searchableContentChanged)
                regenerate(
                    language: summaryLanguage(
                        summary?.draft.language,
                        spokenLanguage: draft.language ?? detail.meeting.language),
                    detail: detail,
                    summary: summary,
                    segments: draft.segments,
                    speakers: result.speakers,
                    sourceTranscriptRevision: result.transcriptRevision)
            } catch MeetingDetailRefineApplyError.staleDraft {
                flow.operationError = L10n.text(
                    "The transcript changed while you reviewed this draft. Run refine again.")
            } catch {
                flow.operationError = L10n.format(
                    "Could not apply refine: %@",
                    UseCaseErrorMessages.describe(error))
            }
        }
    }

    func publishGist() {
        Task {
            switch await model.send(.publishGist(options: documentOptions)) {
            case .gistPublished(let url):
                flow.alert = .gistPublished(url)
            case .operationFailed(let message):
                flow.alert = .failure(message)
            default:
                break
            }
        }
    }

    func toggleSpotlightExclusion(_ meeting: Meeting) {
        Task {
            do {
                try await sceneActions.setExcludeFromSpotlight(!meeting.excludeFromSystemIndex)
            } catch {
                flow.alert = .failure(L10n.text("Could not change whether Spotlight sees this meeting. Try again."))
            }
        }
    }

    private enum ExportFormat {
        case markdown
        case pdf
        case srt
        case vtt
    }

    private func exportBundle(
        _ detail: MeetingReviewReadModel,
        includeAudio: Bool
    ) async {
        let outcome: ExportMeetingBundleArchiveOutcome
        do {
            outcome = try await sceneActions.exportBundle(includeAudio)
        } catch MeetingBundle.BundleError.audioTooLarge {
            flow.alert = .failure(L10n.text(
                "The audio is too large for one meeting file. Compress it, then export again."))
            return
        } catch let error as CocoaError {
            // A full disk, for example: macOS already explains it in the user's language.
            flow.alert = .failure(error.localizedDescription)
            return
        } catch {
            flow.alert = .failure(L10n.text("Could not encode the meeting file."))
            return
        }
        flow.presentExport(
            MeetingDetailExportRoute(
                document: ExportDocument(stagedFile: StagedExportFile(url: outcome.fileURL)),
                contentType: .meetingBundle,
                defaultFilename: "\(detail.meeting.title).portavoz"),
            warning: outcome.omittedAudio
                ? L10n.text("Some audio channels could not be read and were omitted from the exported file.")
                : nil)
    }

    private func export(as format: ExportFormat) {
        Task {
            let documentFormat: MeetingDocumentFormat = switch format {
            case .markdown: .markdown
            case .pdf: .pdf
            case .srt: .srt
            case .vtt: .vtt
            }
            let effect = await model.send(.prepareDocument(
                documentFormat,
                options: documentOptions))
            switch effect {
            case .documentPrepared(let document):
                let contentType: UTType = switch format {
                case .markdown: .plainText
                case .pdf: .pdf
                case .srt: .portavozSRT
                case .vtt: .portavozVTT
                }
                flow.export = MeetingDetailExportRoute(
                    document: ExportDocument(data: document.data),
                    contentType: contentType,
                    defaultFilename: document.filename)
            case .operationFailed(let message):
                flow.alert = .failure(message)
            default:
                break
            }
        }
    }

    private var documentOptions: MeetingDocumentOptions {
        MeetingDocumentOptions(
            includeCorrectionProvenance: flow.includeCorrectionProvenance,
            translationLanguage: flow.exportTranslationLanguage)
    }

    private func copySummary(
        _ draft: SummaryDraft,
        speakers: [Speaker],
        as format: MeetingExporter.SummaryFormat
    ) {
        let text = MeetingExporter.summary(draft, speakers: speakers, format: format)
        copyText(text)
    }

    private func applyRegenerateResult(_ result: SummaryRegenerationResult) async {
        switch result {
        case .completed:
            await model.send(.searchableContentChanged)
        case .unchanged(let version):
            flow.alert = .summaryNotice(
                L10n.format(
                    // One-line UI notice.
                    // swiftlint:disable:next line_length
                    "Summary v%d already matches this material — there is nothing to regenerate. Change the transcript, notes, or vocabulary to produce a new one.",
                    version))
        case .unavailable(.requiresMacOS26):
            flow.alert = .summarySetup(.appleRequiresMacOS26)
        case .unavailable(.appleOnDevice(let reason)):
            flow.alert = .summarySetup(.appleUnavailable(reason))
        case .unavailable(.ollamaModelNotSelected):
            flow.alert = .summarySetup(.ollamaModelNotSelected)
        case .unavailable(.mlxModelNotDownloaded):
            flow.alert = .summarySetup(.mlxModelNotDownloaded)
        case .generationFailed(.localModelNotice):
            flow.alert = .summarySetup(.localEngineFailed)
        case .generationFailed(.cloudModelRefused):
            flow.alert = .summarySetup(.ollamaModelInCloud)
        case .generationFailed(.resourcesUnavailable(let message)):
            flow.alert = .summaryNotice(message)
        case .generationFailed(.silent):
            break
        }
    }

    private func applyEnhanceNotesResult(_ result: EnhanceMeetingNotesResult) {
        switch result {
        case .completed(persisted: true):
            break
        case .completed(persisted: false):
            flow.notesNotice = L10n.text("The enhanced notes could not be saved. Try again.")
        case .unchanged:
            flow.notesNotice = L10n.text(
                // One-line UI notice.
                // swiftlint:disable:next line_length
                "Your enhanced notes already match this material — change the transcript or your notes to produce new ones.")
        case .noNotes:
            flow.notesNotice = L10n.text("Add notes during the recording to enhance them here.")
        case .unavailable(.requiresMacOS26):
            flow.alert = .summarySetup(.appleRequiresMacOS26)
        case .unavailable(.appleOnDevice(let reason)):
            flow.alert = .summarySetup(.appleUnavailable(reason))
        case .unavailable(.ollamaModelNotSelected):
            flow.alert = .summarySetup(.ollamaModelNotSelected)
        case .unavailable(.mlxModelNotDownloaded):
            flow.alert = .summarySetup(.mlxModelNotDownloaded)
        case .generationFailed(.localModelNotice):
            flow.alert = .summarySetup(.localEngineFailed)
        case .generationFailed(.cloudModelRefused):
            flow.alert = .summarySetup(.ollamaModelInCloud)
        case .generationFailed(.resourcesUnavailable(let message)):
            flow.notesNotice = message
        case .generationFailed(.silent):
            flow.notesNotice = L10n.text(
                "Enhancing didn't work this time. Try again in a moment.")
        }
    }
}

/// The recipe a regeneration runs with. A recipe the user picks asks for Pro and may
/// show the paywall; a regeneration they did not ask for (after Refine, a new level or
/// language) keeps a custom recipe only when Pro admits it quietly, else uses `.general`.
enum RegenerationRecipe {
    static func resolve(
        chosen: Recipe?,
        current: Recipe?,
        checkAccess: (ProFeature) -> Bool,
        admitsQuietly: (ProFeature) -> Bool
    ) -> Recipe? {
        if let chosen {
            guard chosen.id == Recipe.general.id || checkAccess(.automaticRecipes) else { return nil }
            return chosen
        }
        guard let current else { return .general }
        guard Recipe.isCustom(current.id) else { return current }
        return admitsQuietly(.automaticRecipes) ? current : .general
    }
}
