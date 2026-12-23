#!/usr/bin/env node
// Snapshot and verify the reviewed Meeting Detail interaction boundary.

import {createHash} from 'node:crypto';
import {mkdirSync, readFileSync, realpathSync, writeFileSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {isDeepStrictEqual} from 'node:util';
import {DuplicateJsonKeyError, compareCodePoints as compareCodePoint, parseStrictJson} from './strict_json.mjs';

export const REPOSITORY = resolve(fileURLToPath(new URL('..', import.meta.url)));
export const DEFAULT_CONTRACT = join(
  REPOSITORY,
  'docs',
  'evidence',
  'meeting-detail-interaction-contract.json',
);
export const UI_TEST_RELATIVE = 'Tests/PortavozUITests/MeetingDetailUITests.swift';
export const UI_TEST_SOURCE = join(REPOSITORY, UI_TEST_RELATIVE);

export const INTERACTION_SOURCE_PATHS = Object.freeze([
  'Sources/portavoz-app/AutoSelectTextField.swift',
  'Sources/portavoz-app/ChipLabel.swift',
  'Sources/portavoz-app/CustomStructureSheet.swift',
  'Sources/portavoz-app/DecisionConfirmSheet.swift',
  'Sources/portavoz-app/GitHubIssueSkillSheet.swift',
  'Sources/portavoz-app/MeetingActionItemsView.swift',
  'Sources/portavoz-app/MeetingCommitmentInboxSection.swift',
  'Sources/portavoz-app/MeetingDetailActionSection.swift',
  'Sources/portavoz-app/MeetingDetailActivityLine.swift',
  'Sources/portavoz-app/MeetingDetailCoordinator+Commitments.swift',
  'Sources/portavoz-app/MeetingDetailCoordinator+Documents.swift',
  'Sources/portavoz-app/MeetingDetailCoordinator+Identity.swift',
  'Sources/portavoz-app/MeetingDetailCoordinator+Skills.swift',
  'Sources/portavoz-app/MeetingDetailCoordinator.swift',
  'Sources/portavoz-app/MeetingDetailFlowHost.swift',
  'Sources/portavoz-app/MeetingDetailFlowState.swift',
  'Sources/portavoz-app/MeetingDetailHeaderSection.swift',
  'Sources/portavoz-app/MeetingDetailNotesSection.swift',
  'Sources/portavoz-app/MeetingDetailPlaybackNavigation.swift',
  'Sources/portavoz-app/MeetingDetailPageLayout.swift',
  'Sources/portavoz-app/MeetingDetailPlayerSection.swift',
  'Sources/portavoz-app/MeetingDetailRailSection.swift',
  'Sources/portavoz-app/MeetingDetailRefineReviewSheet.swift',
  'Sources/portavoz-app/MeetingDetailScene.swift',
  'Sources/portavoz-app/MeetingDetailSectionJumpBar.swift',
  'Sources/portavoz-app/MeetingDetailSummaryPlaceholder.swift',
  'Sources/portavoz-app/MeetingDetailTrustSection.swift',
  'Sources/portavoz-app/MeetingDetailView.swift',
  'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift',
  'Sources/portavoz-app/SkillConfirmSheet.swift',
  'Sources/portavoz-app/SkillOfferBanner.swift',
  'Sources/portavoz-app/MeetingPlayerBar.swift',
  'Sources/portavoz-app/MeetingRecapSheet.swift',
  'Sources/portavoz-app/MeetingTranscriptSection.swift',
  'Sources/portavoz-app/MeetingTranscriptTranslationControls.swift',
  'Sources/portavoz-app/MirrorCard.swift',
  'Sources/portavoz-app/SummaryClaimFeedbackView.swift',
  'Sources/portavoz-app/TranscriptCorrectionEditor.swift',
  'Sources/portavoz-app/TranscriptSegmentsView.swift',
  'Sources/portavoz-app/TranscriptStructuralCorrectionEditor.swift',
  'Sources/portavoz-app/MeetingVoicesTable.swift',
  'Sources/portavoz-app/MeetingMarginNotesView.swift',
  'Sources/portavoz-app/MeetingMergeViews.swift',
  'Sources/portavoz-app/MeetingDetailPeopleSection.swift',
  'Sources/portavoz-app/CommitmentReviewLaterMenu.swift',
  'Sources/portavoz-app/AutomaticSpeakerNamePresentation.swift',
  'Sources/portavoz-app/SpeakerRenameSheet.swift',
]);

export const PERFORMANCE_EVIDENCE_PATHS = Object.freeze([
  'docs/evidence/meeting-detail-performance-baseline-20260801.json',
  'scripts/meeting_detail_performance.mjs',
  'scripts/run-detail-ui-baseline.sh',
]);

export const PERFORMANCE_MEASUREMENT_LIMITATIONS = Object.freeze([
  'SwiftUI body invalidation rows depend on xctrace toolchain availability; ' +
    'a missing export is recorded as unavailable and never interpreted as zero.',
]);

export const SIGNAL_PATTERNS = Object.freeze([
  ['state', /@(State|AppStorage|FocusState)\b/],
  [
    'control',
    /\b(Button|Menu|Toggle|Picker|TextField|TextEditor|Slider|Link|AutoSelectTextField|SpeakerPill|DismissibleSuggestionChip|DragGesture)\b/,
  ],
  [
    'presentation',
    /\.(sheet|alert|confirmationDialog|fileExporter|fileImporter|popover|fullScreenCover)\b/,
  ],
  ['keyboard', /\.keyboardShortcut\b/],
  ['identifier', /\.(accessibilityIdentifier|setAccessibilityIdentifier)\b/],
  [
    'navigation',
    /\b(openSettings|NSWorkspace\.shared\.(?:open|activateFileViewerSelecting))\b|\broute\s*=|\.seek\b|\bonSeek\s*:/,
  ],
]);

const TOP_LEVEL_KEYS = new Set([
  'schemaVersion',
  'kind',
  'requiredLocales',
  'interactionSources',
  'interactionSignals',
  'featureOwnership',
  'performanceEvidence',
  'performanceMeasurementLimitations',
]);
const SIGNAL_KEYS = new Set(['path', 'category', 'source', 'occurrences']);
const OWNER_KEYS = new Set(['feature', 'tests', 'sourceAnchors', 'screenshots']);
const ANCHOR_KEYS = new Set(['path', 'anchor']);
const EVIDENCE_KEYS = new Set(['path', 'sha256']);
const SIGNAL_CATEGORIES = new Set(SIGNAL_PATTERNS.map(([category]) => category));

export const DEFAULT_FEATURE_OWNERSHIP = Object.freeze([
  {
    feature: 'page-scroll',
    tests: [
      'testShortWindowPageReachesSummaryAndTranscriptCorrection',
      'testNarrowMeetingPageReadsAsOneColumn',
      'testWideMeetingPagePutsTheMarginBesideTheReadingColumn',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingDetailView.swift', anchor: '"detail-page-scroll"'},
      {path: 'Sources/portavoz-app/MeetingDetailPageLayout.swift', anchor: 'struct MeetingDetailPageLayout: Layout'},
    ],
  },
  {
    feature: 'commitment-confirmation',
    tests: ['testCommitmentInboxRequiresEvidenceReviewBeforeConfirmation'],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingCommitmentInboxSection.swift', anchor: '"detail-commitment-inbox"'},
      {path: 'Sources/portavoz-app/MeetingDetailCoordinator+Commitments.swift', anchor: 'func confirmCommitment('},
    ],
  },
  {
    feature: 'detail-scale',
    tests: [
      'testFiveThousandSegmentDetailRendersFromDisposableScaleFixture',
      'testTwentyThousandSegmentDetailRendersFromDisposableScaleFixture',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingTranscriptSection.swift', anchor: '"detail-transcript-title"'},
    ],
  },
  {
    feature: 'dismissible-suggestions-and-feedback',
    tests: [
      'testAISuggestionsCanBeIgnoredAndPlaybackOffersClearMix',
      'testSummaryFeedbackIsExplicitReversibleAndLocal',
      'testStandfirstControlsStayWholeInTheNarrowestWindow',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/ChipLabel.swift', anchor: 'DismissibleSuggestionChip'},
      {path: 'Sources/portavoz-app/SummaryClaimFeedbackView.swift', anchor: '"summary-feedback-correction"'},
    ],
  },
  {
    feature: 'many-voices',
    tests: [
      'testManyVoicesKeepSixInTheCastAndFoldTheRestIntoOthers',
      'testVoiceStripsRunUpToTheirRowControls',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingVoicesTable.swift', anchor: '"cast-others"'},
      {path: 'Sources/portavoz-app/MeetingVoicesTable.swift', anchor: '"voice-only-\\(speaker.label)"'},
    ],
  },
  {
    feature: 'document-header',
    tests: ['testMeetingPageReadsLikeADocument'],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingDetailHeaderSection.swift', anchor: '"detail-kicker"'},
      {path: 'Sources/portavoz-app/MeetingDetailActionSection.swift', anchor: '"detail-more-menu"'},
      {path: 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift', anchor: '"detail-standfirst"'},
    ],
  },
  {
    feature: 'family-controls',
    tests: ['testFamilyControlsShapeCastSuggestionsTabsAndCommitmentCards'],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift', anchor: '"summary-tab-0"'},
      {path: 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift', anchor: '"summary-tab-todos"'},
      {path: 'Sources/portavoz-app/MeetingTranscriptTranslationControls.swift', anchor: '"detail-transcript-language-original"'},
      {path: 'Sources/portavoz-app/MeetingCommitmentInboxSection.swift', anchor: '"commitment-\\(candidate.id.uuidString)-caption"'},
    ],
  },
  {
    feature: 'skill-proposals',
    tests: [
      'testEmailRecapSkillPreviewsAndHandsOffWithoutSending',
      'testFailedSkillEffectRetriesItsOriginalProposal',
      'testSecretGistSkillPreviewsPublishesAndReceiptsExactDocument',
      'testSkillProposalJourneyFromBannerToReceipt',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/GitHubIssueSkillSheet.swift', anchor: '"github-issue-sheet"'},
      {path: 'Sources/portavoz-app/MeetingActionItemsView.swift', anchor: '"action-item-\\(item.id.uuidString)-github"'},
      {path: 'Sources/portavoz-app/SkillOfferBanner.swift', anchor: '"skill-offer-menu"'},
      {path: 'Sources/portavoz-app/SkillConfirmSheet.swift', anchor: '"skill-confirm-sheet"'},
      {path: 'Sources/portavoz-app/MeetingDetailActivityLine.swift', anchor: '"skill-receipt-\\(receipt.skillID)"'},
    ],
  },
  {
    feature: 'decision-confirmation',
    tests: ['testDecisionCanBeConfirmedAboutATopic'],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/DecisionConfirmSheet.swift', anchor: '"decision-confirm-sheet"'},
      {path: 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift', anchor: '"\\(identifier)-confirmed"'},
      {path: 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift', anchor: '"\\(identifier)-retract-\\(link.id.rawValue.uuidString)"'},
    ],
  },
  {
    feature: 'evidence-navigation',
    tests: ['testEvidenceSourcesJumpToTheirExactTranscriptAndAudio'],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingDetailPlaybackNavigation.swift', anchor: 'transcript.reveal('},
      {path: 'Sources/portavoz-app/MeetingDetailRailSection.swift', anchor: '"detail-apuntador-section"'},
    ],
  },
  {
    feature: 'exports',
    tests: ['testExportMenuOffersSubtitleFormats'],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingDetailActionSection.swift', anchor: '"detail-export-menu"'},
      {path: 'Sources/portavoz-app/MeetingDetailCoordinator+Documents.swift', anchor: 'func handleExportAction('},
    ],
  },
  {
    feature: 'notes-and-recap',
    tests: ['testRecapSheetDraftsFromTheSummaryWithoutTheTranscript'],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingRecapSheet.swift', anchor: '"recap-title"'},
    ],
  },
  {
    feature: 'playback-and-clips',
    tests: [
      'testPlayerMarksAClipJumpsFromALineAndPlaysOneVoice',
      'testReopeningAMeetingResumesWhereListeningStopped',
      'testPlayerDocksAcrossTheDetailUnderThePage',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingDetailPlayerSection.swift', anchor: '"detail-player-section"'},
      {path: 'Sources/portavoz-app/MeetingPlayerBar.swift', anchor: '"player-play-pause"'},
      {path: 'Sources/portavoz-app/MeetingPlayerBar.swift', anchor: '"clip-export"'},
    ],
  },
  {
    feature: 'processing-and-refine',
    tests: [
      'testFailedDurableProcessingOffersOneRecoveryAction',
      'testRunningRefineCanBeCanceledWithoutChangingTheTranscript',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingDetailSummaryPlaceholder.swift', anchor: '"detail-summary-abandoned"'},
      {path: 'Sources/portavoz-app/MeetingDetailTrustSection.swift', anchor: '"detail-recover-with-refine"'},
      {path: 'Sources/portavoz-app/MeetingDetailActionSection.swift', anchor: '"detail-refine"'},
      {path: 'Sources/portavoz-app/MeetingDetailRefineReviewSheet.swift', anchor: '"detail-refine-review"'},
    ],
  },
  {
    feature: 'right-rail-and-mirror',
    tests: ['testFreshQualifyingMeetingShowsThePostMeetingMirror'],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MirrorCard.swift', anchor: '"mirror-card"'},
    ],
  },
  {
    feature: 'review-surfaces',
    tests: ['testMeetingReviewSurfacesRemainCompleteAndActionable'],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingDetailNotesSection.swift', anchor: '"detail-enhance-notes"'},
      {path: 'Sources/portavoz-app/MeetingDetailRailSection.swift', anchor: '"detail-secondary-rail"'},
      {path: 'Sources/portavoz-app/MeetingVoicesTable.swift', anchor: '"detail-meeting-health"'},
      {path: 'Sources/portavoz-app/MeetingTranscriptSection.swift', anchor: '"detail-chapters"'},
      {path: 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift', anchor: '"detail-generated-document"'},
    ],
  },
  {
    feature: 'speaker-identity',
    tests: [
      'testAConfidentVoiceMatchNamesTheSpeakerAndCanBeUndone',
      'testNamedSpeakerCanBeRememberedAsCanonicalPerson',
      'testUnnamedSpeakerOffersExplicitNameSuggestions',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingDetailHeaderSection.swift', anchor: '"detail-suggest-names"'},
      {path: 'Sources/portavoz-app/MeetingDetailPeopleSection.swift', anchor: '"person-remember-offer"'},
      {path: 'Sources/portavoz-app/MeetingDetailCoordinator+Identity.swift', anchor: 'func acceptNameSuggestion('},
      {path: 'Sources/portavoz-app/AutomaticSpeakerNamePresentation.swift', anchor: '"detail-voice-auto-undo-'},
      {path: 'Sources/portavoz-app/SpeakerRenameSheet.swift', anchor: '"speaker-name-did-you-mean"'},
    ],
  },
  {
    feature: 'summary-and-structures',
    tests: [
      'testMostRecentRecipeRemainsVisibleAfterReload',
      'testNoAppleIntelligenceSummaryFailureOpensExactSetupAndExplainsApuntador',
      'testRegenerateMenuOffersEveryDetailLevel',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingDetailSummaryPlaceholder.swift', anchor: '"detail-generate-summary"'},
      {path: 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift', anchor: '"detail-structure-menu"'},
      {path: 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift', anchor: '"detail-summary-detail-menu"'},
    ],
  },
  {
    feature: 'transcript-corrections',
    tests: [
      'testCorrectedTranscriptMarksDerivedArtifactsStale',
      'testExplicitApuntadorRefreshUsesCorrectedTranscript',
      'testNoAppleIntelligenceApuntadorRefreshPreservesStaleAnswers',
      'testTranscriptCorrectionKeepsOriginalEvidenceAndDurableUndo',
      'testTranscriptStructuralCorrectionsSplitMergeHideAndRestoreEvidence',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift', anchor: '"detail-stale-summary-regenerate"'},
      {path: 'Sources/portavoz-app/MeetingDetailRailSection.swift', anchor: '"detail-apuntador-refresh"'},
      {path: 'Sources/portavoz-app/TranscriptCorrectionEditor.swift', anchor: '"transcript-correction-original-evidence"'},
      {path: 'Sources/portavoz-app/TranscriptSegmentsView.swift', anchor: '"transcript-correct-\\(sourceID.uuidString)"'},
      {path: 'Sources/portavoz-app/TranscriptStructuralCorrectionEditor.swift', anchor: '"transcript-structure-original-evidence"'},
    ],
  },
  {
    feature: 'transcript-document',
    tests: [
      'testNarrowTranscriptPutsTheSpeakerAboveTheLine',
      'testTranscriptReadsAsChaptersAndTurns',
    ],
    sourceAnchors: [
      {path: 'Sources/portavoz-app/TranscriptSegmentsView.swift', anchor: '"transcript-chapter-\\(Int(chapter.startTime))"'},
      {path: 'Sources/portavoz-app/TranscriptSegmentsView.swift', anchor: '"transcript-speaker-\\(row.id.uuidString)"'},
    ],
  },
]);

export class ContractError extends Error {}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

export function readJson(filePath) {
  let raw;
  try {
    raw = readFileSync(filePath, 'utf8');
  } catch {
    throw new ContractError(`cannot read contract: ${filePath}`);
  }
  try {
    return parseStrictJson(raw, {integersOnly: true});
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new ContractError(`duplicate JSON key: ${error.key}`);
    }
    throw new ContractError(`invalid contract JSON: ${error.message}`);
  }
}

function exactObject(value, keys, label) {
  if (!isPlainObject(value)) {
    throw new ContractError(`${label} must be an object`);
  }
  const actual = new Set(Object.keys(value));
  const missing = [...keys].filter(k => !actual.has(k)).sort(compareCodePoint);
  const unknown = [...actual].filter(k => !keys.has(k)).sort(compareCodePoint);
  if (missing.length > 0 || unknown.length > 0) {
    throw new ContractError(
      `${label} keys differ; missing=${JSON.stringify(missing)}, unknown=${JSON.stringify(unknown)}`,
    );
  }
  return value;
}

function stringList(value, label) {
  if (!Array.isArray(value) || value.length === 0) {
    throw new ContractError(`${label} must be a non-empty string array`);
  }
  if (!value.every(item => typeof item === 'string' && item.length > 0)) {
    throw new ContractError(`${label} must contain non-empty strings`);
  }
  const expected = [...new Set(value)].sort(compareCodePoint);
  if (!isDeepStrictEqual(value, expected)) {
    throw new ContractError(`${label} must be sorted and unique`);
  }
  return value;
}

function sourceText(root, relativePath) {
  try {
    return readFileSync(join(root, relativePath), 'utf8');
  } catch {
    throw new ContractError(`cannot read source: ${relativePath}`);
  }
}

export function interactionSignals(root) {
  const observed = new Map();
  for (const relativePath of INTERACTION_SOURCE_PATHS) {
    for (const rawLine of sourceText(root, relativePath).split(/\r?\n/)) {
      const commentIndex = rawLine.indexOf('//');
      const line = (commentIndex === -1 ? rawLine : rawLine.slice(0, commentIndex)).trim();
      if (!line) continue;
      for (const [category, pattern] of SIGNAL_PATTERNS) {
        if (pattern.test(line)) {
          const key = `${relativePath}\0${category}\0${line}`;
          const existing = observed.get(key);
          if (existing) {
            existing.occurrences += 1;
          } else {
            observed.set(key, {path: relativePath, category, source: line, occurrences: 1});
          }
        }
      }
    }
  }
  return [...observed.values()].sort(
    (a, b) =>
      compareCodePoint(a.path, b.path) ||
      compareCodePoint(a.category, b.category) ||
      compareCodePoint(a.source, b.source),
  );
}

export function uiTestCatalog(root) {
  const source = sourceText(root, UI_TEST_RELATIVE);
  const matches = [...source.matchAll(/^\s*func\s+(test\w+)\s*\(/gm)];
  if (matches.length === 0) {
    throw new ContractError('MeetingDetailUITests contains no test methods');
  }
  const catalog = {};
  for (let index = 0; index < matches.length; index += 1) {
    const match = matches[index];
    const name = match[1];
    if (Object.prototype.hasOwnProperty.call(catalog, name)) {
      throw new ContractError(`duplicate UI test method: ${name}`);
    }
    const end = index + 1 < matches.length ? matches[index + 1].index : source.length;
    const body = source.slice(match.index, end);
    const screenshotCalls = [
      ...body.matchAll(/attachScreenshot\(\s*of:\s*[^,\n]+,\s*(named|names):\s*([\s\S]*?)\s*\)/g),
    ];
    const rawCount = body.split('attachScreenshot(').length - 1;
    if (screenshotCalls.length !== rawCount) {
      throw new ContractError(`${name} uses an unsupported screenshot attachment`);
    }
    const screenshotNames = [];
    for (const call of screenshotCalls) {
      const [, label, argument] = call;
      if (label === 'named') {
        const literal = /^"([^"\n]+)"$/.exec(argument);
        if (!literal) {
          throw new ContractError(`${name} uses a non-literal screenshot attachment`);
        }
        screenshotNames.push(literal[1]);
        continue;
      }
      const literalList = /^\[([\s\S]*)\]$/.exec(argument);
      if (!literalList) {
        throw new ContractError(`${name} uses a non-literal multi-name screenshot attachment`);
      }
      const contents = literalList[1];
      const names = [...contents.matchAll(/"([^"\n]+)"/g)].map(m => m[1]);
      const residual = contents.replace(/"[^"\n]+"/g, '');
      if (names.length === 0 || !/^[\s,]*$/.test(residual)) {
        throw new ContractError(`${name} uses a non-literal multi-name screenshot attachment`);
      }
      screenshotNames.push(...names);
    }
    catalog[name] = [...new Set(screenshotNames)].sort(compareCodePoint);
  }
  return catalog;
}

function fileSha256(filePath) {
  try {
    return createHash('sha256').update(readFileSync(filePath)).digest('hex');
  } catch {
    throw new ContractError(`cannot read performance evidence: ${filePath}`);
  }
}

export function snapshot(root) {
  const catalog = uiTestCatalog(root);
  const owners = DEFAULT_FEATURE_OWNERSHIP.map(rawOwner => {
    const tests = [...rawOwner.tests].sort(compareCodePoint);
    const screenshots = tests
      .flatMap(testName => catalog[testName] ?? [])
      .sort(compareCodePoint);
    return {
      feature: rawOwner.feature,
      tests,
      sourceAnchors: [...rawOwner.sourceAnchors]
        .map(item => ({...item}))
        .sort((a, b) => compareCodePoint(a.path, b.path) || compareCodePoint(a.anchor, b.anchor)),
      screenshots,
    };
  }).sort((a, b) => compareCodePoint(a.feature, b.feature));

  return {
    schemaVersion: 2,
    kind: 'meeting-detail-interaction-baseline',
    requiredLocales: ['en', 'es'],
    interactionSources: [...INTERACTION_SOURCE_PATHS],
    interactionSignals: interactionSignals(root),
    featureOwnership: owners,
    performanceEvidence: PERFORMANCE_EVIDENCE_PATHS.map(relativePath => ({
      path: relativePath,
      sha256: fileSha256(join(root, relativePath)),
    })),
    performanceMeasurementLimitations: [...PERFORMANCE_MEASUREMENT_LIMITATIONS],
  };
}

export function validateContract(raw, root) {
  const contract = exactObject(raw, TOP_LEVEL_KEYS, 'contract');
  if (contract.schemaVersion !== 2) {
    throw new ContractError('unsupported contract schemaVersion');
  }
  if (contract.kind !== 'meeting-detail-interaction-baseline') {
    throw new ContractError('unsupported contract kind');
  }
  if (!isDeepStrictEqual(contract.requiredLocales, ['en', 'es'])) {
    throw new ContractError('Meeting Detail evidence must cover en and es');
  }
  if (!isDeepStrictEqual(contract.interactionSources, [...INTERACTION_SOURCE_PATHS])) {
    throw new ContractError('interactionSources do not match the reviewed boundary');
  }
  if (
    !isDeepStrictEqual(
      contract.performanceMeasurementLimitations,
      [...PERFORMANCE_MEASUREMENT_LIMITATIONS],
    )
  ) {
    throw new ContractError('performance measurement limitations were changed or hidden');
  }

  const expectedSignals = interactionSignals(root);
  const signals = contract.interactionSignals;
  if (!Array.isArray(signals) || signals.length === 0) {
    throw new ContractError('interactionSignals must be a non-empty array');
  }
  for (let index = 0; index < signals.length; index += 1) {
    const item = exactObject(signals[index], SIGNAL_KEYS, `interactionSignals[${index}]`);
    if (!SIGNAL_CATEGORIES.has(item.category)) {
      throw new ContractError(`interactionSignals[${index}] has unknown category`);
    }
    if (typeof item.occurrences !== 'number' || !Number.isInteger(item.occurrences) || item.occurrences < 1) {
      throw new ContractError(`interactionSignals[${index}] has invalid occurrences`);
    }
    for (const key of ['path', 'source']) {
      if (typeof item[key] !== 'string' || !item[key]) {
        throw new ContractError(`interactionSignals[${index}].${key} is invalid`);
      }
    }
  }
  if (!isDeepStrictEqual(signals, expectedSignals)) {
    throw new ContractError('interaction signals differ from the reviewed source baseline');
  }

  const catalog = uiTestCatalog(root);
  const owners = contract.featureOwnership;
  if (!Array.isArray(owners) || owners.length === 0) {
    throw new ContractError('featureOwnership must be a non-empty array');
  }
  const sortedOwners = [...owners].sort((a, b) =>
    compareCodePoint(a?.feature ?? '', b?.feature ?? ''),
  );
  if (!isDeepStrictEqual(owners, sortedOwners)) {
    throw new ContractError('featureOwnership must be sorted by feature');
  }

  const claimedTests = [];
  const claimedFeatures = [];
  for (let index = 0; index < owners.length; index += 1) {
    const item = exactObject(owners[index], OWNER_KEYS, `featureOwnership[${index}]`);
    const feature = item.feature;
    if (typeof feature !== 'string' || !feature) {
      throw new ContractError(`featureOwnership[${index}].feature is invalid`);
    }
    claimedFeatures.push(feature);
    const tests = stringList(item.tests, `featureOwnership[${index}].tests`);
    const screenshots = item.screenshots;
    if (
      !Array.isArray(screenshots) ||
      !screenshots.every(name => typeof name === 'string' && name.length > 0)
    ) {
      throw new ContractError(`featureOwnership[${index}].screenshots is invalid`);
    }
    if (!isDeepStrictEqual(screenshots, [...new Set(screenshots)].sort(compareCodePoint))) {
      throw new ContractError(`featureOwnership[${index}].screenshots must be sorted and unique`);
    }
    const expectedScreenshots = tests
      .flatMap(testName => catalog[testName] ?? [])
      .sort(compareCodePoint);
    if (!isDeepStrictEqual(screenshots, expectedScreenshots)) {
      throw new ContractError(`featureOwnership[${index}] screenshot ownership differs`);
    }
    const anchors = item.sourceAnchors;
    if (!Array.isArray(anchors) || anchors.length === 0) {
      throw new ContractError(`featureOwnership[${index}] needs source anchors`);
    }
    const sortedAnchors = [...anchors].sort(
      (a, b) =>
        compareCodePoint(a?.path ?? '', b?.path ?? '') ||
        compareCodePoint(a?.anchor ?? '', b?.anchor ?? ''),
    );
    if (!isDeepStrictEqual(anchors, sortedAnchors)) {
      throw new ContractError(`featureOwnership[${index}].sourceAnchors must be sorted`);
    }
    for (let anchorIndex = 0; anchorIndex < anchors.length; anchorIndex += 1) {
      const entry = exactObject(
        anchors[anchorIndex],
        ANCHOR_KEYS,
        `featureOwnership[${index}].sourceAnchors[${anchorIndex}]`,
      );
      if (!INTERACTION_SOURCE_PATHS.includes(entry.path)) {
        throw new ContractError('feature source anchor is outside the reviewed boundary');
      }
      if (typeof entry.anchor !== 'string' || !entry.anchor) {
        throw new ContractError('feature source anchor is empty');
      }
      if (!sourceText(root, entry.path).includes(entry.anchor)) {
        throw new ContractError(
          `feature source anchor is missing: ${entry.path}::${entry.anchor}`,
        );
      }
    }
    claimedTests.push(...tests);
  }

  if (claimedFeatures.length !== new Set(claimedFeatures).size) {
    throw new ContractError('featureOwnership repeats a feature');
  }
  const counts = new Map();
  for (const name of claimedTests) {
    counts.set(name, (counts.get(name) ?? 0) + 1);
  }
  const duplicateTests = [...counts.entries()]
    .filter(([, count]) => count > 1)
    .map(([name]) => name)
    .sort(compareCodePoint);
  if (duplicateTests.length > 0) {
    throw new ContractError(`UI tests have multiple owners: ${JSON.stringify(duplicateTests)}`);
  }

  const actualTests = new Set(Object.keys(catalog));
  const claimedTestSet = new Set(claimedTests);
  const missingTests = [...actualTests].filter(t => !claimedTestSet.has(t)).sort(compareCodePoint);
  const unknownTests = [...claimedTestSet].filter(t => !actualTests.has(t)).sort(compareCodePoint);
  if (missingTests.length > 0 || unknownTests.length > 0) {
    throw new ContractError(
      `UI test ownership differs; missing=${JSON.stringify(missingTests)}, unknown=${JSON.stringify(unknownTests)}`,
    );
  }

  const evidence = contract.performanceEvidence;
  if (!Array.isArray(evidence)) {
    throw new ContractError('performanceEvidence must be an array');
  }
  const expectedEvidence = [];
  for (let index = 0; index < evidence.length; index += 1) {
    const item = exactObject(evidence[index], EVIDENCE_KEYS, `performanceEvidence[${index}]`);
    if (typeof item.path !== 'string' || typeof item.sha256 !== 'string') {
      throw new ContractError(`performanceEvidence[${index}] is invalid`);
    }
    if (!/^[0-9a-f]{64}$/.test(item.sha256)) {
      throw new ContractError(`performanceEvidence[${index}].sha256 is invalid`);
    }
    expectedEvidence.push({path: item.path, sha256: fileSha256(join(root, item.path))});
  }
  if (!isDeepStrictEqual(evidence.map(item => item.path), [...PERFORMANCE_EVIDENCE_PATHS])) {
    throw new ContractError('performanceEvidence paths do not match the reviewed boundary');
  }
  if (!isDeepStrictEqual(evidence, expectedEvidence)) {
    throw new ContractError('performance evidence digest changed');
  }
  return contract;
}

export function writeSnapshot(filePath, root) {
  const document = snapshot(root);
  validateContract(document, root);
  mkdirSync(dirname(filePath), {recursive: true});
  writeFileSync(filePath, `${JSON.stringify(document, null, 2)}\n`, 'utf8');
}

function parseArgs(argv) {
  const command = argv[0];
  if (command === 'verify') {
    let contract = DEFAULT_CONTRACT;
    for (let i = 1; i < argv.length; i += 1) {
      if (argv[i] === '--contract' && i + 1 < argv.length) {
        contract = argv[++i];
      } else if (argv[i].startsWith('--contract=')) {
        contract = argv[i].slice('--contract='.length);
      } else {
        throw new ContractError(`unexpected argument: ${argv[i]}`);
      }
    }
    return {command, contract};
  }
  if (command === 'snapshot') {
    let output = DEFAULT_CONTRACT;
    for (let i = 1; i < argv.length; i += 1) {
      if (argv[i] === '--output' && i + 1 < argv.length) {
        output = argv[++i];
      } else if (argv[i].startsWith('--output=')) {
        output = argv[i].slice('--output='.length);
      } else {
        throw new ContractError(`unexpected argument: ${argv[i]}`);
      }
    }
    return {command, output};
  }
  throw new ContractError('usage: meeting_detail_contract.mjs <verify|snapshot> ...');
}

export function main(argv = process.argv.slice(2)) {
  try {
    const options = parseArgs(argv);
    if (options.command === 'snapshot') {
      writeSnapshot(options.output, REPOSITORY);
      process.stdout.write(`${options.output}\n`);
      return 0;
    }
    const contract = validateContract(readJson(options.contract), REPOSITORY);
    const totalTests = contract.featureOwnership.reduce(
      (sum, owner) => sum + owner.tests.length,
      0,
    );
    process.stdout.write(
      `Meeting Detail contract verified: ${contract.interactionSignals.length} signals, ` +
        `${contract.featureOwnership.length} owners, ${totalTests} UI tests.\n`,
    );
    return 0;
  } catch (error) {
    process.stderr.write(
      `meeting-detail-contract: ${error instanceof Error ? error.message : String(error)}\n`,
    );
    return 1;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
