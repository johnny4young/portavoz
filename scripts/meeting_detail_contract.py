#!/usr/bin/env python3
"""Snapshot and verify the reviewed Meeting Detail interaction boundary."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from collections import Counter
from pathlib import Path
from typing import Any


REPOSITORY = Path(__file__).resolve().parents[1]
DEFAULT_CONTRACT = (
    REPOSITORY / "docs" / "evidence" / "meeting-detail-interaction-contract.json"
)
UI_TEST_SOURCE = REPOSITORY / "Tests" / "PortavozUITests" / "MeetingDetailUITests.swift"

INTERACTION_SOURCE_PATHS = (
    "Sources/portavoz-app/AutoSelectTextField.swift",
    "Sources/portavoz-app/ChipLabel.swift",
    "Sources/portavoz-app/CustomStructureSheet.swift",
    "Sources/portavoz-app/DecisionConfirmSheet.swift",
    "Sources/portavoz-app/GitHubIssueSkillSheet.swift",
    "Sources/portavoz-app/MeetingActionItemsView.swift",
    "Sources/portavoz-app/MeetingCommitmentInboxSection.swift",
    "Sources/portavoz-app/MeetingDetailActionSection.swift",
    "Sources/portavoz-app/MeetingDetailActivityLine.swift",
    "Sources/portavoz-app/MeetingDetailCoordinator+Commitments.swift",
    "Sources/portavoz-app/MeetingDetailCoordinator+Documents.swift",
    "Sources/portavoz-app/MeetingDetailCoordinator+Identity.swift",
    "Sources/portavoz-app/MeetingDetailCoordinator+Skills.swift",
    "Sources/portavoz-app/MeetingDetailCoordinator.swift",
    "Sources/portavoz-app/MeetingDetailFlowHost.swift",
    "Sources/portavoz-app/MeetingDetailFlowState.swift",
    "Sources/portavoz-app/MeetingDetailHeaderSection.swift",
    "Sources/portavoz-app/MeetingDetailNotesSection.swift",
    "Sources/portavoz-app/MeetingDetailPlaybackNavigation.swift",
    "Sources/portavoz-app/MeetingDetailPageLayout.swift",
    "Sources/portavoz-app/MeetingDetailPlayerSection.swift",
    "Sources/portavoz-app/MeetingDetailRailSection.swift",
    "Sources/portavoz-app/MeetingDetailRefineReviewSheet.swift",
    "Sources/portavoz-app/MeetingDetailScene.swift",
    "Sources/portavoz-app/MeetingDetailSummaryPlaceholder.swift",
    "Sources/portavoz-app/MeetingDetailTrustSection.swift",
    "Sources/portavoz-app/MeetingDetailView.swift",
    "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
    "Sources/portavoz-app/SkillConfirmSheet.swift",
    "Sources/portavoz-app/SkillOfferBanner.swift",
    "Sources/portavoz-app/MeetingPlayerBar.swift",
    "Sources/portavoz-app/MeetingRecapSheet.swift",
    "Sources/portavoz-app/MeetingTranscriptSection.swift",
    "Sources/portavoz-app/MeetingTranscriptTranslationControls.swift",
    "Sources/portavoz-app/MirrorCard.swift",
    "Sources/portavoz-app/SummaryClaimFeedbackView.swift",
    "Sources/portavoz-app/TranscriptCorrectionEditor.swift",
    "Sources/portavoz-app/TranscriptSegmentsView.swift",
    "Sources/portavoz-app/TranscriptStructuralCorrectionEditor.swift",
    "Sources/portavoz-app/MeetingVoicesTable.swift",
    "Sources/portavoz-app/MeetingMarginNotesView.swift",
    "Sources/portavoz-app/MeetingDetailPeopleSection.swift",
    "Sources/portavoz-app/CommitmentReviewLaterMenu.swift",
    "Sources/portavoz-app/AutomaticSpeakerNamePresentation.swift",
    "Sources/portavoz-app/SpeakerRenameSheet.swift",
)

PERFORMANCE_EVIDENCE_PATHS = (
    "docs/evidence/meeting-detail-performance-baseline-20260801.json",
    "scripts/meeting_detail_performance.py",
    "scripts/run-detail-ui-baseline.sh",
)

PERFORMANCE_MEASUREMENT_LIMITATIONS = (
    "SwiftUI body invalidation rows depend on xctrace toolchain availability; "
    "a missing export is recorded as unavailable and never interpreted as zero.",
)

SIGNAL_PATTERNS = (
    ("state", re.compile(r"@(State|AppStorage|FocusState)\b")),
    (
        "control",
        re.compile(
            r"\b(Button|Menu|Toggle|Picker|TextField|TextEditor|Slider|Link|"
            r"AutoSelectTextField|SpeakerPill|DismissibleSuggestionChip|DragGesture)\b"
        ),
    ),
    (
        "presentation",
        re.compile(
            r"\.(sheet|alert|confirmationDialog|fileExporter|fileImporter|"
            r"popover|fullScreenCover)\b"
        ),
    ),
    ("keyboard", re.compile(r"\.keyboardShortcut\b")),
    (
        "identifier",
        re.compile(r"\.(accessibilityIdentifier|setAccessibilityIdentifier)\b"),
    ),
    (
        "navigation",
        re.compile(
            r"\b(openSettings|NSWorkspace\.shared\.(?:open|"
            r"activateFileViewerSelecting))\b|\broute\s*=|\.seek\b|\bonSeek\s*:"
        ),
    ),
)

TOP_LEVEL_KEYS = {
    "schemaVersion",
    "kind",
    "requiredLocales",
    "interactionSources",
    "interactionSignals",
    "featureOwnership",
    "performanceEvidence",
    "performanceMeasurementLimitations",
}
SIGNAL_KEYS = {"path", "category", "source", "occurrences"}
OWNER_KEYS = {"feature", "tests", "sourceAnchors", "screenshots"}
ANCHOR_KEYS = {"path", "anchor"}
EVIDENCE_KEYS = {"path", "sha256"}


DEFAULT_FEATURE_OWNERSHIP = (
    {
        "feature": "page-scroll",
        "tests": [
            "testShortWindowPageReachesSummaryAndTranscriptCorrection",
            "testNarrowMeetingPageReadsAsOneColumn",
            "testWideMeetingPagePutsTheMarginBesideTheReadingColumn",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingDetailView.swift",
                "anchor": '"detail-page-scroll"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailPageLayout.swift",
                "anchor": "struct MeetingDetailPageLayout: Layout",
            },
        ],
    },
    {
        "feature": "commitment-confirmation",
        "tests": [
            "testCommitmentInboxRequiresEvidenceReviewBeforeConfirmation",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingCommitmentInboxSection.swift",
                "anchor": '"detail-commitment-inbox"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailCoordinator+Commitments.swift",
                "anchor": "func confirmCommitment(",
            },
        ],
    },
    {
        "feature": "detail-scale",
        "tests": [
            "testFiveThousandSegmentDetailRendersFromDisposableScaleFixture",
            "testTwentyThousandSegmentDetailRendersFromDisposableScaleFixture",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingTranscriptSection.swift",
                "anchor": '"detail-transcript-title"',
            },
        ],
    },
    {
        "feature": "dismissible-suggestions-and-feedback",
        "tests": [
            "testAISuggestionsCanBeIgnoredAndPlaybackOffersClearMix",
            "testSummaryFeedbackIsExplicitReversibleAndLocal",
            "testStandfirstControlsStayWholeInTheNarrowestWindow",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/ChipLabel.swift",
                "anchor": "DismissibleSuggestionChip",
            },
            {
                "path": "Sources/portavoz-app/SummaryClaimFeedbackView.swift",
                "anchor": '"summary-feedback-correction"',
            },
        ],
    },
    {
        "feature": "many-voices",
        "tests": [
            "testManyVoicesKeepSixInTheCastAndFoldTheRestIntoOthers",
            "testVoiceStripsRunUpToTheirRowControls",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingVoicesTable.swift",
                "anchor": '"cast-others"',
            },
            {
                "path": "Sources/portavoz-app/MeetingVoicesTable.swift",
                "anchor": '"voice-only-\\(speaker.label)"',
            },
        ],
    },
    {
        "feature": "document-header",
        "tests": [
            "testMeetingPageReadsLikeADocument",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingDetailHeaderSection.swift",
                "anchor": '"detail-kicker"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailActionSection.swift",
                "anchor": '"detail-more-menu"',
            },
            {
                "path": "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
                "anchor": '"detail-standfirst"',
            },
        ],
    },
    {
        "feature": "family-controls",
        "tests": [
            "testFamilyControlsShapeCastSuggestionsTabsAndCommitmentCards",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
                "anchor": '"summary-tab-0"',
            },
            {
                "path": "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
                "anchor": '"summary-tab-todos"',
            },
            {
                "path": "Sources/portavoz-app/MeetingTranscriptTranslationControls.swift",
                "anchor": '"detail-transcript-language-original"',
            },
            {
                "path": "Sources/portavoz-app/MeetingCommitmentInboxSection.swift",
                "anchor": '"commitment-\\(candidate.id.uuidString)-caption"',
            },
        ],
    },
    {
        "feature": "skill-proposals",
        "tests": [
            "testEmailRecapSkillPreviewsAndHandsOffWithoutSending",
            "testFailedSkillEffectRetriesItsOriginalProposal",
            "testSecretGistSkillPreviewsPublishesAndReceiptsExactDocument",
            "testSkillProposalJourneyFromBannerToReceipt",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/GitHubIssueSkillSheet.swift",
                "anchor": '"github-issue-sheet"',
            },
            {
                "path": "Sources/portavoz-app/MeetingActionItemsView.swift",
                "anchor": '"action-item-\\(item.id.uuidString)-github"',
            },
            {
                "path": "Sources/portavoz-app/SkillOfferBanner.swift",
                "anchor": '"skill-offer-menu"',
            },
            {
                "path": "Sources/portavoz-app/SkillConfirmSheet.swift",
                "anchor": '"skill-confirm-sheet"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailActivityLine.swift",
                "anchor": '"skill-receipt-\\(receipt.skillID)"',
            },
        ],
    },
    {
        "feature": "decision-confirmation",
        "tests": [
            "testDecisionCanBeConfirmedAboutATopic",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/DecisionConfirmSheet.swift",
                "anchor": '"decision-confirm-sheet"',
            },
            {
                "path": "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
                "anchor": '"\\(identifier)-confirmed"',
            },
            {
                "path": "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
                "anchor": '"\\(identifier)-retract-\\(link.id.rawValue.uuidString)"',
            },
        ],
    },
    {
        "feature": "evidence-navigation",
        "tests": [
            "testEvidenceSourcesJumpToTheirExactTranscriptAndAudio",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingDetailPlaybackNavigation.swift",
                "anchor": "transcript.reveal(",
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailRailSection.swift",
                "anchor": '"detail-apuntador-section"',
            },
        ],
    },
    {
        "feature": "exports",
        "tests": ["testExportMenuOffersSubtitleFormats"],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingDetailActionSection.swift",
                "anchor": '"detail-export-menu"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailCoordinator+Documents.swift",
                "anchor": "func handleExportAction(",
            },
        ],
    },
    {
        "feature": "notes-and-recap",
        "tests": [
            "testRecapSheetDraftsFromTheSummaryWithoutTheTranscript",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingRecapSheet.swift",
                "anchor": '"recap-title"',
            },
        ],
    },
    {
        "feature": "playback-and-clips",
        "tests": [
            "testPlayerMarksAClipJumpsFromALineAndPlaysOneVoice",
            "testReopeningAMeetingResumesWhereListeningStopped",
            "testPlayerDocksAcrossTheDetailUnderThePage",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingDetailPlayerSection.swift",
                "anchor": '"detail-player-section"',
            },
            {
                "path": "Sources/portavoz-app/MeetingPlayerBar.swift",
                "anchor": '"player-play-pause"',
            },
            {
                "path": "Sources/portavoz-app/MeetingPlayerBar.swift",
                "anchor": '"clip-export"',
            },
        ],
    },
    {
        "feature": "processing-and-refine",
        "tests": [
            "testFailedDurableProcessingOffersOneRecoveryAction",
            "testRunningRefineCanBeCanceledWithoutChangingTheTranscript",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingDetailSummaryPlaceholder.swift",
                "anchor": '"detail-summary-abandoned"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailTrustSection.swift",
                "anchor": '"detail-recover-with-refine"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailActionSection.swift",
                "anchor": '"detail-refine"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailRefineReviewSheet.swift",
                "anchor": '"detail-refine-review"',
            },
        ],
    },
    {
        "feature": "right-rail-and-mirror",
        "tests": [
            "testFreshQualifyingMeetingShowsThePostMeetingMirror",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MirrorCard.swift",
                "anchor": '"mirror-card"',
            },
        ],
    },
    {
        "feature": "review-surfaces",
        "tests": [
            "testMeetingReviewSurfacesRemainCompleteAndActionable",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingDetailNotesSection.swift",
                "anchor": '"detail-enhance-notes"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailRailSection.swift",
                "anchor": '"detail-secondary-rail"',
            },
            {
                "path": "Sources/portavoz-app/MeetingVoicesTable.swift",
                "anchor": '"detail-meeting-health"',
            },
            {
                "path": "Sources/portavoz-app/MeetingTranscriptSection.swift",
                "anchor": '"detail-chapters"',
            },
            {
                "path": "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
                "anchor": '"detail-generated-document"',
            },
        ],
    },
    {
        "feature": "speaker-identity",
        "tests": [
            "testAConfidentVoiceMatchNamesTheSpeakerAndCanBeUndone",
            "testNamedSpeakerCanBeRememberedAsCanonicalPerson",
            "testUnnamedSpeakerOffersExplicitNameSuggestions",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingDetailHeaderSection.swift",
                "anchor": '"detail-suggest-names"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailPeopleSection.swift",
                "anchor": '"person-remember-offer"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailCoordinator+Identity.swift",
                "anchor": "func acceptNameSuggestion(",
            },
            {
                "path": "Sources/portavoz-app/AutomaticSpeakerNamePresentation.swift",
                "anchor": '"detail-voice-auto-undo-',
            },
            {
                "path": "Sources/portavoz-app/SpeakerRenameSheet.swift",
                "anchor": '"speaker-name-did-you-mean"',
            },
        ],
    },
    {
        "feature": "summary-and-structures",
        "tests": [
            "testMostRecentRecipeRemainsVisibleAfterReload",
            "testNoAppleIntelligenceSummaryFailureOpensExactSetupAndExplainsApuntador",
            "testRegenerateMenuOffersEveryDetailLevel",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingDetailSummaryPlaceholder.swift",
                "anchor": '"detail-generate-summary"',
            },
            {
                "path": "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
                "anchor": '"detail-structure-menu"',
            },
            {
                "path": "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
                "anchor": '"detail-summary-detail-menu"',
            },
        ],
    },
    {
        "feature": "transcript-corrections",
        "tests": [
            "testCorrectedTranscriptMarksDerivedArtifactsStale",
            "testExplicitApuntadorRefreshUsesCorrectedTranscript",
            "testNoAppleIntelligenceApuntadorRefreshPreservesStaleAnswers",
            "testTranscriptCorrectionKeepsOriginalEvidenceAndDurableUndo",
            "testTranscriptStructuralCorrectionsSplitMergeHideAndRestoreEvidence",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/MeetingGeneratedDocumentSection.swift",
                "anchor": '"detail-stale-summary-regenerate"',
            },
            {
                "path": "Sources/portavoz-app/MeetingDetailRailSection.swift",
                "anchor": '"detail-apuntador-refresh"',
            },
            {
                "path": "Sources/portavoz-app/TranscriptCorrectionEditor.swift",
                "anchor": '"transcript-correction-original-evidence"',
            },
            {
                "path": "Sources/portavoz-app/TranscriptSegmentsView.swift",
                "anchor": '"transcript-correct-\\(sourceID.uuidString)"',
            },
            {
                "path": "Sources/portavoz-app/TranscriptStructuralCorrectionEditor.swift",
                "anchor": '"transcript-structure-original-evidence"',
            },
        ],
    },
    {
        "feature": "transcript-document",
        "tests": [
            "testNarrowTranscriptPutsTheSpeakerAboveTheLine",
            "testTranscriptReadsAsChaptersAndTurns",
        ],
        "sourceAnchors": [
            {
                "path": "Sources/portavoz-app/TranscriptSegmentsView.swift",
                "anchor": '"transcript-chapter-\\(Int(chapter.startTime))"',
            },
            {
                "path": "Sources/portavoz-app/TranscriptSegmentsView.swift",
                "anchor": '"transcript-speaker-\\(row.id.uuidString)"',
            },
        ],
    },
)


class ContractError(ValueError):
    """The Meeting Detail contract is malformed or no longer current."""


def reject_duplicate_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ContractError(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def read_json(path: Path) -> Any:
    try:
        return json.loads(
            path.read_text(encoding="utf-8"),
            object_pairs_hook=reject_duplicate_keys,
            parse_constant=lambda value: (_ for _ in ()).throw(
                ContractError(f"non-finite JSON value: {value}")
            ),
        )
    except OSError as error:
        raise ContractError(f"cannot read contract: {path}") from error
    except json.JSONDecodeError as error:
        raise ContractError(f"invalid contract JSON: {error.msg}") from error


def exact_object(value: Any, keys: set[str], label: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise ContractError(f"{label} must be an object")
    actual = set(value)
    if actual != keys:
        missing = sorted(keys - actual)
        unknown = sorted(actual - keys)
        raise ContractError(
            f"{label} keys differ; missing={missing}, unknown={unknown}"
        )
    return value


def string_list(value: Any, label: str) -> list[str]:
    if not isinstance(value, list) or not value:
        raise ContractError(f"{label} must be a non-empty string array")
    if not all(isinstance(item, str) and item for item in value):
        raise ContractError(f"{label} must contain non-empty strings")
    if value != sorted(set(value)):
        raise ContractError(f"{label} must be sorted and unique")
    return value


def source_text(root: Path, relative_path: str) -> str:
    path = root / relative_path
    try:
        return path.read_text(encoding="utf-8")
    except OSError as error:
        raise ContractError(f"cannot read source: {relative_path}") from error


def interaction_signals(root: Path) -> list[dict[str, Any]]:
    observed: Counter[tuple[str, str, str]] = Counter()
    for relative_path in INTERACTION_SOURCE_PATHS:
        for raw_line in source_text(root, relative_path).splitlines():
            line = raw_line.split("//", 1)[0].strip()
            if not line:
                continue
            for category, pattern in SIGNAL_PATTERNS:
                if pattern.search(line):
                    observed[(relative_path, category, line)] += 1
    return [
        {
            "path": path,
            "category": category,
            "source": source,
            "occurrences": occurrences,
        }
        for (path, category, source), occurrences in sorted(observed.items())
    ]


def ui_test_catalog(root: Path) -> dict[str, list[str]]:
    source = source_text(
        root,
        str(UI_TEST_SOURCE.relative_to(REPOSITORY)),
    )
    matches = list(re.finditer(r"^\s*func\s+(test\w+)\s*\(", source, re.MULTILINE))
    if not matches:
        raise ContractError("MeetingDetailUITests contains no test methods")
    catalog: dict[str, list[str]] = {}
    for index, match in enumerate(matches):
        name = match.group(1)
        if name in catalog:
            raise ContractError(f"duplicate UI test method: {name}")
        end = matches[index + 1].start() if index + 1 < len(matches) else len(source)
        body = source[match.start():end]
        screenshot_names: list[str] = []
        screenshot_calls = list(
            re.finditer(
                r'attachScreenshot\(\s*of:\s*[^,\n]+,\s*'
                r'(named|names):\s*(.*?)\s*\)',
                body,
                flags=re.DOTALL,
            )
        )
        if len(screenshot_calls) != body.count("attachScreenshot("):
            raise ContractError(f"{name} uses an unsupported screenshot attachment")
        for call in screenshot_calls:
            label, argument = call.groups()
            if label == "named":
                literal = re.fullmatch(r'"([^"\n]+)"', argument)
                if literal is None:
                    raise ContractError(
                        f"{name} uses a non-literal screenshot attachment"
                    )
                screenshot_names.append(literal.group(1))
                continue

            literal_list = re.fullmatch(r"\[(.*)\]", argument, flags=re.DOTALL)
            if literal_list is None:
                raise ContractError(
                    f"{name} uses a non-literal multi-name screenshot attachment"
                )
            contents = literal_list.group(1)
            names = re.findall(r'"([^"\n]+)"', contents)
            residual = re.sub(r'"[^"\n]+"', "", contents)
            if not names or re.fullmatch(r"[\s,]*", residual) is None:
                raise ContractError(
                    f"{name} uses a non-literal multi-name screenshot attachment"
                )
            screenshot_names.extend(names)
        screenshots = sorted(set(screenshot_names))
        catalog[name] = screenshots
    return catalog


def file_sha256(path: Path) -> str:
    try:
        return hashlib.sha256(path.read_bytes()).hexdigest()
    except OSError as error:
        raise ContractError(f"cannot read performance evidence: {path}") from error


def snapshot(root: Path) -> dict[str, Any]:
    catalog = ui_test_catalog(root)
    owners: list[dict[str, Any]] = []
    for raw_owner in DEFAULT_FEATURE_OWNERSHIP:
        tests = sorted(raw_owner["tests"])
        owners.append(
            {
                "feature": raw_owner["feature"],
                "tests": tests,
                "sourceAnchors": sorted(
                    raw_owner["sourceAnchors"],
                    key=lambda item: (item["path"], item["anchor"]),
                ),
                "screenshots": sorted(
                    screenshot
                    for test in tests
                    for screenshot in catalog.get(test, [])
                ),
            }
        )
    return {
        "schemaVersion": 2,
        "kind": "meeting-detail-interaction-baseline",
        "requiredLocales": ["en", "es"],
        "interactionSources": list(INTERACTION_SOURCE_PATHS),
        "interactionSignals": interaction_signals(root),
        "featureOwnership": sorted(owners, key=lambda item: item["feature"]),
        "performanceEvidence": [
            {"path": path, "sha256": file_sha256(root / path)}
            for path in PERFORMANCE_EVIDENCE_PATHS
        ],
        "performanceMeasurementLimitations": list(
            PERFORMANCE_MEASUREMENT_LIMITATIONS
        ),
    }


def validate_contract(raw: Any, root: Path) -> dict[str, Any]:
    contract = exact_object(raw, TOP_LEVEL_KEYS, "contract")
    if contract["schemaVersion"] != 2:
        raise ContractError("unsupported contract schemaVersion")
    if contract["kind"] != "meeting-detail-interaction-baseline":
        raise ContractError("unsupported contract kind")
    if contract["requiredLocales"] != ["en", "es"]:
        raise ContractError("Meeting Detail evidence must cover en and es")
    if contract["interactionSources"] != list(INTERACTION_SOURCE_PATHS):
        raise ContractError("interactionSources do not match the reviewed boundary")
    if contract["performanceMeasurementLimitations"] != list(
        PERFORMANCE_MEASUREMENT_LIMITATIONS
    ):
        raise ContractError(
            "performance measurement limitations were changed or hidden"
        )

    expected_signals = interaction_signals(root)
    signals = contract["interactionSignals"]
    if not isinstance(signals, list) or not signals:
        raise ContractError("interactionSignals must be a non-empty array")
    for index, signal in enumerate(signals):
        item = exact_object(signal, SIGNAL_KEYS, f"interactionSignals[{index}]")
        if item["category"] not in {category for category, _ in SIGNAL_PATTERNS}:
            raise ContractError(f"interactionSignals[{index}] has unknown category")
        if not isinstance(item["occurrences"], int) or isinstance(
            item["occurrences"], bool
        ) or item["occurrences"] < 1:
            raise ContractError(f"interactionSignals[{index}] has invalid occurrences")
        for key in ("path", "source"):
            if not isinstance(item[key], str) or not item[key]:
                raise ContractError(f"interactionSignals[{index}].{key} is invalid")
    if signals != expected_signals:
        raise ContractError("interaction signals differ from the reviewed source baseline")

    catalog = ui_test_catalog(root)
    owners = contract["featureOwnership"]
    if not isinstance(owners, list) or not owners:
        raise ContractError("featureOwnership must be a non-empty array")
    if owners != sorted(owners, key=lambda item: item.get("feature", "")):
        raise ContractError("featureOwnership must be sorted by feature")
    claimed_tests: list[str] = []
    claimed_features: list[str] = []
    for index, owner in enumerate(owners):
        item = exact_object(owner, OWNER_KEYS, f"featureOwnership[{index}]")
        feature = item["feature"]
        if not isinstance(feature, str) or not feature:
            raise ContractError(f"featureOwnership[{index}].feature is invalid")
        claimed_features.append(feature)
        tests = string_list(item["tests"], f"featureOwnership[{index}].tests")
        screenshots = item["screenshots"]
        if not isinstance(screenshots, list) or not all(
            isinstance(name, str) and name for name in screenshots
        ):
            raise ContractError(f"featureOwnership[{index}].screenshots is invalid")
        if screenshots != sorted(set(screenshots)):
            raise ContractError(f"featureOwnership[{index}].screenshots must be sorted and unique")
        expected_screenshots = sorted(
            screenshot for test in tests for screenshot in catalog.get(test, [])
        )
        if screenshots != expected_screenshots:
            raise ContractError(f"featureOwnership[{index}] screenshot ownership differs")
        anchors = item["sourceAnchors"]
        if not isinstance(anchors, list) or not anchors:
            raise ContractError(f"featureOwnership[{index}] needs source anchors")
        if anchors != sorted(anchors, key=lambda value: (value.get("path", ""), value.get("anchor", ""))):
            raise ContractError(f"featureOwnership[{index}].sourceAnchors must be sorted")
        for anchor_index, anchor in enumerate(anchors):
            entry = exact_object(
                anchor,
                ANCHOR_KEYS,
                f"featureOwnership[{index}].sourceAnchors[{anchor_index}]",
            )
            if entry["path"] not in INTERACTION_SOURCE_PATHS:
                raise ContractError("feature source anchor is outside the reviewed boundary")
            if not isinstance(entry["anchor"], str) or not entry["anchor"]:
                raise ContractError("feature source anchor is empty")
            if entry["anchor"] not in source_text(root, entry["path"]):
                raise ContractError(
                    f"feature source anchor is missing: {entry['path']}::{entry['anchor']}"
                )
        claimed_tests.extend(tests)
    if len(claimed_features) != len(set(claimed_features)):
        raise ContractError("featureOwnership repeats a feature")
    duplicate_tests = sorted(
        name for name, count in Counter(claimed_tests).items() if count > 1
    )
    if duplicate_tests:
        raise ContractError(f"UI tests have multiple owners: {duplicate_tests}")
    actual_tests = set(catalog)
    claimed_test_set = set(claimed_tests)
    if claimed_test_set != actual_tests:
        missing = sorted(actual_tests - claimed_test_set)
        unknown = sorted(claimed_test_set - actual_tests)
        raise ContractError(
            f"UI test ownership differs; missing={missing}, unknown={unknown}"
        )

    evidence = contract["performanceEvidence"]
    if not isinstance(evidence, list):
        raise ContractError("performanceEvidence must be an array")
    expected_evidence = []
    for index, raw_evidence in enumerate(evidence):
        item = exact_object(raw_evidence, EVIDENCE_KEYS, f"performanceEvidence[{index}]")
        if not isinstance(item["path"], str) or not isinstance(item["sha256"], str):
            raise ContractError(f"performanceEvidence[{index}] is invalid")
        if re.fullmatch(r"[0-9a-f]{64}", item["sha256"]) is None:
            raise ContractError(f"performanceEvidence[{index}].sha256 is invalid")
        expected_evidence.append(
            {"path": item["path"], "sha256": file_sha256(root / item["path"])}
        )
    if [item["path"] for item in evidence] != list(PERFORMANCE_EVIDENCE_PATHS):
        raise ContractError("performanceEvidence paths do not match the reviewed boundary")
    if evidence != expected_evidence:
        raise ContractError("performance evidence digest changed")
    return contract


def write_snapshot(path: Path, root: Path) -> None:
    document = snapshot(root)
    validate_contract(document, root)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(document, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    verify = subparsers.add_parser("verify", help="verify the tracked baseline")
    verify.add_argument("--contract", type=Path, default=DEFAULT_CONTRACT)
    snapshot_parser = subparsers.add_parser(
        "snapshot", help="write a reviewed baseline candidate"
    )
    snapshot_parser.add_argument("--output", type=Path, default=DEFAULT_CONTRACT)
    return parser


def main(argv: list[str] | None = None) -> int:
    arguments = build_parser().parse_args(argv)
    try:
        if arguments.command == "snapshot":
            write_snapshot(arguments.output, REPOSITORY)
            print(arguments.output)
            return 0
        contract = validate_contract(read_json(arguments.contract), REPOSITORY)
        print(
            "Meeting Detail contract verified: "
            f"{len(contract['interactionSignals'])} signals, "
            f"{len(contract['featureOwnership'])} owners, "
            f"{sum(len(owner['tests']) for owner in contract['featureOwnership'])} UI tests."
        )
        return 0
    except ContractError as error:
        print(f"meeting-detail-contract: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
