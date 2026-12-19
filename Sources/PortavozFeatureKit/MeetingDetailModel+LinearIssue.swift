import ApplicationKit

extension MeetingDetailModel {
    public func sendPreparationAction(_ action: PreparationAction) async -> Effect? {
        switch action {
        case .prepareDocument(let format, let options):
            return await prepareDocument(format, options: options)
        case .publishGist(let options):
            return await publishGist(options: options)
        case .loadNameSuggestions:
            return await loadNameSuggestions()
        case .loadVoiceSuggestions:
            await loadVoiceSuggestions()
            return nil
        case .loadMetadataSuggestions:
            await loadMetadataSuggestions()
            return nil
        case .loadDecisionConfirmations:
            await loadDecisionConfirmations()
            return nil
        case .loadSkillOffers:
            await loadSkillOffers()
            return nil
        case .prepareGitHubIssue(let request):
            return await prepareGitHubIssue(request)
        case .prepareLinearIssue(let request):
            return await prepareLinearIssue(request)
        }
    }

    public func hasLinearToken() async -> Bool {
        await client.hasLinearToken()
    }

    public func saveLinearToken(_ token: String) async throws {
        try await client.saveLinearToken(token)
    }

    public func prepareLinearIssue(
        _ request: PrepareLinearIssueDraftRequest
    ) async -> Effect? {
        do {
            let draft = try await client.prepareMeetingDetailLinearIssueDraft(request)
            recordLastActionError(nil)
            return .linearIssuePrepared(draft)
        } catch LinearIssueSkillError.invalidTeamID {
            recordLastActionError(L10n.text(
                "Enter a valid Linear team ID."))
        } catch LinearIssueSkillError.staleSummary {
            recordLastActionError(L10n.text(
                "The transcript changed. Regenerate the summary before creating an issue."))
        } catch {
            recordLastActionError(L10n.text(
                "This action item has no current source for an issue draft."))
        }
        return nil
    }

    public func performLinearIssue(
        _ context: LinearIssueExecutionContext
    ) async -> Effect? {
        do {
            let result = try await client.performMeetingDetailLinearIssue(
                context.draft,
                proposalID: context.proposalID,
                proposedAt: context.proposedAt)
            return await publishLinearIssueResult(result)
        } catch {
            recordLastActionError(UseCaseErrorMessages.describe(error))
            return nil
        }
    }

    private func publishLinearIssueResult(
        _ result: MeetingDetailSkillExecutionResult
    ) async -> Effect? {
        switch result {
        case .succeeded(let outputURL):
            recordLastActionError(nil)
            _ = await send(.loadSkillOffers)
            return .linearIssuePerformed(outputURL: outputURL)
        case .retryableFailure(let message):
            recordLastActionError(message)
            _ = await send(.loadSkillOffers)
            return nil
        case .outcomeUnknown(let message, let outputURL):
            recordLastActionError(nil)
            _ = await send(.loadSkillOffers)
            return .linearIssueOutcomeUnknown(
                message: message,
                outputURL: outputURL)
        }
    }
}
