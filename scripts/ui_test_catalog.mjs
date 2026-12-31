// Which UI tests exist and which feature, canary or dependency owns them.
//
// Data only, so adding a case or changing a time here never widens a selection.
// `scripts/ui_test_scope.mjs` owns the rules that use it.

export const TARGET = 'PortavozUITests';

export function testId(testClass, method) {
  return `${TARGET}/${testClass}/${method}`;
}

function uniqueOrdered(items) {
  return Object.freeze([...new Set(items)]);
}

export const FEATURE_TESTS = Object.freeze({
  'launch-recovery': Object.freeze([
    testId('LibraryUITests', 'testDatabaseLaunchFailureOffersSafeRecovery'),
    testId('LibraryUITests', 'testLaunchRecoversInterruptedStagingAudio'),
    testId('LibraryUITests', 'testLaunchResumesDurablePostCaptureProcessing'),
  ]),
  'background-work': Object.freeze([
    testId('BackgroundWorkUITests', 'testBackgroundWorkCenterShowsAllOwnersAndRecoversExactFailures'),
    testId('BackgroundWorkUITests', 'testRecordingDefersDerivedWorkAndStopResumesIt'),
  ]),
  'automation-entry': Object.freeze([
    testId('AutomationUITests', 'testRecordingAutomationRoutesStartAndStopThroughVisibleApp'),
  ]),
  home: Object.freeze([
    testId('HomeUITests', 'testTodayShowsEverythingAboveTheFoldAndActsWithoutTyping'),
    testId('HomeUITests', 'testTodayKeepsEverythingAboveTheFoldAtTheMinimumWindow'),
    testId('HomeUITests', 'testPendingAutomationsOpenTheirSettings'),
    testId('HomeUITests', 'testBriefCardShowsWhatEachPersonSaidLastTime'),
    testId('HomeUITests', 'testWhoSpokeTodayLeadsTheDayAxisAndOpensItsMeetings'),
    testId('HomeUITests', 'testWorkRowsSayWhoSaidItAndWhereListeningStopped'),
    testId('HomeUITests', 'testEveryTodaySurfaceDrawsTheSamePeople'),
    testId('HomeUITests', 'testNarrowToolbarFoldsAskIntoItsGlyph'),
    testId('HomeUITests', 'testUnnamedSpeakerInTodayCanBeRenamedInline'),
  ]),
  library: Object.freeze([
    testId('LibraryUITests', 'testLibraryRendersRecordButtonAndActionChips'),
    testId('LibraryUITests', 'testActiveRecordingRemainsReachableAfterBrowsingTheLibrary'),
    testId('LibraryUITests', 'testSeededMeetingsGroupByRecency'),
    testId('LibraryUITests', 'testSidebarSecondaryTextReadsInInkInBothAppearances'),
    testId('LibraryUITests', 'testSidebarShowsThisWeekAndEarlierHeadersAtLaunch'),
    testId('LibraryUITests', 'testLibrarySearchHistoryPersistsRecallsFiltersAndClears'),
  ]),
  'audio-imports': Object.freeze([
    testId('AudioImportUITests', 'testSingleMeetingBundleReachesDetailWithoutChangingTheOriginal'),
    testId('AudioImportUITests', 'testRelaunchResumesPublishedAudioWithoutTheSelectedOriginals'),
  ]),
  'meeting-brief': Object.freeze([
    testId('LibraryUITests', 'testUpcomingMeetingBriefShowsRelatedEvidenceAndOpenCommitment'),
    testId('CommitmentRadarUITests', 'testClosedLoopIssueStatusSyncAndBriefFollowUps'),
  ]),
  'menu-bar-brief': Object.freeze([
    testId('MenuBarUITests', 'testPreMeetingBriefMovesFromExactProposalToDurableReceipt'),
    testId('MenuBarUITests', 'testRecordingPanelNamesWhoIsSpeakingOverTheLiveStrip'),
  ]),
  'recording-recovery': Object.freeze([
    testId('LibraryUITests', 'testCleanStopReachesAReadyMeetingWithItsTranscriptAndPlayer'),
    testId('LibraryUITests', 'testCaptureFailureSurvivesStopAndRelaunchWithPlayablePrefix'),
    testId('LibraryUITests', 'testOwnedTokenPreviewRetiresWithoutEnteringCanonicalCaption'),
    testId('LibraryUITests', 'testRecordingStartFailureOffersTypedRecovery'),
    testId('LibraryUITests', 'testRecordingWarnsWhenRemoteAudioCallbacksStop'),
    testId('LibraryUITests', 'testRecordingAsksWhetherTheCallEndedAndKeepsRecording'),
    testId('LibraryUITests', 'testColdRecordingStartsLiveCaptionsWhenModelBecomesReady'),
    testId('LibraryUITests', 'testLiveTranscriptYieldsFollowWhileReadingHistory'),
  ]),
  'recording-stage': Object.freeze([
    testId('RecordingStageUITests', 'testCopyTimelineSoFarCopiesMarkersAndTurnsWithoutInterruptingCapture'),
    testId('RecordingStageUITests', 'testLiveVoicesLeadWithTheCurrentSpeakerAndFoldTheRest'),
    testId('RecordingStageUITests', 'testTheFloatingPanelNamesWhoIsSpeakingBesideItsStrip'),
    testId('RecordingStageUITests', 'testTheStageKeepsStopAndTheTitleApartAtTheMinimumWidth'),
    testId('RecordingStageUITests', 'testTheStageReadsInLightAtTheStandardWidth'),
    testId('RecordingStageUITests', 'testTheStripMarksNowAndYourNoteWithThePanelBesideTheVoices'),
  ]),
  'live-assist': Object.freeze([
    testId('LibraryUITests', 'testRecordingOffersObjectivesNextQuestionAndTalkBalance'),
    testId('RecordingAssistUITests', 'testLatestManualAssistRequestOwnsTheFocusSlot'),
    testId('RecordingAssistUITests', 'testUnsubmittedNotesAndObjectivesSurviveTabsAndLibraryBrowsing'),
    testId('RecordingInputUITests', 'testAcceptedNotesAndObjectivesSurviveTerminationAndRecovery'),
  ]),
  'recording-interview': Object.freeze([
    testId('InterviewAssistUITests', 'testInterviewAssistGroundsTheCurrentQuestionInExactEvidence'),
  ]),
  ask: Object.freeze([
    testId('LibraryUITests', 'testCommandPaletteSearchAnswerAndCitationSurviveNoStaleState'),
    testId('LibraryUITests', 'testAskConversationAnswersAndSeeksToExactCitation'),
    testId('AskUITests', 'testAnswerNamesWhoSaidItOpensItsCommitmentAndAsksAFollowUp'),
    testId('AskUITests', 'testNarrowDarkAnswerStacksTheMomentUnderTheQuote'),
  ]),
  insights: Object.freeze([
    testId('InsightsUITests', 'testInsightsShowsCompleteLocalDashboard'),
  ]),
  'commitment-radar': Object.freeze([
    testId('CommitmentRadarUITests', 'testClosedLoopIssueStatusSyncAndBriefFollowUps'),
    testId('CommitmentRadarUITests', 'testReminderAlertOpensCommitmentRadar'),
    testId('CommitmentRadarUITests', 'testReviewThenConfirmedWorkKeepTheirFiltersAndOpenExactSources'),
    testId('CommitmentRadarUITests', 'testSuggestionSaysWhoSaidItAndConfirmsWithoutLeavingRadar'),
    testId('CommitmentRadarUITests', 'testNarrowDarkSuggestionKeepsEveryDecisionWhole'),
    testId('CommitmentRadarUITests', 'testDueBoardPutsWorkUnderItsDayAndAChipOpensIt'),
  ]),
  'main-shell': Object.freeze([
    testId('LibraryUITests', 'testLibraryRendersRecordButtonAndActionChips'),
    testId('CommitmentRadarUITests', 'testReviewThenConfirmedWorkKeepTheirFiltersAndOpenExactSources'),
    testId('HomeUITests', 'testTodayShowsEverythingAboveTheFoldAndActsWithoutTyping'),
    testId('InsightsUITests', 'testInsightsShowsCompleteLocalDashboard'),
    testId('OnboardingUITests', 'testAdvancesFromFirstListenToLocalVoiceEnrollment'),
  ]),
  onboarding: Object.freeze([
    testId('OnboardingUITests', 'testAdvancesFromFirstListenToLocalVoiceEnrollment'),
    testId('OnboardingUITests', 'testModelFailureCanContinueBackAndRetryWithoutDownloading'),
    testId('OnboardingUITests', 'testFirstListenSitsOnPaperInBothAppearances'),
    testId('OnboardingUITests', 'testEachStepFitsTheSheetWithoutAnEmptyBand'),
  ]),
  'meeting-chrome': Object.freeze([
    testId('MeetingChromeUITests', 'testMeetingToolbarWalksHistoryUnderABreadcrumb'),
    testId('MeetingChromeUITests', 'testMeetingToolbarFitsTheNarrowDarkWindow'),
  ]),
  'window-navigation': Object.freeze([
    testId('WindowNavigationUITests', 'testBackAndForwardWalkEverySection'),
    testId('WindowNavigationUITests', 'testArrowKeysMoveTheSegmentedSelection'),
  ]),
  'meeting-performance': Object.freeze([
    testId('MeetingDetailUITests', 'testTwentyThousandSegmentDetailRendersFromDisposableScaleFixture'),
  ]),
  'meeting-export': Object.freeze([
    testId('MeetingDetailUITests', 'testExportMenuOffersSubtitleFormats'),
  ]),
  'meeting-recap': Object.freeze([
    testId('MeetingDetailUITests', 'testRecapSheetDraftsFromTheSummaryWithoutTheTranscript'),
    testId('MeetingDetailUITests', 'testMeetingPageReadsLikeADocument'),
  ]),
  'meeting-naming': Object.freeze([
    testId('MeetingDetailUITests', 'testAConfidentVoiceMatchNamesTheSpeakerAndCanBeUndone'),
    testId('MeetingVoiceMergeUITests', 'testASplitVoiceIsOfferedToMergeAndCanBeSeparatedAgain'),
    testId('MeetingDetailUITests', 'testNamedSpeakerCanBeRememberedAsCanonicalPerson'),
    testId('MeetingDetailUITests', 'testFamilyControlsShapeCastSuggestionsTabsAndCommitmentCards'),
    testId('MeetingDetailUITests', 'testManyVoicesKeepSixInTheCastAndFoldTheRestIntoOthers'),
    testId('MeetingDetailUITests', 'testVoiceStripsRunUpToTheirRowControls'),
    testId('MeetingSpeakerNamingUITests', 'testClickingAVoiceNamesItFromKnownNamesAndCatchesATypo'),
    testId('MeetingSpeakerNamingUITests', 'testVoiceStripPlaysTheTurnYouClick'),
    testId('MeetingSpeakerNamingUITests', 'testCalendarLinkPickerLinksChangesUnlinksAndRefreshesCandidates'),
  ]),
  'meeting-processing': Object.freeze([
    testId('MeetingDetailUITests', 'testFailedDurableProcessingOffersOneRecoveryAction'),
    testId('MeetingDetailUITests', 'testNoAppleIntelligenceSummaryFailureOpensExactSetupAndExplainsApuntador'),
    testId('MeetingDetailUITests', 'testRunningRefineCanBeCanceledWithoutChangingTheTranscript'),
  ]),
  'meeting-summary': Object.freeze([
    testId('MeetingDetailUITests', 'testMeetingReviewSurfacesRemainCompleteAndActionable'),
    testId('MeetingDetailUITests', 'testMeetingPageReadsLikeADocument'),
    testId('MeetingDetailUITests', 'testFamilyControlsShapeCastSuggestionsTabsAndCommitmentCards'),
    testId('MeetingDetailUITests', 'testNarrowMeetingPageReadsAsOneColumn'),
    testId('MeetingDetailUITests', 'testWideMeetingPagePutsTheMarginBesideTheReadingColumn'),
    testId('MeetingDetailUITests', 'testStandfirstControlsStayWholeInTheNarrowestWindow'),
    testId('MeetingExecutiveBriefUITests', 'testEveryMoreButtonOpensWhatTheBriefLeftOut'),
    testId('MeetingSyncRecoveryUITests', 'testReceiptDisclosesClientEncryptedCopyByDefault'),
    testId('MeetingSyncRecoveryUITests', 'testReceiptUsesNeutralCopyWhenEncryptionIsUnverified'),
  ]),
  'meeting-evidence': Object.freeze([
    testId('MeetingDetailUITests', 'testEvidenceSourcesJumpToTheirExactTranscriptAndAudio'),
    testId('MeetingDetailUITests', 'testTranscriptReadsAsChaptersAndTurns'),
    testId('MeetingDetailUITests', 'testNarrowTranscriptPutsTheSpeakerAboveTheLine'),
  ]),
  'meeting-commitments': Object.freeze([
    testId('MeetingDetailUITests', 'testCommitmentInboxRequiresEvidenceReviewBeforeConfirmation'),
    testId('MeetingMarginNotesUITests', 'testMarginNotesSitBesideTheLineThatProducedThem'),
    testId('MeetingMarginNotesUITests', 'testNarrowMarginNotesFoldUnderTheirLine'),
    testId('MeetingMarginNotesUITests', 'testMarginTabsHoldMarginaliaApuntadorAndPeople'),
    testId('MeetingMarginNotesUITests', 'testNarrowMarginTabsSitBetweenMaterialAndTranscript'),
  ]),
  'meeting-skills': Object.freeze([
    testId('MeetingDetailUITests', 'testSkillProposalJourneyFromBannerToReceipt'),
  ]),
  'meeting-health': Object.freeze([
    testId('MeetingDetailUITests', 'testMeetingReviewSurfacesRemainCompleteAndActionable'),
  ]),
  'meeting-audio': Object.freeze([
    testId('MeetingAudioTrimUITests', 'testSilentTailRequiresConfirmationAndCutsOnlyAfterConfirmation'),
    testId('MeetingDetailUITests', 'testPlayerMarksAClipJumpsFromALineAndPlaysOneVoice'),
    testId('MeetingDetailUITests', 'testReopeningAMeetingResumesWhereListeningStopped'),
    testId('MeetingDetailUITests', 'testPlayerDocksAcrossTheDetailUnderThePage'),
    testId('MeetingPlaybackUITests', 'testPausedSeeksFromThePlayerRevealTheirRow'),
  ]),
  'meeting-correction': Object.freeze([
    testId('MeetingDetailUITests', 'testExplicitApuntadorRefreshUsesCorrectedTranscript'),
    testId('LearnedVocabularyUITests', 'testSettingsTypedGlossaryKindAndAliases'),
    testId('LearnedVocabularyUITests', 'testTranscriptCorrectionCanRememberLearnedVocabulary'),
    testId('MeetingDetailUITests', 'testTranscriptCorrectionKeepsOriginalEvidenceAndDurableUndo'),
    testId('MeetingDetailUITests', 'testTranscriptStructuralCorrectionsSplitMergeHideAndRestoreEvidence'),
  ]),
  'meeting-translation': Object.freeze([
    testId('MeetingTranscriptTranslationUITests', 'testATranscriptIsTranslatedOnRequestAndTheOriginalStaysOneClickAway'),
  ]),
  'settings-navigation': Object.freeze([
    testId('SettingsUITests', 'testLanguageToggleSwitchesVisibleTextWithoutRelaunch'),
    testId('SettingsUITests', 'testCategoryNavigationRevealsEachPane'),
    testId('SettingsUITests', 'testGeneralPaneSwitchesAndFootnotesReadInBothAppearances'),
    testId('SettingsUITests', 'testSettingsSidebarKeyboardNavigationAndVoiceOverLabels'),
  ]),
  'settings-integrations': Object.freeze([
    testId('CommandLineToolUITests', 'testIntegrationsInstallsAndRemovesTheCommandLineToolLink'),
    testId('CommandLineToolUITests', 'testLiveRecordingMCPWindowOptInDefaultsOffAndPersists'),
    testId('SettingsUITests', 'testIntegrationsFlagsAPlainHTTPRemoteBYOKEndpoint'),
    testId('SettingsUITests', 'testIntegrationsShowsBYOKReasoningBudgetNoticeOnceAndDismisses'),
  ]),
  'settings-skills': Object.freeze([
    testId('SkillsSettingsUITests', 'testProposedSkillReviewReturnsToItsMeetingWithoutRunning'),
    testId('SkillsSettingsUITests', 'testSkillsPaneControlsOffersAndShowsTheConfirmedReceipt'),
  ]),
  'settings-standing-skills': Object.freeze([
    testId('SkillsSettingsUITests', 'testAutomaticBriefRuleRecoversAndKeepsInspectableHistory'),
  ]),
  'settings-transfer': Object.freeze([
    testId('SettingsTransferUITests', 'testPortablePreferencesReviewCancelApplyAndLiveLanguage'),
  ]),
  'settings-pro': Object.freeze([
    testId('SettingsUITests', 'testProPaneComparesPlansAndExplainsAFailedActivation'),
    testId('SettingsUITests', 'testOverdueLicenseOffersVerificationInsteadOfASecondActivation'),
    testId('SettingsUITests', 'testAVersionReleasedAfterTheUpdatesEndedOffersRenewal'),
    testId('RecordingAssistUITests', 'testApuntadorLeftOnIsTurnedOffOnceWhenTheTasteIsUsed'),
    testId('SettingsUITests', 'testABuildWithoutLicensePinsHasEveryProFeature'),
    testId('SettingsUITests', 'testAnEarlyUserIsToldOnceThatProIsFreeUntilTheCutoff'),
    testId('SettingsUITests', 'testAnEarlyUserIsToldOnceThatTheGrantEndedAndIsOfferedPro'),
  ]),
  'settings-data': Object.freeze([
    testId('MeetingSyncRecoveryUITests', 'testReceiptDisclosesClientEncryptedCopyByDefault'),
    testId('MeetingSyncRecoveryUITests', 'testReceiptUsesNeutralCopyWhenEncryptionIsUnverified'),
    testId('SettingsUITests', 'testSyncPaneKeepsOptInAndExistingLibrarySeparate'),
    testId('SettingsUITests', 'testDataPaneShowsUnsupportedFormatMessageWithoutRetryButton'),
    testId('SettingsUITests', 'testDataPaneShowsFailedRecoveryMessageWithRetryButton'),
    testId('SettingsUITests', 'testDataPaneExportsARedactedSupportFileAndAReadableBackup'),
    testId('SettingsUITests', 'testDataPaneShowsAndDeletesPreMigrationDatabaseBackups'),
    testId('SettingsUITests', 'testDataPaneKeepsDatabaseBackupsWhileTheLibraryIsDamaged'),
    testId('SettingsUITests', 'testDataPaneSearchHistoryToggleAndClear'),
    testId('SettingsUITests', 'testRecordingsPaneShowsAudioUsageAndCompressesExistingRecordings'),
    testId('SettingsUITests', 'testRecordingsPaneWarnsWhenConfiguredCustomRootIsUnavailable'),
    testId('SettingsUITests', 'testRecordingsPaneConfirmsShorteningRetentionAndAppliesLengtheningImmediately'),
    testId('SettingsUITests', 'testRecordingsPaneAuditsAndCleansUpOldOrphanAudioFolder'),
    testId('ModelsOnThisMacUITests', 'testTheDataPaneListsAModelAnotherAppAlsoUses'),
  ]),
  'production-sync': Object.freeze([
    testId('SettingsUITests', 'testSyncPaneKeepsOptInAndExistingLibrarySeparate'),
  ]),
  'settings-intelligence': Object.freeze([
    testId('SettingsUITests', 'testIntelligencePaneExplicitlyPreparesSemanticSearch'),
    testId('SettingsUITests', 'testIntelligencePaneShowsFourMLXProfilesAndAllowsSelection'),
    testId('SettingsUITests', 'testMLXDownloadPausesResumesAndCancelsWhileTheInstalledModelStaysActive'),
    testId('SettingsUITests', 'testAppleSpeechInspectionFailureOffersExplicitRetry'),
    testId('SettingsUITests', 'testAppleSpeechNeedsExplicitAssetsForEachLiveWorkflow'),
  ]),
  dictation: Object.freeze([
    testId('LegacyDictationUITests', 'testAnUpgradedLibraryLearnsDictationMovedAndCanDeleteItsHistory'),
    testId('LegacyDictationUITests', 'testTheDataPaneDeletesLegacyDictationHistory'),
  ]),
  'settings-audio': Object.freeze([
    testId('SettingsUITests', 'testAudioPaneOffersCaptureSourceControls'),
  ]),
  'settings-voice': Object.freeze([
    testId('SettingsUITests', 'testUnreadableVoiceStorageStaysVisibleAndOffersExplicitRecovery'),
  ]),
});

// Unit tests or a later journey own these contracts: they run every night, and on a
// pull request only when the diff edits the method itself.
export const NIGHTLY_ONLY_TESTS = Object.freeze([
  testId('AudioImportUITests', 'testCancelOneImportContinuesTheNextAndExplicitRetryReusesTheQueue'),
  testId('AudioImportUITests', 'testMultipleAudioFilesReachPagedQueueAndOpenTheirMeeting'),
  testId('AutomationUITests', 'testAppEntitiesOpenExactVisibleDestinations'),
  testId('CommandLineToolUITests', 'testABuildWithoutTheToolSaysSo'),
  testId('CommitmentRadarUITests', 'testFieldQualityObservesARealReviewWithoutAutomatingDecisions'),
  testId('CommitmentRadarUITests', 'testReminderDraftRequiresExplicitAccessAndLeavesDurableReceipt'),
  testId('LibraryUITests', 'testAskConfirmedMemoryLoadsAllTopicJobsAndExactCitations'),
  testId('LibraryUITests', 'testAskConfirmedMemoryLoadsPersonCommitmentsBlockersAndBothCitations'),
  testId('LibraryUITests', 'testLiveTranslationUsesADistinctLabeledRail'),
  testId('LibraryUITests', 'testPrivacyChipOpensTheActivityLogInYourData'),
  testId('LibraryUITests', 'testRecordingWarnsWhenIncomingAudioClips'),
  testId('LibraryUITests', 'testUnansweredCallEndedQuestionStopsTheRecording'),
  testId('MeetingDetailUITests', 'testAISuggestionsCanBeIgnoredAndPlaybackOffersClearMix'),
  testId('MeetingDetailUITests', 'testCorrectedTranscriptMarksDerivedArtifactsStale'),
  testId('MeetingDetailUITests', 'testDecisionCanBeConfirmedAboutATopic'),
  testId('MeetingDetailUITests', 'testEmailRecapSkillPreviewsAndHandsOffWithoutSending'),
  testId('MeetingDetailUITests', 'testFailedSkillEffectRetriesItsOriginalProposal'),
  testId('MeetingDetailUITests', 'testFiveThousandSegmentDetailRendersFromDisposableScaleFixture'),
  testId('MeetingDetailUITests', 'testFreshQualifyingMeetingShowsThePostMeetingMirror'),
  testId('MeetingDetailUITests', 'testMostRecentRecipeRemainsVisibleAfterReload'),
  testId('MeetingDetailUITests', 'testNoAppleIntelligenceApuntadorRefreshPreservesStaleAnswers'),
  testId('MeetingDetailUITests', 'testRegenerateMenuOffersEveryDetailLevel'),
  testId('MeetingDetailUITests', 'testSecretGistSkillPreviewsPublishesAndReceiptsExactDocument'),
  testId('MeetingDetailUITests', 'testShortWindowPageReachesSummaryAndTranscriptCorrection'),
  testId('MeetingDetailUITests', 'testSummaryFeedbackIsExplicitReversibleAndLocal'),
  testId('MeetingDetailUITests', 'testUnnamedSpeakerOffersExplicitNameSuggestions'),
  testId('MeetingTranscriptTranslationUITests', 'testAnUnsupportedPairDisablesOnlyThatLanguage'),
  testId('MeetingTranscriptTranslationUITests', 'testAnExportCanUseTheCurrentTranslation'),
  testId('MeetingTranscriptTranslationUITests', 'testMissingLanguagesPointToTheirDownload'),
  testId('RecordingAssistUITests', 'testCompanionActionsKeepIdentityAndSeenStateAfterReentry'),
  testId('RecordingAssistUITests', 'testLiveAssistKeepsOnePanelOpenAndABoundedCardList'),
  testId('RecordingInputUITests', 'testFailedRemovalKeepsTheAcceptedNoteUntilDiscardOrRetry'),
  testId('RecordingInputUITests', 'testFailedWriteRetainsInputAndStopWaitsForAnExplicitRetry'),
  testId('RecordingInputUITests', 'testStopDrainsAnAdmittedWriteBeforeFinalizingTheRecording'),
  testId('SettingsTransferUITests', 'testUnsupportedPreferencesRemainRecoverableWithoutMutation'),
  testId('SettingsUITests', 'testIntelligencePaneCreatesACustomStructure'),
  testId('SettingsUITests', 'testLocalDataLedgerShowsExactCountsAndHonestNetworkPolicy'),
  testId('SettingsUITests', 'testVoicePaneOffersTheMirrorOptIn'),
  testId('SkillsSettingsUITests', 'testAutomaticBriefCancellationFailureRequiresVerifiedReload'),
  testId('SkillsSettingsUITests', 'testProposedSkillDismissalRetiresTheDurableOfferEverywhere'),
  testId('SkillsSettingsUITests', 'testRecoverableFailedSkillReturnsToItsMeetingWithoutRunning'),
  testId('SkillsSettingsUITests', 'testSameSkillProposalsHaveDistinctAccessibleActions'),
  testId('SkillsSettingsUITests', 'testSkillActivityHidesExpansionWhenExactlyOnePageExists'),
  testId('SkillsSettingsUITests', 'testSkillActivityScopeFailureDoesNotInventRowsOrDisableVerifiedPolicy'),
  testId('SkillsSettingsUITests', 'testSkillProposalFailureDoesNotInventOffersOrDisableVerifiedPolicy'),
  testId('SkillsSettingsUITests', 'testSkillReceiptRestoresKeyboardFocusAndPassesAccessibilityAudit'),
  testId('SkillsSettingsUITests', 'testSkillsPaneFailsClosedWhenDurablePolicyCannotLoad'),
  testId('SkillsSettingsUITests', 'testSuggestedActionsExplainReviewFirstSafety'),
  testId('SkillsSettingsUITests', 'testWaitingReceiptIgnoresUnavailablePolicyAndReviewsSourceWithoutRunning'),
  testId('SkillsSettingsUITests', 'testWaitingSkillApprovalCanBeRevokedBeforeHandoff'),
  testId('UITestStorageUITests', 'testSharedScratchProtectsOwnershipAndRoundTripsAppFixtures'),
]);

// Screenshot generators for the public site, run by `make public-screenshots`; they prove nothing new.
export const ON_DEMAND_TESTS = Object.freeze([
  testId('PublicShowcaseUITests', 'testInsightsShowcase'),
  testId('PublicShowcaseUITests', 'testLiveTranslationShowcase'),
  testId('PublicShowcaseUITests', 'testMeetingDetailShowcase'),
  testId('PublicShowcaseUITests', 'testTodayShowcase'),
]);

// Tests in a pull request's reach: edited nightly-only methods join these.
export const PR_TESTS = uniqueOrdered(Object.values(FEATURE_TESTS).flat());
export const ALL_TESTS = uniqueOrdered([...PR_TESTS, ...NIGHTLY_ONLY_TESTS]);
export const ALL_FEATURES = new Set(Object.keys(FEATURE_TESTS));
export const MEETING_FEATURES = new Set(
  [...ALL_FEATURES].filter((feature) => feature.startsWith('meeting-') && feature !== 'meeting-brief'),
);

// Every pull request that touches the product runs these: launch, recovery, clean and failed capture
// through relaunch, live captions, search and Ask, meeting review, Settings and the menu bar.
export const SMOKE_TESTS = Object.freeze([
  testId('LibraryUITests', 'testLibraryRendersRecordButtonAndActionChips'),
  testId('LibraryUITests', 'testDatabaseLaunchFailureOffersSafeRecovery'),
  testId('LibraryUITests', 'testCaptureFailureSurvivesStopAndRelaunchWithPlayablePrefix'),
  testId('LibraryUITests', 'testCleanStopReachesAReadyMeetingWithItsTranscriptAndPlayer'),
  testId('LibraryUITests', 'testOwnedTokenPreviewRetiresWithoutEnteringCanonicalCaption'),
  testId('LibraryUITests', 'testCommandPaletteSearchAnswerAndCitationSurviveNoStaleState'),
  testId('MeetingDetailUITests', 'testMeetingReviewSurfacesRemainCompleteAndActionable'),
  testId('SettingsUITests', 'testLanguageToggleSwitchesVisibleTextWithoutRelaunch'),
  testId('SettingsUITests', 'testSyncPaneKeepsOptInAndExistingLibrarySeparate'),
  testId('MenuBarUITests', 'testPreMeetingBriefMovesFromExactProposalToDurableReceipt'),
]);

// Journeys that depend on the harness's app handoffs: isolated scratch, owned exit,
// the import picker fixture, the feature handshake, the web fixture and a seeded
// scale fixture. Each failed when the launch mode broke them while SMOKE stayed green.
export const HARNESS_SELF_TESTS = Object.freeze([
  testId('UITestStorageUITests', 'testSharedScratchProtectsOwnershipAndRoundTripsAppFixtures'),
  testId('AudioImportUITests', 'testSingleMeetingBundleReachesDetailWithoutChangingTheOriginal'),
  testId('LibraryUITests', 'testAskConversationAnswersAndSeeksToExactCitation'),
  testId('MeetingDetailUITests', 'testTwentyThousandSegmentDetailRendersFromDisposableScaleFixture'),
]);

// Journeys that reach a resolved dependency. Hosted UI journeys script their
// engines, so these prove the surface still links and renders, not the engine.
// A pin missing here is a scope the selector reports as unknown.
const SUMMARY_MODEL_FEATURES = new Set(['meeting-summary', 'settings-intelligence']);
export const DEPENDENCY_FEATURES = Object.freeze({
  fluidaudio: new Set(['recording-recovery', 'settings-audio', 'settings-voice']),
  'grdb.swift': new Set(['launch-recovery', 'library', 'settings-data']),
  'local-model-store': new Set(['meeting-processing', 'settings-audio']),
  'mlx-swift': SUMMARY_MODEL_FEATURES,
  secreteo: new Set(['dictation']),
  'mlx-swift-lm': SUMMARY_MODEL_FEATURES,
  sparkle: new Set(['main-shell', 'settings-navigation']),
  'swift-huggingface': SUMMARY_MODEL_FEATURES,
  'swift-jinja': SUMMARY_MODEL_FEATURES,
  'swift-transformers': SUMMARY_MODEL_FEATURES,
  whisperkit: new Set(['meeting-processing', 'settings-audio']),
});

// Journeys outside the meeting features that also open Meeting Detail.
export const MEETING_DETAIL_EXTRA_JOURNEYS = Object.freeze([
  testId('AudioImportUITests', 'testSingleMeetingBundleReachesDetailWithoutChangingTheOriginal'),
  testId('CommitmentRadarUITests', 'testClosedLoopIssueStatusSyncAndBriefFollowUps'),
  testId('CommitmentRadarUITests', 'testReviewThenConfirmedWorkKeepTheirFiltersAndOpenExactSources'),
  testId('HomeUITests', 'testUnnamedSpeakerInTodayCanBeRenamedInline'),
  testId('LibraryUITests', 'testActiveRecordingRemainsReachableAfterBrowsingTheLibrary'),
  testId('LibraryUITests', 'testAskConfirmedMemoryLoadsPersonCommitmentsBlockersAndBothCitations'),
  testId('LibraryUITests', 'testLaunchRecoversInterruptedStagingAudio'),
]);

// Budget rank among equally edited tests: 0 data safety and capture, 1 core journey, 2 secondary.
export const FEATURE_TIERS = Object.freeze({
  ask: 1,
  'audio-imports': 2,
  'automation-entry': 1,
  'background-work': 1,
  'commitment-radar': 1,
  home: 1,
  insights: 2,
  'launch-recovery': 0,
  library: 0,
  'live-assist': 0,
  'main-shell': 1,
  'meeting-audio': 1,
  'meeting-brief': 2,
  'meeting-chrome': 1,
  'meeting-commitments': 1,
  'meeting-correction': 0,
  'meeting-evidence': 1,
  'meeting-export': 2,
  'meeting-health': 2,
  'meeting-naming': 2,
  'meeting-performance': 2,
  'meeting-processing': 1,
  'meeting-recap': 2,
  'meeting-skills': 2,
  'meeting-summary': 2,
  'meeting-translation': 2,
  'menu-bar-brief': 2,
  onboarding: 1,
  'production-sync': 2,
  'recording-interview': 2,
  'recording-recovery': 0,
  'recording-stage': 1,
  'settings-audio': 2,
  'settings-data': 0,
  'settings-integrations': 2,
  'settings-intelligence': 2,
  'settings-navigation': 1,
  'settings-pro': 2,
  'settings-skills': 2,
  'settings-standing-skills': 2,
  'settings-transfer': 2,
  'settings-voice': 2,
  'window-navigation': 1,
});

// What a 9:30 job typically leaves for tests after a view change. The canaries must fit it, and
// --budget dry-runs it; xcodebuild adds about 46 s plus 0.22 s a test.
export const UI_TEST_BUDGET_SECONDS = 300.0;
// A pull request's UI job; after the build, its candidates get what remains of this.
export const UI_JOB_BUDGET_SECONDS = 570.0;
export const UI_JOB_TEARDOWN_SECONDS = 15.0;
// The job's pull-request timeout: a cold build plus the canaries must end inside it.
export const UI_JOB_CEILING_MINUTES = 14;
export const UI_TEST_OVERHEAD_SECONDS = 46.0;
export const UI_TEST_OVERHEAD_PER_TEST_SECONDS = 0.22;

export const RETIRED_DUPLICATE_TESTS = new Set([
  testId('LibraryUITests', 'testAskConfirmedMemoryLoadsExactTopicDecisionsAndEvidence'),
  testId('LibraryUITests', 'testAskConfirmedMemoryLoadsExactTopicFirstDiscussionAndEvidence'),
  testId('LibraryUITests', 'testAskConfirmedMemoryLoadsExactTopicDecisionConflictsAndEvidence'),
  testId('LibraryUITests', 'testAskConfirmedMemoryLoadsExactTopicChangesSinceMeetingAndEvidence'),
  testId('LibraryUITests', 'testAskConfirmedMemoryLoadsExactPersonCommitmentsAndEvidence'),
  testId('LibraryUITests', 'testAskConfirmedMemoryLoadsExactCommitmentBlockersAndEvidence'),
  testId('SkillsSettingsUITests', 'testSkillActivityRefreshPreservesTheExpandedCurrentScope'),
  testId('SkillsSettingsUITests', 'testSkillActivityExpandsOlderRunsOnlyAfterExplicitRequest'),
  testId('InsightsUITests', 'testInsightsRendersHeatmap'),
  testId('InsightsUITests', 'testInsightsShowsWhoYouTalkWith'),
  testId('OnboardingUITests', 'testOpensOnTheFirstListenStep'),
  testId('OnboardingUITests', 'testContinueAdvancesPastTheFirstListen'),
  testId('OnboardingUITests', 'testVoiceStepOffersLocalEnrollmentWithoutStartingCapture'),
  testId('SkillsSettingsUITests', 'testSkillActivityFiltersExactSkillAndResetsExpansion'),
  testId('HomeUITests', 'testTodayShowsAgendaOpenWorkAndRecentMeetingsAboveTheFold'),
  testId('HomeUITests', 'testTodayAsksAndRecordsWithoutTyping'),
  testId('SettingsUITests', 'testDataPaneExportsARedactedLocalSupportFile'),
  testId('SettingsUITests', 'testDataPaneExportsAReadableWholeLibraryMarkdownBackup'),
  testId('MeetingDetailUITests', 'testClipMarkingRevealsExport'),
  testId('MeetingDetailUITests', 'testClickingALineOfTextJumpsThere'),
  testId('MeetingDetailUITests', 'testPlayerExposesSkipAndOnlyMyVoice'),
  testId('CommitmentRadarUITests', 'testReviewQueueKeepsSuggestionsSeparateAndOpensExactEvidence'),
  testId('CommitmentRadarUITests', 'testRadarFiltersConfirmedWorkAndOpensItsExactSourceMeeting'),
  testId('MeetingDetailUITests', 'testAbandonedAutomaticSummarySaysSoBesideGeneration'),
  testId('MeetingDetailUITests', 'testStructureMenuOffersSeededTemplates'),
  testId('RecordingAssistUITests', 'testBatchedObjectivesRevealLastArrivalAndReplacementCountsAsUnread'),
  testId('SettingsUITests', 'testDataPaneCreditsTheOnDeviceModels'),
  testId('SkillsSettingsUITests', 'testFailedProposedSkillDismissalKeepsTheOfferAndAllowsRetry'),
  testId('SkillsSettingsUITests', 'testFailedProposedSkillReviewKeepsTheOfferAndAllowsRetry'),
  testId('SkillsSettingsUITests', 'testFailedRecoveryResolutionKeepsTheReceiptAndAllowsRetry'),
  testId('SkillsSettingsUITests', 'testFailedSkillControlMutationReloadsWithoutClosingSettings'),
  testId('SkillsSettingsUITests', 'testFailedSourceContextResolutionKeepsReceiptAndAllowsRetry'),
  testId('SkillsSettingsUITests', 'testFailedWaitingSkillRevocationKeepsTheReceiptAndRetry'),
  testId('SkillsSettingsUITests', 'testSkillActivityFiltersByUpdatePeriodAndResetsExpansion'),
  testId('SkillsSettingsUITests', 'testSkillActivityTransitionsHideStaleRowsAndKeepVerifiedControlsUsable'),
]);

// One checked-in production owner per scope makes feature-to-test and
// changed-file-to-feature ownership executable. A new scope without a live
// owner is an orphan; a renamed owner that falls through to the broad default
// no longer silently validates the catalog.
export const FEATURE_SOURCE_SENTINELS = Object.freeze({
  'live-assist': 'Sources/portavoz-app/LiveAssistValidationRunner.swift',
  'launch-recovery': 'Sources/portavoz-app/AppLaunchRecoveryView.swift',
  'background-work': 'Sources/portavoz-app/BackgroundWorkCenterView.swift',
  'automation-entry': 'Sources/portavoz-app/PortavozAppIntents.swift',
  home: 'Sources/portavoz-app/HomeView.swift',
  library: 'Sources/portavoz-app/LibraryView.swift',
  'audio-imports': 'Sources/portavoz-app/AudioImportQueueView.swift',
  'meeting-brief': 'Sources/portavoz-app/MeetingBriefView.swift',
  'menu-bar-brief': 'Sources/portavoz-app/MenuBarView.swift',
  'recording-recovery': 'Sources/portavoz-app/RecordingView.swift',
  'recording-stage': 'Sources/portavoz-app/RecordingStageHero.swift',
  'recording-interview': 'Sources/portavoz-app/RecordingInterviewAssistView.swift',
  ask: 'Sources/portavoz-app/AskView.swift',
  insights: 'Sources/portavoz-app/InsightsView.swift',
  'commitment-radar': 'Sources/portavoz-app/CommitmentRadarView.swift',
  'main-shell': 'Sources/portavoz-app/ContentView.swift',
  onboarding: 'Sources/portavoz-app/OnboardingView.swift',
  'meeting-performance': 'Sources/portavoz-app/MeetingDetailPerformanceTrace.swift',
  'meeting-export': 'Sources/portavoz-app/MeetingDetailHeaderSection.swift',
  'meeting-chrome': 'Sources/portavoz-app/MeetingDetailBreadcrumbBar.swift',
  'window-navigation': 'Sources/portavoz-app/LibraryCommands.swift',
  'meeting-recap': 'Sources/portavoz-app/MeetingDetailActionSection.swift',
  'meeting-naming': 'Sources/portavoz-app/MeetingDetailHeaderSection.swift',
  'meeting-processing': 'Sources/portavoz-app/MeetingDetailRefineReviewSheet.swift',
  'meeting-summary': 'Sources/portavoz-app/MeetingDetailNotesSection.swift',
  'meeting-evidence': 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift',
  'meeting-commitments': 'Sources/portavoz-app/MeetingCommitmentInboxSection.swift',
  'meeting-skills': 'Sources/portavoz-app/SkillOfferBanner.swift',
  'meeting-health': 'Sources/portavoz-app/MeetingDetailTrustSection.swift',
  'meeting-audio': 'Sources/portavoz-app/MeetingPlayerBar.swift',
  'meeting-correction': 'Sources/portavoz-app/TranscriptStructuralCorrectionEditor.swift',
  'meeting-translation': 'Sources/portavoz-app/MeetingTranscriptTranslationControls.swift',
  'settings-navigation': 'Sources/portavoz-app/SettingsView.swift',
  'settings-skills': 'Sources/portavoz-app/SkillsSettingsSection.swift',
  'settings-integrations': 'Sources/portavoz-app/CommandLineToolSection.swift',
  'settings-standing-skills': 'Sources/portavoz-app/StandingSkillRulesSection.swift',
  'settings-data': 'Sources/portavoz-app/AppServices+MeetingSync.swift',
  'settings-pro': 'Sources/portavoz-app/SettingsProSection.swift',
  'settings-transfer': 'Sources/portavoz-app/SettingsTransferSection.swift',
  'production-sync': 'Sources/portavoz-app/ProductionSyncQualificationRunner.swift',
  'settings-intelligence': 'Sources/portavoz-app/SemanticSearchPreparationModel.swift',
  dictation: 'Sources/portavoz-app/LegacyDictationModel.swift',
  'settings-audio': 'Sources/portavoz-app/AudioSection.swift',
  'settings-voice': 'Sources/portavoz-app/SettingsVoiceSection.swift',
});
