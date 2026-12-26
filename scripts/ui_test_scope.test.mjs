import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, relative, resolve } from 'node:path';
import test, { after } from 'node:test';
import { fileURLToPath } from 'node:url';

import * as safety from './check-ui-interruption-safety.mjs';
import {
  UI_JOB_BUDGET_SECONDS,
  UI_JOB_CEILING_MINUTES,
  UI_JOB_TEARDOWN_SECONDS,
  UI_TEST_OVERHEAD_SECONDS,
} from './ui_test_catalog.mjs';
import * as uiScope from './ui_test_scope.mjs';
import {
  ALL_TESTS,
  CONSERVATIVE_TESTS,
  FEATURE_TESTS,
  HARNESS_FILES,
  HARNESS_SELF_TESTS,
  PR_TESTS,
  SMOKE_TESTS,
  Selection,
  UITestChange,
  render,
  selectPaths,
  validateCatalog,
  workingTreePaths,
} from './ui_test_scope.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const SCOPE_SCRIPT = join(ROOT, 'scripts', 'ui_test_scope.mjs');
const FIT_SCRIPT = join(ROOT, 'scripts', 'ui_test_fit.mjs');
const QUOTES_LIVE_CAPTIONS = 'PortavozUITests/LibraryUITests/testColdRecordingStartsLiveCaptionsWhenModelBecomesReady';

function setOf(items) {
  return new Set(items);
}

function isSubset(sub, sup) {
  const supSet = sup instanceof Set ? sup : new Set(sup);
  for (const item of sub) {
    if (!supSet.has(item)) return false;
  }
  return true;
}

function assertSetsEqual(actual, expected, message) {
  const a = [...new Set(actual)].sort();
  const b = [...new Set(expected)].sort();
  assert.deepEqual(a, b, message);
}

function smokeSelection() {
  const smokeSet = new Set(SMOKE_TESTS);
  return ALL_TESTS.filter((t) => smokeSet.has(t));
}

function parseKeyValues(text) {
  const out = {};
  for (const line of text.split(/\r?\n/)) {
    if (!line) continue;
    const idx = line.indexOf('=');
    out[line.slice(0, idx)] = line.slice(idx + 1);
  }
  return out;
}

function runGit(cwd, ...args) {
  const res = spawnSync('git', args, { cwd, encoding: 'utf8' });
  assert.equal(res.status, 0, `git ${args.join(' ')} failed: ${res.stderr}`);
  return res.stdout;
}

function withTempDir(prefix, fn) {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function listSwiftRecursive(dir) {
  const out = [];
  function walk(current) {
    for (const entry of readdirSync(current, { withFileTypes: true })) {
      const full = join(current, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (entry.isFile() && entry.name.endsWith('.swift')) out.push(full);
    }
  }
  walk(dir);
  return out.sort();
}

function minimalCatalogRoot(methods, { withOwner = true } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'ui-scope-min-'));
  const testsDir = join(dir, 'Tests', 'PortavozUITests');
  mkdirSync(testsDir, { recursive: true });
  const declarations = methods.map((m) => `    func ${m}() {}`).join('\n');
  writeFileSync(
    join(testsDir, 'InsightsUITests.swift'),
    `final class InsightsUITests: PortavozUITestCase {\n${declarations}\n}\n`,
    'utf8',
  );
  if (withOwner) {
    const ownerDir = join(dir, 'Sources', 'portavoz-app');
    mkdirSync(ownerDir, { recursive: true });
    writeFileSync(join(ownerDir, 'InsightsView.swift'), '// production owner\n', 'utf8');
  }
  return dir;
}

let emptyGitTemplate = null;
let stackedRepoTemplate = null;

function ensureEmptyGitTemplate() {
  if (!emptyGitTemplate) {
    emptyGitTemplate = mkdtempSync(join(tmpdir(), 'ui-scope-git-tpl-'));
    runGit(emptyGitTemplate, 'init', '-q', '-b', 'main');
    runGit(emptyGitTemplate, 'config', 'user.email', 'fixture@example.invalid');
    runGit(emptyGitTemplate, 'config', 'user.name', 'Fixture');
    runGit(emptyGitTemplate, 'config', 'core.hooksPath', '/dev/null');
  }
  return emptyGitTemplate;
}

after(() => {
  if (emptyGitTemplate) rmSync(emptyGitTemplate, { recursive: true, force: true });
  if (stackedRepoTemplate) rmSync(stackedRepoTemplate.dir, { recursive: true, force: true });
});

function withCatalogRevisions(before, after, fn, { commitAfter = true } = {}) {
  return withTempDir('ui-scope-cat-', (dir) => {
    cpSync(ensureEmptyGitTemplate(), dir, { recursive: true });
    const catalogPath = join(dir, uiScope.CATALOG);
    mkdirSync(dirname(catalogPath), { recursive: true });
    writeFileSync(catalogPath, JSON.stringify(before), 'utf8');
    runGit(dir, 'add', '-A');
    runGit(dir, 'commit', '-q', '-m', 'base');
    const base = runGit(dir, 'rev-parse', 'HEAD').trim();
    writeFileSync(catalogPath, JSON.stringify(after), 'utf8');
    if (commitAfter) runGit(dir, 'commit', '-qam', 'copy');
    return fn(dir, base);
  });
}

function englishEntry(value, state = null) {
  const unit = state ? { value, state } : { value };
  return { localizations: { en: { stringUnit: unit } } };
}

function secondsMap(overrides = {}) {
  const map = {};
  for (const t of ALL_TESTS) map[uiScope.runtimeBudgetKey(t)] = 10.0;
  return { ...map, ...overrides };
}

test('meeting page layout selects every journey that opens a meeting', () => {
  const selection = selectPaths(['Sources/portavoz-app/MeetingDetailPageLayout.swift']);
  assert.ok(selection.tests.length < ALL_TESTS.length);
  assert.deepEqual(selection.locales, ['en']);
  for (const journey of [
    'RecordingInputUITests/testAcceptedNotesAndObjectivesSurviveTerminationAndRecovery',
    'SkillsSettingsUITests/testSkillsPaneControlsOffersAndShowsTheConfirmedReceipt',
  ]) {
    assert.ok(selection.tests.includes(`PortavozUITests/${journey}`));
  }
});

test('portable settings files reach both actual transfer journeys', () => {
  const paths = [
    'Sources/ApplicationKit/PortableSettings.swift',
    'Sources/ApplicationKit/PortableSettingsTransfer.swift',
    'Sources/portavoz-app/AppPortableSettingsStore.swift',
    'Sources/portavoz-app/PortableSettingsFile.swift',
    'Sources/portavoz-app/SettingsTransferModel.swift',
    'Sources/portavoz-app/SettingsTransferSection.swift',
  ];
  const expected = setOf(FEATURE_TESTS['settings-transfer']);
  assert.ok(expected.size > 0);
  for (const path of paths) {
    const selection = selectPaths([path]);
    assertSetsEqual(selection.tests, expected, path);
    assert.deepEqual(selection.locales, ['en'], path);
  }
});

test('package changes cannot bypass ui evidence', () => {
  const manifest = selectPaths(['Package.swift']);
  assertSetsEqual(manifest.tests, CONSERVATIVE_TESTS);
  assert.deepEqual(manifest.locales, ['en']);
  assert.equal(manifest.scopeUnknown, true);

  const lock = selectPaths(['Package.resolved']);
  assertSetsEqual(lock.tests, CONSERVATIVE_TESTS);
  assert.deepEqual(lock.locales, ['en']);
  assert.equal(lock.scopeUnknown, true);
  assert.deepEqual(lock.reasons, ['scope-unknown: Package.resolved: changed pins unknown']);
});

test('a known pin selects canaries and its owners without full catalog', () => {
  const selection = selectPaths(['Package.resolved'], { dependencyChanges: new Set(['sparkle']) });
  const expected = new Set([
    ...SMOKE_TESTS,
    ...FEATURE_TESTS['main-shell'],
    ...FEATURE_TESTS['settings-navigation'],
  ]);
  assertSetsEqual(selection.tests, expected);
  assert.equal(selection.scopeUnknown, false);
  assert.equal(selection.deferredToNightly, ALL_TESTS.length - expected.size);
});

test('an unmapped pin is reported and keeps the owners it can name', () => {
  const selection = selectPaths(['Package.resolved'], {
    dependencyChanges: new Set(['sparkle', 'swift-collections']),
  });
  assert.equal(selection.scopeUnknown, true);
  assert.ok(isSubset(CONSERVATIVE_TESTS, selection.tests));
  assert.ok(isSubset(FEATURE_TESTS['settings-navigation'], selection.tests));
  assert.ok(selection.reasons[0].includes('swift-collections'));
});

test('a lock with no moved pin still runs the canaries', () => {
  const selection = selectPaths(['Package.resolved'], { dependencyChanges: new Set() });
  assertSetsEqual(selection.tests, SMOKE_TESTS);
  assert.equal(selection.scopeUnknown, false);
});

test('dependency changes read pins from both revisions', () => {
  withTempDir('ui-scope-pins-', (dir) => {
    const writeLock = (pins) => {
      writeFileSync(
        join(dir, 'Package.resolved'),
        JSON.stringify({
          pins: Object.entries(pins).map(([identity, revision]) => ({
            identity,
            state: { revision },
          })),
        }),
        'utf8',
      );
    };
    runGit(dir, 'init', '-q');
    runGit(dir, 'config', 'user.email', 'ci@example.test');
    runGit(dir, 'config', 'user.name', 'CI');
    writeLock({ kept: '1', moved: '1', removed: '1' });
    runGit(dir, 'add', '.');
    runGit(dir, 'commit', '-qm', 'base');
    writeLock({ kept: '1', moved: '2', added: '1' });
    runGit(dir, 'add', '.');
    runGit(dir, 'commit', '-qm', 'head');

    assertSetsEqual(uiScope.dependencyChanges('HEAD~1', 'HEAD', dir), ['moved', 'removed', 'added']);
    assertSetsEqual(uiScope.dependencyChanges('HEAD~1', null, dir), ['moved', 'removed', 'added']);
    writeFileSync(join(dir, 'Package.resolved'), 'not json', 'utf8');
    assert.equal(uiScope.dependencyChanges('HEAD~1', null, dir), null);
    assert.equal(uiScope.dependencyChanges('no-such-revision', 'HEAD', dir), null);
  });
});

test('package and harness changes keep the conservative set', () => {
  const selection = selectPaths(['Package.swift', 'project.yml']);
  assertSetsEqual(selection.tests, CONSERVATIVE_TESTS);
  assert.deepEqual(selection.locales, ['en']);
});

test('a layout change selects every journey that opens meeting detail', () => {
  const selected = new Set(selectPaths(['Sources/portavoz-app/MeetingDetailPageLayout.swift']).tests);
  const opensDetail = /revealMeetingDetailSection|"detail-|detail-page|detail-transcript|detail-artifacts/;
  const prSet = new Set(PR_TESTS);
  const missed = [];
  const uiDir = join(ROOT, 'Tests/PortavozUITests');
  for (const name of readdirSync(uiDir).filter((n) => n.endsWith('UITests.swift')).sort()) {
    const text = readFileSync(join(uiDir, name), 'utf8');
    const owner = text.match(/class\s+(\w+UITests)\s*:/);
    for (const body of text.split(/(?=\n\s*func\s+test\w+\s*\()/).slice(1)) {
      const method = body.match(/func\s+(test\w+)\s*\(/)[1];
      const selector = uiScope.testId(owner[1], method);
      if (prSet.has(selector) && opensDetail.test(body) && !selected.has(selector)) {
        missed.push(selector);
      }
    }
  }
  assert.deepEqual(missed, []);
});

test('no single path selects the complete catalog', () => {
  const everyKind = [
    'Package.swift', 'Package.resolved', uiScope.CATALOG, 'Makefile', 'project.yml',
    'scripts/ui_test_scope.mjs', 'scripts/ui_test_catalog.mjs', 'docs/evidence/ui-test-runtime-budget.json',
    'Sources/portavoz-app/MeetingDetailPageLayout.swift', 'Sources/portavoz-app/UITestDefaults.swift',
    'Sources/portavoz-app/L10n.swift', 'Resources/Unknown.bin',
    'Tests/PortavozUITests/UITestSupport.swift',
  ];
  for (const path of everyKind) {
    assert.ok(selectPaths([path]).tests.length < ALL_TESTS.length, path);
  }
});

test('a catalog edit runs no ui and a new case runs its class with the canaries', () => {
  for (const path of [
    'scripts/ui_test_catalog.mjs',
    'scripts/ui_test_scope.mjs',
    'docs/evidence/ui-test-runtime-budget.json',
  ]) {
    assert.equal(selectPaths([path]).required, false, path);
  }
  const selection = selectPaths([
    'scripts/ui_test_catalog.mjs',
    'docs/evidence/ui-test-runtime-budget.json',
    'Tests/PortavozUITests/InsightsUITests.swift',
  ]);
  const insights = ALL_TESTS.filter((t) => t.includes('/InsightsUITests/'));
  assertSetsEqual(selection.tests, [...insights, ...SMOKE_TESTS]);
  assert.ok(selection.deferredToNightly > 0);
});

test('unreadable or unknown input is never zero tests', () => {
  for (const selection of [
    selectPaths([uiScope.CATALOG]),
    selectPaths(['Package.resolved']),
    selectPaths(['Resources/Unknown.bin']),
    selectPaths(['Fixtures/Deleted/gone.json']),
  ]) {
    assert.equal(selection.required, true);
    assert.equal(selection.scopeUnknown, true);
    assert.ok(selection.reasons[0].startsWith('scope-unknown: '));
  }
});

test('github output declares scope and what it defers', () => {
  const outputs = parseKeyValues(render(selectPaths(['Package.swift']), 'github'));
  assert.equal(outputs.scope_unknown, 'true');
  assert.equal(outputs.deferred, String(ALL_TESTS.length - CONSERVATIVE_TESTS.length));
  const quiet = parseKeyValues(render(selectPaths(['docs/GAPS.md']), 'github'));
  assert.equal(quiet.scope_unknown, 'false');
  assert.equal(quiet.deferred, '0');
});

test('harness self-test covers every handoff and stays in the catalog', () => {
  assert.ok(isSubset(HARNESS_SELF_TESTS, ALL_TESTS));
  assert.ok(HARNESS_SELF_TESTS.some((t) => !SMOKE_TESTS.includes(t)));
  for (const journey of [
    'UITestStorageUITests/testSharedScratch',
    'AudioImportUITests/',
    'testAskConversationAnswersAndSeeksToExactCitation',
    'testTwentyThousandSegment',
  ]) {
    assert.ok(HARNESS_SELF_TESTS.some((t) => t.includes(journey)), journey);
  }
});

test('validation rejects a dependency owner that does not exist', () => {
  for (const owners of [
    { 'not-a-pin': new Set(['library']) },
    { sparkle: new Set(['not-a-feature']) },
  ]) {
    assert.throws(
      () => validateCatalog(ROOT, {
        runtimeBudgetRequired: false,
        overrides: { DEPENDENCY_FEATURES: owners },
      }),
      /dependency owners that do not exist/,
    );
  }
});

test('empty change set requires no ui runner', () => {
  assert.equal(selectPaths([]).required, false);
});

test('cli does not run unrelated ui', () => {
  for (const path of [
    'Sources/portavoz-cli/CLI.swift',
    'Sources/portavoz-cli/CLIBenchLive.swift',
  ]) {
    assert.equal(selectPaths([path]).required, false, path);
  }
  const selection = selectPaths([
    'Sources/portavoz-cli/CLI.swift',
    'Sources/portavoz-app/LegacyDictationModel.swift',
  ]);
  assertSetsEqual(selection.tests, FEATURE_TESTS.dictation);
  assert.deepEqual(selection.locales, ['en']);

  const unknownFixture = selectPaths(['Fixtures/FutureCorpus/future-app-resource.json']);
  assertSetsEqual(unknownFixture.tests, CONSERVATIVE_TESTS);
  assert.equal(unknownFixture.scopeUnknown, true);
  assert.deepEqual(unknownFixture.locales, ['en']);
});

test('headless live benchmark runs no ui while unknown neighbors keep smoke', () => {
  const benchmark = 'Sources/TranscriptionKit/LiveTranscriptionBench.swift';
  assert.equal(selectPaths([benchmark]).required, false);
  const headless = new Set([
    'Sources/TranscriptionKit/LiveTranscriptionBench.swift',
    'Sources/portavoz-app/BenchMode.swift',
  ]);
  for (const tree of ['Sources', 'Tests/PortavozUITests']) {
    for (const source of listSwiftRecursive(join(ROOT, tree))) {
      const rel = relative(ROOT, source).split('\\').join('/');
      if (headless.has(rel) || rel.startsWith('Sources/portavoz-cli/')) continue;
      assert.ok(!readFileSync(source, 'utf8').includes('LiveTranscriptionBench.'), rel);
    }
  }
  const unknown = selectPaths(['Sources/TranscriptionKit/UnknownLiveOwner.swift']);
  assert.equal(unknown.required, true);
  assert.deepEqual(unknown.tests, smokeSelection());
  assert.deepEqual(unknown.locales, ['en']);
});

test('test_github_summary_is_bounded_without_weakening_selected_evidence', () => {
  const reasons = Array.from(
    { length: 200 },
    (_, index) => `Sources/Feature${index}.swift: ${'mapped-impact '.repeat(80).trim()}`,
  );
  const selection = new Selection(ALL_TESTS, ['en'], reasons);
  const rendered = render(selection, 'github');
  const outputs = parseKeyValues(rendered);

  assert.equal(outputs.required, 'true');
  assert.deepEqual(outputs.tests.split(' '), [...ALL_TESTS]);
  assert.ok(Buffer.byteLength(outputs.summary, 'utf8') <= uiScope.MAX_SUMMARY_BYTES);
  assert.ok(outputs.summary.includes('additional reasons omitted'));
  const fullSummary = reasons.join('; ');
  const digest = createHash('sha256').update(fullSummary, 'utf8').digest('hex');
  assert.ok(outputs.summary.endsWith(`full-summary-sha256=${digest}`));
  const keptSummary = outputs.summary.split('; ... ')[0];
  assert.ok(keptSummary.split('; ').every((reason) => reasons.includes(reason)));
});

test('database launch recovery selects failure and normal shell evidence', () => {
  const recovery = FEATURE_TESTS['launch-recovery'];
  for (const path of [
    'Sources/portavoz-app/AppLaunchModel.swift',
    'Sources/portavoz-app/AppLaunchRecoveryView.swift',
    'Sources/portavoz-app/AppServices.swift',
    'Sources/portavoz-app/PortavozApp.swift',
  ]) {
    const selection = selectPaths([path]);
    assert.ok(isSubset(recovery, selection.tests), path);
    assert.ok(isSubset(FEATURE_TESTS['main-shell'], selection.tests), path);
  }
  const storage = selectPaths(['Sources/StorageKit/MeetingStore+LaunchRecovery.swift']);
  assert.deepEqual(storage.tests, recovery);
});

test('resource benchmark owners select startup canaries', () => {
  for (const path of [
    'Sources/portavoz-app/BenchMode+ResourceRefinePreparation.swift',
    'Sources/portavoz-app/BenchResourceLaunchProbe.swift',
    'Sources/portavoz-app/BenchResourceProcessWatchdog.swift',
  ]) {
    const selection = selectPaths([path]);
    assert.deepEqual(selection.locales, ['en'], path);
    assertSetsEqual(selection.tests, SMOKE_TESTS, path);
    assert.ok(selection.tests.length < ALL_TESTS.length, path);
  }
});

test('production sync stage owners select only the sync settings journey', () => {
  const expected = FEATURE_TESTS['production-sync'];
  for (const path of [
    'Sources/portavoz-app/ProductionSyncQualificationCorpus.swift',
    'Sources/portavoz-app/ProductionSyncQualificationEvidence.swift',
    'Sources/portavoz-app/ProductionSyncQualificationProcess.swift',
    'Sources/portavoz-app/ProductionSyncQualificationRunner.swift',
  ]) {
    const selection = selectPaths([path]);
    assert.deepEqual(selection.locales, ['en'], path);
    assert.deepEqual(selection.tests, expected, path);
    assert.equal(selection.tests.length, 1, path);
    assert.ok(selection.tests.length < ALL_TESTS.length, path);
  }
});

test('ios readiness sources select only their owned canaries', () => {
  const expectedFeatures = {
    'Sources/ModelStoreKit/ModelStore.swift': ['settings-intelligence'],
    'Sources/StorageKit/MeetingStore.swift': ['launch-recovery', 'library'],
    'Sources/DiarizationKit/VoiceprintStore.swift': ['meeting-health', 'meeting-naming', 'onboarding', 'settings-voice'],
    'Sources/IntelligenceKit/BriefSynthesizer.swift': ['meeting-brief'],
    'Sources/IntelligenceKit/ChapterTitler.swift': ['meeting-naming'],
    'Sources/IntelligenceKit/MeetingTypeDetector.swift': ['meeting-naming'],
    'Sources/IntelligenceKit/ObjectiveCheck.swift': ['live-assist'],
    'Sources/IntelligenceKit/TitleSuggester.swift': ['meeting-naming'],
    'Sources/PortavozCore/CommitmentReplicaMerge.swift': ['meeting-commitments', 'production-sync'],
    'Sources/PortavozCore/DeferredMacWork.swift': ['background-work'],
    'Sources/IntegrationsKit/CloudKitMeetingSyncPlatform.swift': ['production-sync'],
  };
  for (const [path, features] of Object.entries(expectedFeatures)) {
    const expectedSet = uiScope.featureTests(features);
    const expected = ALL_TESTS.filter((t) => expectedSet.has(t));
    const selection = selectPaths([path]);
    assert.deepEqual(selection.tests, expected, path);
    assert.deepEqual(selection.locales, ['en'], path);
    assert.ok(selection.tests.length < ALL_TESTS.length, path);
  }
});

test('docs governance and local tooling do not spend a ui runner', () => {
  const selection = selectPaths([
    'README.md',
    'docs/ARCHITECTURE.md',
    '.github/dependabot.yml',
    '.design-sync/config.json',
    'scripts/ui_test_scope.test.mjs',
  ]);
  assert.equal(selection.required, false);
});

test('audio view selects only audio detail evidence', () => {
  const allowedClasses = new Set(['MeetingDetailUITests', 'MeetingAudioTrimUITests', 'MeetingPlaybackUITests']);
  for (const path of [
    'Sources/portavoz-app/MeetingPlayerBar.swift',
    'Sources/portavoz-app/MeetingDetailPlayerSection.swift',
  ]) {
    const selection = selectPaths([path]);
    assert.deepEqual(selection.locales, ['en'], path);
    assert.deepEqual(selection.tests, FEATURE_TESTS['meeting-audio'], path);
    assert.ok(selection.tests.every((t) => allowedClasses.has(t.split('/')[1])), path);
    assert.ok(
      selection.tests.includes('PortavozUITests/MeetingAudioTrimUITests/testSilentTailRequiresConfirmationAndCutsOnlyAfterConfirmation'),
      path,
    );
  }
});

test('audio import sources reach the queue instead of playback settings', () => {
  const expected = new Set([...FEATURE_TESTS['audio-imports'], ...FEATURE_TESTS.library]);
  const paths = listSwiftRecursive(join(ROOT, 'Sources'))
    .map((p) => relative(ROOT, p).split('\\').join('/'))
    .filter((p) => /AudioImport[^/]*\.swift$/.test(p));
  assert.ok(paths.length > 0);
  for (const path of paths) {
    const selection = selectPaths([path]);
    assertSetsEqual(selection.tests, expected, path);
    assert.deepEqual(selection.locales, ['en'], path);
    assert.equal(selection.interruptionControls, false, path);
  }
});

test('interruption controls follow only their behavior files', () => {
  const controlSources = [
    'Tests/PortavozUITests/PortavozUITestCase.swift',
    'Tests/PortavozUITests/UITestStorageSupport.swift',
    'Tests/PortavozUITests/UITestWaitSupport.swift',
    'Tests/PortavozUITests/UITestKeyboardSupport.swift',
    'Tests/Support/UITestScratch.swift',
    'Tests/Support/UITestActionGeometry.swift',
    'packaging/portavoz-uitests.entitlements',
    'scripts/check-ui-interruption-safety.mjs',
    'scripts/ui_test_execution.mjs',
    'Tests/UIInterruptionFixtures/project.yml',
    'Tests/UIInterruptionFixtures/Tests/InterruptionSafetyTests.swift',
    'Tests/UIInterruptionFixtures/Fixture.swift',
  ];
  for (const path of controlSources) {
    const selection = selectPaths([path]);
    assert.equal(selection.interruptionControls, true, path);
    assert.equal(selection.required, true, path);
    assert.deepEqual(selection.locales, ['en'], path);
    assert.ok(render(selection, 'github').includes('interruption_controls=true'), path);
    assert.ok(render(selection, 'shell').includes('UI_TEST_INTERRUPTION_REQUIRED=true'), path);
  }
  assert.equal(selectPaths([]).interruptionControls, false);
  assert.equal(selectPaths(['Sources/portavoz-app/UnrelatedPanel.swift']).interruptionControls, false);
  for (const path of [
    'scripts/ui_test_scope.mjs',
    'scripts/ui_test_runtime.mjs',
    'Tests/PortavozUITests/UITestSupport.swift',
    'Resources/Localization/Portavoz/Localizable.xcstrings',
    'docs/evidence/ui-test-runtime-budget.json',
    'Makefile',
    '.github/workflows/ci.yml',
  ]) {
    const selection = selectPaths([path]);
    assert.equal(selection.interruptionControls, false, path);
    assert.ok(render(selection, 'github').includes('interruption_controls=false'), path);
  }
  const combined = selectPaths([
    'Resources/Localization/Portavoz/Localizable.xcstrings',
    'Tests/PortavozUITests/UITestKeyboardSupport.swift',
  ]);
  assert.equal(combined.interruptionControls, true);
});

test('detail secondary sections select only owned journeys', () => {
  const expected = {
    'Sources/portavoz-app/MeetingMarginNotesView.swift': ['meeting-commitments', 'meeting-evidence', 'meeting-naming'],
    'Sources/portavoz-app/MeetingDetailPeopleSection.swift': ['meeting-commitments', 'meeting-naming'],
    'Sources/portavoz-app/MeetingDetailActionSection.swift': ['meeting-export', 'meeting-processing', 'meeting-recap'],
    'Sources/portavoz-app/MeetingDetailRailSection.swift': [
      'meeting-commitments', 'meeting-correction', 'meeting-evidence', 'meeting-health', 'meeting-processing',
    ],
    'Sources/portavoz-app/MeetingDetailFlowState.swift': [
      'meeting-correction', 'meeting-export', 'meeting-naming', 'meeting-processing', 'meeting-recap', 'meeting-summary',
    ],
  };
  for (const [path, features] of Object.entries(expected)) {
    const selection = selectPaths([path]);
    assert.deepEqual(selection.locales, ['en'], path);
    assertSetsEqual(selection.tests, uiScope.featureTests(features), path);
  }
});

test('detail composition files select only their owned journeys', () => {
  const expected = {
    'Sources/portavoz-app/MeetingDetailCoordinator+Identity.swift': ['meeting-naming'],
    'Sources/portavoz-app/MeetingDetailCoordinator+Documents.swift': [
      'meeting-correction', 'meeting-evidence', 'meeting-export', 'meeting-processing', 'meeting-recap', 'meeting-summary',
    ],
    'Sources/portavoz-app/MeetingDetailCoordinator+Commitments.swift': ['meeting-commitments'],
    'Sources/portavoz-app/MeetingDetailCoordinator.swift': [
      'meeting-audio', 'meeting-correction', 'meeting-evidence', 'meeting-processing',
    ],
    'Sources/portavoz-app/MeetingDetailFlowHost.swift': [
      'meeting-correction', 'meeting-export', 'meeting-health', 'meeting-naming', 'meeting-processing', 'meeting-recap', 'meeting-summary',
    ],
    'Sources/portavoz-app/MeetingDetailNotesSection.swift': ['meeting-commitments', 'meeting-summary'],
    'Sources/portavoz-app/MeetingDetailRefineReviewSheet.swift': ['meeting-processing'],
    'Sources/portavoz-app/MeetingCommitmentInboxSection.swift': ['meeting-commitments'],
    'Sources/portavoz-app/MeetingDetailPlaybackNavigation.swift': ['meeting-audio', 'meeting-evidence', 'meeting-performance'],
  };
  for (const [path, features] of Object.entries(expected)) {
    const selection = selectPaths([path]);
    assert.deepEqual(selection.locales, ['en'], path);
    assertSetsEqual(selection.tests, uiScope.featureTests(features), path);
  }
});

test('localization selects journeys quoting changed english copy', () => {
  const catalog = uiScope.CATALOG;
  const unknown = selectPaths([catalog]);
  assertSetsEqual(unknown.tests, CONSERVATIVE_TESTS);
  assert.equal(unknown.scopeUnknown, true);
  const quoted = selectPaths([catalog], {
    catalogChanges: new Set(['Live captions are available now.']),
    root: ROOT,
  });
  assertSetsEqual(quoted.tests, [...SMOKE_TESTS, QUOTES_LIVE_CAPTIONS]);
  const formatted = selectPaths([catalog], {
    catalogChanges: new Set(['Apple summaries are unavailable: %@. Choose Ollama or Built-in (MLX).']),
    root: ROOT,
  });
  assert.ok(isSubset(SMOKE_TESTS, formatted.tests));
  const spanishOnly = selectPaths([catalog], { catalogChanges: new Set(), root: ROOT });
  assert.equal(spanishOnly.required, false);
});

test('catalog changes compare english keys between revisions', () => {
  withCatalogRevisions(
    { strings: { Keep: {}, 'Old copy': {} } },
    { strings: { Keep: { localizations: { es: {} } }, 'New copy': {} } },
    (dir, base) => {
      assertSetsEqual(uiScope.catalogChanges(base, 'HEAD', dir), ['Old copy', 'New copy']);
      assertSetsEqual(uiScope.catalogChanges(base, null, dir), ['Old copy', 'New copy']);
      assert.equal(uiScope.catalogChanges('0'.repeat(40), 'HEAD', dir), null);
    },
  );
});

test('catalog changes track stable-key english overrides', () => {
  const key = 'Live captions are available now.';
  const oldVal = 'Captions were ready to read.';
  const newVal = 'Captions are ready to read.';
  const cases = [
    [{}, englishEntry(newVal), [key, newVal]],
    [englishEntry(oldVal), englishEntry(newVal), [key, oldVal, newVal]],
    [englishEntry(oldVal), {}, [key, oldVal]],
    [englishEntry(oldVal), englishEntry(''), [key, oldVal]],
    [{}, englishEntry(''), [key]],
  ];
  for (const [before, after, expected] of cases) {
    withCatalogRevisions({ strings: { [key]: before } }, { strings: { [key]: after } }, (dir, base) => {
      for (const head of ['HEAD', null]) {
        const changed = uiScope.catalogChanges(base, head, dir);
        assertSetsEqual(changed, expected);
        const selected = selectPaths([uiScope.CATALOG], { catalogChanges: changed, root: ROOT });
        assert.ok(isSubset(SMOKE_TESTS, selected.tests));
        assert.ok(selected.tests.includes(QUOTES_LIVE_CAPTIONS));
        assertSetsEqual(selected.tests, [...SMOKE_TESTS, QUOTES_LIVE_CAPTIONS]);
      }
    });
  }
});

test('uncommitted catalog edit counts in working tree mode', () => {
  const key = 'Live captions are available now.';
  withCatalogRevisions(
    { strings: { [key]: {} } },
    { strings: { [key]: englishEntry('Captions are ready.') } },
    (dir, base) => {
      assertSetsEqual(uiScope.catalogChanges(base, null, dir), [key, 'Captions are ready.']);
      assertSetsEqual(uiScope.catalogChanges(base, 'HEAD', dir), []);
    },
    { commitAfter: false },
  );
});

test('catalog override changes select old and new quoted values', () => {
  const key = 'stable-caption-key';
  const oldVal = 'Old "caption" override text.';
  const newVal = 'New caption override text.';
  withCatalogRevisions(
    { strings: { [key]: englishEntry(oldVal) } },
    { strings: { [key]: englishEntry(newVal) } },
    (dir, base) => {
      const testsDir = join(dir, 'Tests/PortavozUITests');
      mkdirSync(testsDir, { recursive: true });
      for (const [name, value] of [['LibraryUITests', oldVal], ['InsightsUITests', newVal]]) {
        const literal = value.replace(/"/g, '\\"');
        writeFileSync(join(testsDir, `${name}.swift`), `let label = "${literal}"\n`, 'utf8');
      }
      for (const head of ['HEAD', null]) {
        const changed = uiScope.catalogChanges(base, head, dir);
        assertSetsEqual(changed, [key, oldVal, newVal]);
        const selected = selectPaths([uiScope.CATALOG], { catalogChanges: changed, root: dir });
        for (const name of ['LibraryUITests', 'InsightsUITests']) {
          const expected = PR_TESTS.filter((t) => t.includes(`/${name}/`));
          assert.ok(expected.length > 0);
          assert.ok(isSubset(expected, selected.tests));
        }
      }
    },
  );
});

test('catalog changes include overrides for added and removed keys', () => {
  withCatalogRevisions(
    { strings: { 'old-key': englishEntry('Old English override.') } },
    { strings: { 'new-key': englishEntry('New English override.') } },
    (dir, base) => {
      for (const head of ['HEAD', null]) {
        assertSetsEqual(uiScope.catalogChanges(base, head, dir), [
          'old-key', 'new-key', 'Old English override.', 'New English override.',
        ]);
      }
    },
  );
});

test('catalog changes ignore spanish-only and compiled no-ops', () => {
  const key = 'Live captions are available now.';
  const entries = [
    { localizations: { es: { stringUnit: { value: 'Los subtítulos están disponibles.' } } } },
    { localizations: { en: {} } },
    { localizations: { en: { stringUnit: {} } } },
    { localizations: { en: { stringUnit: { value: null } } } },
    englishEntry(key, 'translated'),
    englishEntry(key, 'needs_review'),
  ];
  for (const entry of entries) {
    withCatalogRevisions({ strings: { [key]: {} } }, { strings: { [key]: entry } }, (dir, base) => {
      for (const head of ['HEAD', null]) {
        const changed = uiScope.catalogChanges(base, head, dir);
        assertSetsEqual(changed, []);
        assert.equal(selectPaths([uiScope.CATALOG], { catalogChanges: changed, root: ROOT }).required, false);
      }
    });
  }
});

test('plural substitution and unshipped english changes select everything', () => {
  const key = '%lld meetings';
  const plural = { plural: { one: { stringUnit: { value: '%lld meeting' } } } };
  const substitution = { n: { formatSpecifier: 'lld', variations: plural } };
  for (const after of [
    { localizations: { en: { variations: plural } } },
    { localizations: { en: { stringUnit: { value: '%#@n@ left' }, substitutions: substitution } } },
    englishEntry(key, 'new'),
  ]) {
    withCatalogRevisions({ strings: { [key]: {} } }, { strings: { [key]: after } }, (dir, base) => {
      const changed = uiScope.catalogChanges(base, 'HEAD', dir);
      assert.equal(changed, null);
      assert.equal(selectPaths([uiScope.CATALOG], { catalogChanges: changed, root: ROOT }).scopeUnknown, true);
    });
  }
  withCatalogRevisions(
    { strings: { [key]: { localizations: { en: { variations: plural } } } } },
    { strings: { [key]: { localizations: { en: { variations: plural }, es: {} } } } },
    (dir, base) => {
      assertSetsEqual(uiScope.catalogChanges(base, 'HEAD', dir), []);
    },
  );
});

test('catalog english rejects malformed data', () => {
  for (const invalid of [
    [], {}, { strings: [] }, { strings: { Keep: null } },
    { strings: { Keep: { localizations: [] } } },
    { strings: { Keep: { localizations: { en: null } } } },
    { strings: { Keep: { localizations: { en: { stringUnit: [] } } } } },
    { strings: { Keep: { localizations: { en: { stringUnit: { value: 42 } } } } } },
  ]) {
    assert.throws(() => uiScope.catalogEnglish(JSON.stringify(invalid)), RangeError);
  }
  withCatalogRevisions({ strings: { Keep: {} } }, { strings: [] }, (dir, base) => {
    for (const head of ['HEAD', null]) {
      const changed = uiScope.catalogChanges(base, head, dir);
      assert.equal(changed, null);
      assert.equal(selectPaths([uiScope.CATALOG], { catalogChanges: changed, root: ROOT }).scopeUnknown, true);
    }
  });
});

test('no path combination selects spanish', () => {
  const selection = selectPaths([
    'Resources/Localization/Portavoz/Localizable.xcstrings',
    'Tests/PortavozUITests/UITestSupport.swift',
    'Sources/portavoz-app/UITestDefaults.swift',
    'Sources/portavoz-app/PortavozAppIntents.swift',
    'Fixtures/ApuntadorWeb/public-local-v1.json',
    ...[...uiScope.APUNTADOR_LEAK_EVIDENCE_FILES].sort(),
  ]);
  assert.equal(selection.required, true);
  assert.deepEqual(selection.locales, ['en']);
  assert.deepEqual(uiScope.SELECTION_LOCALES, ['en']);
});

test('all selects every test in english only', () => {
  for (const [outputFormat, expectedLines] of [
    ['github', ['interruption_controls=true']],
    ['shell', ['export UI_TEST_LOCALES=en']],
    ['human', ['Locales: en', `UI tests: ${ALL_TESTS.length}/${ALL_TESTS.length}`]],
  ]) {
    const out = [];
    const status = uiScope.main(['--all', '--format', outputFormat], {
      writeStdout: (text) => out.push(text),
      writeStderr: () => {},
    });
    assert.equal(status, 0);
    const lines = new Set(out.join('\n').split('\n'));
    for (const line of expectedLines) {
      assert.ok(lines.has(line), `${outputFormat}: missing ${line}`);
    }
  }
  assert.ok(uiScope.helpText().includes('Select every UI test in English'));
});

test('feature handshake support selects only ask and skills', () => {
  const expected = new Set([...FEATURE_TESTS.ask, ...FEATURE_TESTS['settings-skills']]);
  for (const path of [
    'Sources/portavoz-app/UITestFeatureHandshake.swift',
    'Tests/PortavozUITests/FeatureUITestHandshakeSupport.swift',
  ]) {
    const selection = selectPaths([path]);
    assertSetsEqual(selection.tests, expected, path);
    assert.deepEqual(selection.locales, ['en'], path);
    assert.ok(selection.tests.length < ALL_TESTS.length, path);
  }
});

test('every attempt selects from history and no earlier run narrows it', () => {
  const workflow = readFileSync(join(ROOT, '.github/workflows/ci.yml'), 'utf8');
  assert.ok(!workflow.includes('PREVIOUS_HEAD_SHA'));
  assert.ok(!workflow.includes('github.event.before'));
  assert.ok(!workflow.includes('ui-verification-'));
  assert.ok(!workflow.includes('github.run_attempt == 1'));
  assert.ok(workflow.includes('--pull-request-base "$BASE_SHA" --head "$HEAD_SHA"'));
  assert.ok(workflow.includes('node scripts/ui_test_scope.mjs --all --format github'));
  assert.throws(() => statSync(join(ROOT, 'scripts/ui_test_verified_base.py')));
  assert.throws(() => statSync(join(ROOT, 'scripts/ui_test_verification_anchor.py')));
});

test('hosted ui builds once, runs locale lanes, and gates after artifacts', () => {
  const workflow = readFileSync(join(ROOT, '.github/workflows/ci.yml'), 'utf8');
  assert.equal(workflow.split('run: make test-ui-host-products').length - 1, 1);
  assert.equal(workflow.split('run: make test-ui-run').length - 1, 1);
  assert.equal(workflow.split('continue-on-error: true').length - 1, 1);
  assert.equal(workflow.split('UI_TEST_ENFORCE_RUNTIME_BUDGET: "false"').length - 1, 1);
  assert.ok(!workflow.includes('matrix'));
  assert.ok(workflow.includes('UI_TEST_LOCALES: en'));
  assert.ok(workflow.includes('UI_TEST_PRODUCTS_PATH='));
  assert.ok(workflow.includes('--english-outcome "$outcome"'));
  assert.ok(!workflow.includes('--spanish-outcome'));
  assert.ok(workflow.includes("&& 'tart-macos-26' || 'macos-26'"));
  assert.ok(workflow.includes('github.event.pull_request.head.repo.full_name == github.repository'));
  assert.ok(workflow.includes('Xcode_26.6.app/Contents/Developer'));
  for (const job of ['interruption', 'ui-tests']) {
    const match = workflow.match(new RegExp(`^  ${job}:\\n([\\s\\S]*?)(?=\\n  [a-z][a-z-]+:\\n|(?![\\s\\S]))`, 'm'));
    assert.ok(match, job);
    assert.equal(match[1].split('scripts/install-ci-xcodegen.sh').length - 1, 1, job);
  }
  assert.ok(!workflow.includes('brew install xcodegen'));
  assert.ok(workflow.indexOf('Preserve UI evidence') < workflow.indexOf('Classify functional evidence and hosted runtime drift'));
  assert.ok(!workflow.includes('run: make test-ui-scoped'));
});

test('ui scope does not duplicate repository tooling suites', () => {
  const workflow = readFileSync(join(ROOT, '.github/workflows/ci.yml'), 'utf8');
  assert.equal(workflow.split('scripts/ui_test_scope.mjs --validate-catalog').length - 1, 1);
  const lanes = workflow.split('\n  scope:\n')[1];
  assert.ok(!lanes.includes('python3 -m unittest Tests.Tooling'));
});

test('feature-specific source mappings remain tight and deterministic', () => {
  const exactCases = [
    [FEATURE_TESTS['settings-intelligence'], [
      'Sources/ApplicationKit/SemanticSearchAssetPreparation.swift',
      'Sources/portavoz-app/SemanticSearchPreparationModel.swift',
      'Sources/portavoz-app/MLXModelRow.swift',
      'Sources/portavoz-app/MLXModelLibrary.swift',
      'Sources/portavoz-app/AppServices+MLXModelLibrary.swift',
    ]],
    [FEATURE_TESTS.ask, [
      'Sources/ApplicationKit/LoadDecisionRelationships.swift',
      'Sources/StorageKit/MeetingStore+DecisionRelationshipQuery.swift',
      'Sources/ApplicationKit/AskNotes.swift',
      'Sources/ApplicationKit/LocalAskNoteRetrieval.swift',
      'Sources/StorageKit/Schema+ContextItemSearch.swift',
      'Sources/StorageKit/MeetingStore+NoteSearch.swift',
      'Sources/ApplicationKit/LoadConfirmedTopicCatalog.swift',
      'Sources/StorageKit/MeetingStore+ConfirmedTopicCatalog.swift',
      'Sources/ApplicationKit/LoadTopicFirstDiscussion.swift',
      'Sources/StorageKit/MeetingStore+TopicFirstDiscussionQuery.swift',
      'Sources/ApplicationKit/LoadCommitmentBlockers.swift',
    ]],
    [FEATURE_TESTS['recording-recovery'], [
      'Sources/IntelligenceKit/ProactiveMeetingAssist.swift',
      'Sources/portavoz-app/RecordingProactiveAssistModel.swift',
    ]],
    [FEATURE_TESTS['live-assist'], [
      'Sources/IntelligenceKit/Companion.swift',
      'Sources/IntelligenceKit/CompanionGenerationProvenance.swift',
      'Sources/IntelligenceKit/LiveQuestionDetector.swift',
      'Sources/IntelligenceKit/ProviderNeutralCompanion.swift',
      'Sources/IntelligenceKit/TurnEndpointPolicy.swift',
      'Sources/portavoz-app/CompanionSettingsSection.swift',
      'Sources/portavoz-app/LiveAssistValidationContract.swift',
      'Sources/portavoz-app/LiveAssistValidationFaultRunner.swift',
      'Sources/portavoz-app/LiveAssistValidationRunner.swift',
      'Fixtures/LiveAssistValidation/public-bilingual-v1.json',
      'docs/evidence/live-assist-validation-budget.json',
    ]],
    [FEATURE_TESTS['meeting-performance'], [
      'Sources/portavoz-app/MeetingDetailPerformanceTrace.swift',
      'Sources/portavoz-app/AppServices+ScaleBenchmark.swift',
    ]],
    [FEATURE_TESTS['meeting-correction'], [
      'Sources/ApplicationKit/ComposeTranscript.swift',
      'Sources/PortavozCore/TranscriptCorrection.swift',
      'Sources/PortavozCore/TranscriptCorrectionRevision.swift',
      'Sources/ApplicationKit/MeetingTranscriptGenerationMaterial.swift',
      'Sources/StorageKit/MeetingStore+TranscriptCorrections.swift',
      'Sources/StorageKit/MeetingStore+TranscriptProjection.swift',
      'Sources/StorageKit/Schema+TranscriptCorrection.swift',
      'Sources/StorageKit/TranscriptCorrectionRecords.swift',
    ]],
    [FEATURE_TESTS['meeting-commitments'], [
      'Sources/ApplicationKit/ManageMeetingCommitmentInbox.swift',
      'Sources/ApplicationKit/MeetingCommitmentInbox.swift',
    ]],
    [FEATURE_TESTS['commitment-radar'], [
      'Sources/PortavozCore/CommitmentRadar.swift',
      'Sources/ApplicationKit/LoadCommitmentRadar.swift',
      'Sources/ApplicationKit/ManageCommitmentRadar.swift',
      'Sources/StorageKit/MeetingStore+CommitmentRadar.swift',
      'Sources/portavoz-app/AppServices+CommitmentRadar.swift',
      'Sources/portavoz-app/CommitmentRadarModel.swift',
      'Sources/portavoz-app/CommitmentRadarView.swift',
      'Sources/portavoz-app/CommitmentRadarView+ReminderDraft.swift',
      'Sources/portavoz-app/ReminderDraftModel.swift',
      'Sources/portavoz-app/ReminderDraftSheet.swift',
      'Sources/portavoz-app/AppReminderDraftEventKitAdapter.swift',
      'Sources/portavoz-app/AppServices+ReminderDraft.swift',
      'Sources/PortavozCore/CommitmentReviewQueue.swift',
      'Sources/ApplicationKit/CommitmentReviewVoices.swift',
      'Sources/portavoz-app/CommitmentReviewQueueView.swift',
      'Sources/portavoz-app/CommitmentReviewPresentation.swift',
      'Sources/portavoz-app/CommitmentDueBoard.swift',
      'Sources/portavoz-app/CommitmentDueBoardView.swift',
      'Sources/portavoz-app/CommitmentRadarAppEntityFocusBanner.swift',
    ]],
    [FEATURE_TESTS['background-work'], [
      'Sources/portavoz-app/BackgroundWorkCenterModel.swift',
      'Sources/portavoz-app/BackgroundWorkCenterView.swift',
      'Sources/portavoz-app/PostCaptureProcessingCoordinator.swift',
      'Sources/portavoz-app/RecordingRecoveryCoordinator.swift',
      'Sources/portavoz-app/SemanticCorpusIndexingSupervisor.swift',
      'Sources/portavoz-app/SpotlightIndexer.swift',
      'Sources/ApplicationKit/ProcessSemanticCorpusMaintenance.swift',
      'Sources/ApplicationKit/ProcessMeetingMemoryGraphMaintenance.swift',
      'Sources/ApplicationKit/RecoverInterruptedMeetings.swift',
    ]],
    [FEATURE_TESTS['settings-standing-skills'], [
      'Sources/PortavozCore/StandingSkillRule.swift',
      'Sources/ApplicationKit/StandingSkillAutomationCenter.swift',
      'Sources/ApplicationKit/StandingPreMeetingBriefs.swift',
      'Sources/StorageKit/MeetingStore+StandingSkillHistory.swift',
      'Sources/portavoz-app/AppServices+StandingSkills.swift',
      'Sources/portavoz-app/StandingPreMeetingBriefSupervisor.swift',
      'Sources/portavoz-app/StandingSkillRulesSection.swift',
    ]],
    [FEATURE_TESTS['recording-interview'], [
      'Sources/ApplicationKit/AssistInterviewQuestion.swift',
      'Sources/portavoz-app/RecordingInterviewAssistModel.swift',
      'Sources/portavoz-app/RecordingInterviewAssistView.swift',
    ]],
    [FEATURE_TESTS['automation-entry'], ['Sources/portavoz-app/PortavozAppIntents.swift']],
    [FEATURE_TESTS['settings-transfer'], ['Sources/portavoz-app/AppServices+SettingsTransfer.swift']],
    [FEATURE_TESTS['settings-data'], [
      'Sources/portavoz-app/SettingsRecordingsSection.swift',
      'Sources/portavoz-app/AudioStorageSettingsModel.swift',
      'Sources/portavoz-app/AppServices+AudioStorage.swift',
    ]],
    [FEATURE_TESTS['menu-bar-brief'], ['Sources/portavoz-app/MenuBarView.swift']],
    [['PortavozUITests/MeetingDetailUITests/testExportMenuOffersSubtitleFormats'], [
      'Sources/IntegrationsKit/SubtitleExport.swift',
    ]],
  ];

  for (const [expected, paths] of exactCases) {
    for (const path of paths) {
      const selection = selectPaths([path]);
      assert.deepEqual(selection.tests, expected, path);
      assert.deepEqual(selection.locales, ['en'], path);
      assert.ok(selection.tests.length < ALL_TESTS.length, path);
    }
  }
});

test('multi-feature source owners keep exact combined scopes', () => {
  assert.ok(
    selectPaths(['Sources/AudioCaptureKit/RecordingSession.swift']).tests
      .includes('PortavozUITests/LibraryUITests/testRecordingWarnsWhenRemoteAudioCallbacksStop'),
  );
  for (const path of ['Sources/ApplicationKit/StartRecording.swift', 'Sources/ApplicationKit/StopRecording.swift']) {
    assert.deepEqual(
      selectPaths([path]).tests,
      [...new Set([...FEATURE_TESTS.library, ...FEATURE_TESTS['recording-recovery']])],
      path,
    );
  }
  const ordered = (features) => {
    const set = uiScope.featureTests(features);
    return ALL_TESTS.filter((t) => set.has(t));
  };
  assert.deepEqual(
    selectPaths(['Sources/TranscriptionKit/MicBleedFilter.swift']).tests,
    ordered(['recording-recovery', 'meeting-processing']),
  );
  assert.deepEqual(
    selectPaths(['Sources/ApplicationKit/BilingualSearchQueryExpander.swift']).tests,
    ordered(['library', 'meeting-brief', 'ask']),
  );
  for (const path of [
    'Sources/ApplicationKit/NumberedCitationAnswer.swift',
    'Sources/IntelligenceKit/RAGTextAnswering.swift',
    'Sources/IntelligenceKit/RAGAnswerer.swift',
  ]) {
    assert.deepEqual(selectPaths([path]).tests, ordered(['ask', 'recording-interview']), path);
  }
  const summaryStorage = selectPaths(['Sources/StorageKit/MeetingStore+Summaries.swift']);
  assert.ok(isSubset(FEATURE_TESTS['meeting-processing'], summaryStorage.tests));
  assert.ok(isSubset(FEATURE_TESTS.ask, summaryStorage.tests));
  assert.ok(summaryStorage.tests.length < ALL_TESTS.length);

  for (const path of [
    'Sources/ApplicationKit/RegenerateCompanionCards.swift',
    'Sources/StorageKit/MeetingStore+Companion.swift',
    'Sources/portavoz-app/AppServices+CompanionRegeneration.swift',
    'Sources/portavoz-app/CompanionRefresh.swift',
    'Sources/portavoz-app/MeetingDetailCoordinator.swift',
    'Sources/portavoz-app/MeetingDetailFlowState.swift',
  ]) {
    const sel = selectPaths([path]);
    assert.ok(
      sel.tests.includes('PortavozUITests/MeetingDetailUITests/testExplicitApuntadorRefreshUsesCorrectedTranscript'),
      path,
    );
    assert.ok(sel.tests.length < ALL_TESTS.length, path);
  }

  assert.deepEqual(
    selectPaths(['Sources/portavoz-app/TranscriptSegmentsView.swift']).tests,
    ordered(['meeting-audio', 'meeting-correction', 'meeting-evidence', 'meeting-performance']),
  );
  assertSetsEqual(
    selectPaths(['Sources/portavoz-app/MeetingDetailScene.swift']).tests,
    [...FEATURE_TESTS['meeting-processing'], ...FEATURE_TESTS['meeting-chrome']],
  );
  assertSetsEqual(
    selectPaths(['Sources/portavoz-app/MeetingDetailPresentation.swift']).tests,
    FEATURE_TESTS['meeting-processing'],
  );
  assertSetsEqual(
    selectPaths(['Sources/portavoz-app/MeetingMergeViews.swift']).tests,
    FEATURE_TESTS['meeting-chrome'],
  );

  const detailSections = {
    'Sources/portavoz-app/MeetingDetailHeaderSection.swift': ['meeting-export', 'meeting-naming', 'meeting-processing'],
    'Sources/portavoz-app/MeetingGeneratedDocumentSection.swift': ['meeting-correction', 'meeting-evidence', 'meeting-summary'],
    'Sources/portavoz-app/MeetingDetailTrustSection.swift': ['meeting-health', 'meeting-processing', 'meeting-skills'],
    'Sources/portavoz-app/MeetingTranscriptSection.swift': ['meeting-audio', 'meeting-correction', 'meeting-evidence', 'meeting-health', 'meeting-performance'],
    'Sources/ApplicationKit/MeetingGeneratedDocumentPresentation.swift': ['meeting-evidence', 'meeting-summary'],
    'Sources/ApplicationKit/MeetingTranscriptContent.swift': ['meeting-audio', 'meeting-evidence', 'meeting-health', 'meeting-performance'],
  };
  for (const [path, features] of Object.entries(detailSections)) {
    assert.deepEqual(selectPaths([path]).tests, ordered(features), path);
  }
  assert.deepEqual(selectPaths(['Sources/StorageKit/ComposeTranscriptStore.swift']).tests, smokeSelection());

  assertSetsEqual(
    selectPaths(['Sources/portavoz-app/ContentView.swift']).tests,
    [
      ...FEATURE_TESTS['main-shell'],
      ...FEATURE_TESTS['background-work'],
      ...FEATURE_TESTS.dictation,
      ...FEATURE_TESTS['meeting-chrome'],
      ...FEATURE_TESTS['window-navigation'],
    ],
  );
  assertSetsEqual(
    selectPaths(['Sources/portavoz-app/MicrophoneInputSelection.swift']).tests,
    [...FEATURE_TESTS['recording-recovery'], ...FEATURE_TESTS['settings-audio']],
  );
  assertSetsEqual(
    selectPaths(['Sources/portavoz-app/VoiceStrip.swift']).tests,
    [...FEATURE_TESTS.home, ...FEATURE_TESTS.library],
  );

  for (const path of [
    'Sources/PortavozCore/SkillExecutionPolicy.swift',
    'Sources/ApplicationKit/SkillsControlCenter.swift',
    'Sources/StorageKit/MeetingStore+SkillControl.swift',
    'Sources/portavoz-app/AppServices+MeetingSkills.swift',
    'Sources/portavoz-app/SkillActivitySection.swift',
    'Sources/portavoz-app/SkillsSettingsSection.swift',
  ]) {
    assert.deepEqual(
      selectPaths([path]).tests,
      ordered(['commitment-radar', 'meeting-skills', 'menu-bar-brief', 'settings-skills']),
      path,
    );
  }

  for (const path of [
    'Sources/ApplicationKit/LoadAutomationEntities.swift',
    'Sources/StorageKit/MeetingStore+AutomationEntities.swift',
    'Sources/portavoz-app/AppServices+AutomationEntities.swift',
    'Sources/portavoz-app/AppServices+AutomationEntityUITestFixture.swift',
  ]) {
    assert.deepEqual(selectPaths([path]).tests, ordered(['automation-entry', 'commitment-radar']), path);
  }

  assert.deepEqual(
    selectPaths(['Sources/portavoz-app/RecordingToolbar.swift']).tests,
    ordered(['automation-entry', 'recording-interview', 'recording-recovery', 'recording-stage']),
  );
  for (const path of [
    'Sources/ApplicationKit/LiveVoiceTable.swift',
    'Sources/portavoz-app/RecordingLiveVoicesTable.swift',
    'Sources/portavoz-app/RecordingStageHero.swift',
  ]) {
    const sel = selectPaths([path]);
    assert.ok(isSubset(FEATURE_TESTS['recording-stage'], sel.tests), path);
    assert.equal(sel.scopeUnknown, false, path);
  }
});

test('legacy retention sources and host views keep their journeys', () => {
  for (const path of [
    'Sources/portavoz-app/LegacyDictationModel.swift',
    'Sources/portavoz-app/LegacyDictationViews.swift',
    'Sources/portavoz-app/LegacyDictationOwnershipRelease.swift',
    'Sources/StorageKit/Schema/Legacy/LegacyDictationRetention.swift',
  ]) {
    const sel = selectPaths([path]);
    assert.deepEqual(sel.tests, FEATURE_TESTS.dictation, path);
    assert.deepEqual(sel.locales, ['en'], path);
  }
  for (const [path, own] of [
    ['Sources/portavoz-app/ContentView.swift', ['background-work', 'main-shell']],
    ['Sources/portavoz-app/SettingsView.swift', ['settings-navigation']],
  ]) {
    const sel = selectPaths([path]);
    for (const feature of [...own, 'dictation']) {
      assert.ok(isSubset(FEATURE_TESTS[feature], sel.tests), `${path}/${feature}`);
    }
  }
});

test('harness, fixture, and leak-evidence paths follow exact safety boundaries', () => {
  for (const path of [
    'Sources/portavoz-app/UITestWindowPlacement.swift',
    'Tests/PortavozUITests/UITestSnapshotSupport.swift',
    'Package.swift',
    'packaging/portavoz-uitests.entitlements',
    'Tests/Support/UITestScratch.swift',
    'Tests/PortavozUITests/UITestStorageSupport.swift',
  ]) {
    const sel = selectPaths([path]);
    assertSetsEqual(sel.tests, CONSERVATIVE_TESTS, path);
    assert.deepEqual(sel.locales, ['en'], path);
  }

  for (const path of [
    'Sources/portavoz-app/AppServices+UITestFixtures.swift',
    'Sources/portavoz-app/AppServices+LiveAssistUITestFixture.swift',
    'Sources/portavoz-app/AppServices+StorageComposition.swift',
    'Sources/portavoz-app/AppServices+AskTopicMemoryUITestFixture.swift',
    'Sources/portavoz-app/UITestDefaults.swift',
  ]) {
    const sel = selectPaths([path]);
    assertSetsEqual(sel.tests, CONSERVATIVE_TESTS, path);
    assert.equal(sel.scopeUnknown, true, path);
    assert.ok(sel.reasons[0].includes('seed fixture'), path);
  }

  const navSel = selectPaths(['Sources/portavoz-app/SettingsSkillReceiptNavigation.swift']);
  assert.ok(isSubset(CONSERVATIVE_TESTS, navSel.tests));
  assert.ok(isSubset(FEATURE_TESTS['settings-skills'], navSel.tests));

  assert.ok(HARNESS_FILES.has('scripts/candidate_automation.mjs'));
  for (const path of [...HARNESS_FILES].sort()) {
    if (path === 'Sources/portavoz-app/SettingsSkillReceiptNavigation.swift') continue;
    const sel = selectPaths([path]);
    assertSetsEqual(sel.tests, CONSERVATIVE_TESTS, path);
    assert.equal(sel.scopeUnknown, false, path);
    assert.deepEqual(sel.locales, ['en'], path);
  }

  for (const path of uiScope.APUNTADOR_LEAK_EVIDENCE_FILES) {
    assert.equal(HARNESS_FILES.has(path), false);
    const sel = selectPaths([path]);
    assertSetsEqual(sel.tests, SMOKE_TESTS, path);
  }
});

test('edited UI test methods, helpers, spans, and lifecycle rules work accurately', () => {
  const method = 'testRelaunchResumesPublishedAudioWithoutTheSelectedOriginals';
  const path = 'Tests/PortavozUITests/AudioImportUITests.swift';
  const sel = selectPaths([path], { uiChanges: { [path]: new UITestChange([method]) } });
  const expectedId = uiScope.testId('AudioImportUITests', method);
  assertSetsEqual(sel.tests, [expectedId, ...SMOKE_TESTS]);
  assert.equal(sel.priority[expectedId][0], 0);

  const nightlyMethod = 'testMultipleAudioFilesReachPagedQueueAndOpenTheirMeeting';
  const nightlySelector = uiScope.testId('AudioImportUITests', nightlyMethod);
  assert.ok(uiScope.NIGHTLY_ONLY_TESTS.includes(nightlySelector));
  const nightlySel = selectPaths([path], { uiChanges: { [path]: new UITestChange([nightlyMethod]) } });
  assert.ok(nightlySel.tests.includes(nightlySelector));

  const besideSel = selectPaths([path], { uiChanges: { [path]: new UITestChange([nightlyMethod], true) } });
  assert.ok(besideSel.tests.includes(nightlySelector));
  assert.ok(isSubset(PR_TESTS.filter((t) => t.includes('/AudioImportUITests/')), besideSel.tests));

  const lifecycleSel = selectPaths([path], { uiChanges: { [path]: new UITestChange(['tearDown']) } });
  assert.ok(isSubset(PR_TESTS.filter((t) => t.includes('/AudioImportUITests/')), lifecycleSel.tests));

  const outsideCat = selectPaths(['Tests/PortavozUITests/PublicShowcaseUITests.swift'], {
    uiChanges: { 'Tests/PortavozUITests/PublicShowcaseUITests.swift': new UITestChange(['testTodayShowcase']) },
  });
  assertSetsEqual(outsideCat.tests, SMOKE_TESTS);
  assert.ok(outsideCat.reasons.some((r) => r.includes('need their own run')));

  for (const harnessPath of ['Package.swift', 'Tests/PortavozUITests/UITestSupport.swift']) {
    const harnessSel = selectPaths([harnessPath]);
    assert.ok(HARNESS_SELF_TESTS.every((t) => harnessSel.priority[t][0] === 0));
  }
});

test('helper tracing, function spans, and git diff function mapping work accurately', () => {
  const kept = 'testRelaunchResumesPublishedAudioWithoutTheSelectedOriginals';
  const other = 'testSingleMeetingBundleReachesDetailWithoutChangingTheOriginal';

  withTempDir('ui-scope-helper-', (dir) => {
    const testsDir = join(dir, 'Tests/PortavozUITests');
    mkdirSync(testsDir, { recursive: true });
    writeFileSync(
      join(testsDir, 'AudioImportUITests.swift'),
      `final class AudioImportUITests {\n    func ${kept}() {\n        shared()\n    }\n\n`
        + `    func ${other}() {\n        unrelated()\n    }\n\n`
        + '    private func shared() {\n        click()\n    }\n}\n',
      'utf8',
    );
    const path = 'Tests/PortavozUITests/AudioImportUITests.swift';
    const sel = selectPaths([path], { root: dir, uiChanges: { [path]: new UITestChange(['shared']) } });
    assert.ok(sel.tests.includes(uiScope.testId('AudioImportUITests', kept)));
    assert.ok(!sel.tests.includes(uiScope.testId('AudioImportUITests', other)));
    assert.equal(sel.priority[uiScope.testId('AudioImportUITests', kept)][0], 1);
  });

  withTempDir('ui-scope-diff-', (dir) => {
    runGit(dir, 'init', '-q');
    runGit(dir, 'config', 'user.email', 't@example.com');
    runGit(dir, 'config', 'user.name', 't');
    const testsDir = join(dir, 'Tests/PortavozUITests');
    mkdirSync(testsDir, { recursive: true });
    const source = join(testsDir, 'AUITests.swift');
    const otherFile = join(testsDir, 'BUITests.swift');
    writeFileSync(
      source,
      'final class AUITests {\n    func testOne() {\n        a()\n    }\n\n'
        + '    @MainActor\n    func testTwo() {\n        b()\n    }\n}\n',
      'utf8',
    );
    writeFileSync(
      otherFile,
      'let a = 1\nfinal class BUITests {\n    func testThree() {\n        c()\n    }\n}\n',
      'utf8',
    );
    runGit(dir, 'add', '.');
    runGit(dir, 'commit', '-qm', 'base');
    writeFileSync(source, readFileSync(source, 'utf8').replace('b()', 'b2()'), 'utf8');
    writeFileSync(otherFile, readFileSync(otherFile, 'utf8').replace('let a = 1', 'let a = 2'), 'utf8');
    runGit(dir, 'commit', '-qam', 'edit');

    const changes = uiScope.uiTestChanges('HEAD~1', 'HEAD', dir);
    assert.deepEqual([...changes['Tests/PortavozUITests/AUITests.swift'].functions], ['testTwo']);
    assert.equal(changes['Tests/PortavozUITests/AUITests.swift'].outsideFunctions, false);
    assert.deepEqual([...changes['Tests/PortavozUITests/BUITests.swift'].functions], []);
    assert.equal(changes['Tests/PortavozUITests/BUITests.swift'].outsideFunctions, true);
  });

  withTempDir('ui-scope-indirect-', (dir) => {
    const testsDir = join(dir, 'Tests/PortavozUITests');
    mkdirSync(testsDir, { recursive: true });
    writeFileSync(
      join(testsDir, 'AudioImportUITests.swift'),
      `final class AudioImportUITests {\n    func ${kept}() { shared() }\n`
        + `    func ${other}() {\n        wrapper()\n    }\n}\n`,
      'utf8',
    );
    writeFileSync(
      join(testsDir, 'ImportSupport.swift'),
      'func wrapper() {\n    shared()\n}\n\nfunc shared() {\n    click()\n}\n',
      'utf8',
    );
    assertSetsEqual(uiScope.testsUsing(['shared'], dir), [
      uiScope.testId('AudioImportUITests', kept),
      uiScope.testId('AudioImportUITests', other),
    ]);
  });

  assert.deepEqual(
    uiScope.functionSpans(
      'class T {\n    func testA() { print("{") }\n    func testB() { work() } // {\n'
        + '    func testC() {\n        c()\n    }\n}\n',
    ),
    [['testA', 2, 2], ['testB', 3, 3], ['testC', 4, 6]],
  );
  assert.deepEqual(
    uiScope.functionSpans(
      'class T {\n    func one() { a() }\n\n    private func two(\n        x: Int\n    ) {\n'
        + '        b()\n    }\n}\n',
    ),
    [['one', 2, 2], ['two', 4, 8]],
  );

  for (const body of [
    '    override func tearDown() {\n        shared()\n    }\n',
    '    private let fixture = shared()\n',
  ]) {
    withTempDir('ui-scope-class-', (dir) => {
      const testsDir = join(dir, 'Tests/PortavozUITests');
      mkdirSync(testsDir, { recursive: true });
      writeFileSync(
        join(testsDir, 'AudioImportUITests.swift'),
        `final class AudioImportUITests {\n${body}`
          + `    func ${kept}() {\n        a()\n    }\n`
          + `    func ${other}() {\n        b()\n    }\n}\nfunc shared() {\n    c()\n}\n`,
        'utf8',
      );
      const found = uiScope.testsUsing(['shared'], dir);
      assert.ok(isSubset([uiScope.testId('AudioImportUITests', kept), uiScope.testId('AudioImportUITests', other)], found));
    });
  }

  withTempDir('ui-scope-orphan-', (dir) => {
    const path = 'Tests/PortavozUITests/AudioImportUITests.swift';
    mkdirSync(join(dir, 'Tests/PortavozUITests'), { recursive: true });
    writeFileSync(join(dir, path), 'final class AudioImportUITests {\n    func orphan() {\n    }\n}\n', 'utf8');
    const sel = selectPaths([path], { root: dir, uiChanges: { [path]: new UITestChange(['orphan']) } });
    assert.ok(isSubset(PR_TESTS.filter((t) => t.includes('/AudioImportUITests/')), sel.tests));
  });
});

test('budgeting, ranking, and ui_test_fit CLI enforce deterministic ordering and ceilings', () => {
  const candidates = PR_TESTS.filter((t) => !SMOKE_TESTS.includes(t));
  const selection = new Selection([...SMOKE_TESTS, ...candidates.slice(0, 40)], ['en'], []);
  const budgeted = uiScope.applyBudget(selection, secondsMap());
  assert.ok(isSubset(SMOKE_TESTS, budgeted.tests));
  assert.ok(budgeted.cut.length > 0);
  assertSetsEqual([...budgeted.tests, ...budgeted.cut], selection.tests);
  assert.equal(budgeted.tests.filter((t) => budgeted.cut.includes(t)).length, 0);
  const spent = uiScope.UI_TEST_OVERHEAD_SECONDS
    + budgeted.tests.length * (10 + uiScope.UI_TEST_OVERHEAD_PER_TEST_SECONDS);
  assert.ok(spent <= uiScope.UI_TEST_BUDGET_SECONDS);

  const [edited, consumer, many, one] = candidates.slice(0, 4);
  const prioSel = new Selection([...SMOKE_TESTS, edited, consumer, many, one], ['en'], [], {
    priority: { [edited]: [0, -1], [consumer]: [1, -1], [many]: [2, -3], [one]: [2, -1] },
  });
  const each = 10 + uiScope.UI_TEST_OVERHEAD_PER_TEST_SECONDS;
  for (const [extra, expectedCut] of [[3, [one]], [2, [many, one]], [1, [consumer, many, one]]]) {
    const fit = uiScope.UI_TEST_OVERHEAD_SECONDS + (SMOKE_TESTS.length + extra) * each + 0.01;
    const res = uiScope.applyBudget(prioSel, secondsMap(), fit);
    assert.deepEqual(res, uiScope.applyBudget(prioSel, secondsMap(), fit));
    assert.deepEqual([...res.cut], expectedCut);
  }

  const [slow, fast] = candidates.slice(0, 2);
  const fastKey = uiScope.runtimeBudgetKey(fast);
  const canariesCost = uiScope.UI_TEST_OVERHEAD_SECONDS + SMOKE_TESTS.length * each;
  const tie = uiScope.applyBudget(
    new Selection([...SMOKE_TESTS, slow, fast], ['en'], []),
    secondsMap({ [fastKey]: 1.0 }),
    canariesCost + 2,
    { featureTierFn: () => 2 },
  );
  assert.ok(tie.tests.includes(fast));
  assert.deepEqual([...tie.cut], [slow]);

  const ranked = uiScope.rankForJob(
    new Selection([fast, slow], ['en'], [], { priority: { [slow]: [0, -1], [fast]: [2, -1] } }),
    secondsMap(),
  );
  assert.deepEqual([...ranked.ranked], [slow, fast]);
  assertSetsEqual(ranked.tests, [...SMOKE_TESTS, slow, fast]);
  assert.deepEqual([...ranked.cut], []);

  const over = {};
  for (const t of SMOKE_TESTS) over[uiScope.runtimeBudgetKey(t)] = 100.0;
  assert.throws(
    () => uiScope.rankForJob(new Selection(SMOKE_TESTS, ['en'], []), secondsMap(over)),
    /canaries need/,
  );
  assert.deepEqual(uiScope.rankForJob(new Selection([], [], []), secondsMap()).tests, []);

  const [lateTests, lateCut] = uiScope.fitRanked([...SMOKE_TESTS, slow], [slow], secondsMap(), -100);
  assertSetsEqual(lateTests, SMOKE_TESTS);
  assert.deepEqual([...lateCut], [slow]);

  for (const [extra, expectedCut] of [[0, [slow, fast]], [1, [fast]], [2, []]]) {
    const [, cut] = uiScope.fitRanked([...SMOKE_TESTS, slow, fast], [slow, fast], secondsMap(), canariesCost + extra * each + 0.01);
    assert.deepEqual([...cut], expectedCut);
  }

  const [completeTests, completeCut] = uiScope.fitRanked(ALL_TESTS, [], secondsMap(), -100);
  assert.deepEqual([...completeTests], [...ALL_TESTS]);
  assert.deepEqual([...completeCut], []);

  // Real fit CLI
  const room = Math.trunc(UI_JOB_BUDGET_SECONDS - UI_JOB_TEARDOWN_SECONDS);
  const fitBaseArgs = [FIT_SCRIPT, '--tests', [...SMOKE_TESTS, slow].join(' '), '--ranked', slow];
  const early = spawnSync(process.execPath, [...fitBaseArgs, '--elapsed', '0'], { encoding: 'utf8' });
  const late = spawnSync(process.execPath, [...fitBaseArgs, '--elapsed', String(room + 60)], { encoding: 'utf8' });
  assert.equal(early.status, 0, early.stderr);
  assert.equal(late.status, 0, late.stderr);
  assert.ok(early.stdout.includes(`left=${room}`));
  assert.ok(early.stdout.includes('cut=\n'));
  assert.ok(late.stdout.includes('left=0'));
  assert.ok(late.stdout.includes(`cut=${slow}`));
  assert.ok(early.stdout.includes(`deferred=${ALL_TESTS.length - SMOKE_TESTS.length - 1}`));
  assert.ok(late.stdout.includes(`deferred=${ALL_TESTS.length - SMOKE_TESTS.length}`));

  const hosted = uiScope.hostedSeconds(ROOT);
  const realCanaries = UI_TEST_OVERHEAD_SECONDS
    + SMOKE_TESTS.reduce((sum, t) => sum + uiScope.caseSeconds(t, hosted), 0);
  const lastStart = Math.trunc(UI_JOB_CEILING_MINUTES * 60 - UI_JOB_TEARDOWN_SECONDS - realCanaries);
  const smokeFitArgs = [FIT_SCRIPT, '--tests', SMOKE_TESTS.join(' ')];
  const fitsRun = spawnSync(process.execPath, [...smokeFitArgs, '--elapsed', String(lastStart)], { encoding: 'utf8' });
  const lateRun = spawnSync(process.execPath, [...smokeFitArgs, '--elapsed', String(lastStart + 2)], { encoding: 'utf8' });
  const manualRun = spawnSync(
    process.execPath,
    [...smokeFitArgs, '--elapsed', String(lastStart + 2), '--ceiling-minutes', '90'],
    { encoding: 'utf8' },
  );
  assert.equal(fitsRun.status, 0, fitsRun.stderr);
  assert.equal(lateRun.status, 1);
  assert.ok(lateRun.stderr.includes('::error title=ui-late-build::'));
  assert.equal(lateRun.stdout, '');
  assert.equal(manualRun.status, 0, manualRun.stderr);

  assert.throws(
    () => uiScope.applyBudget(new Selection(SMOKE_TESTS, ['en'], []), secondsMap(), 30),
    /canaries need/,
  );

  const transferBudgeted = uiScope.applyBudget(
    selectPaths(['Sources/portavoz-app/SettingsTransferSection.swift']),
    secondsMap(),
  );
  assert.ok(isSubset(SMOKE_TESTS, transferBudgeted.tests));
  assert.ok(isSubset(FEATURE_TESTS['settings-transfer'], transferBudgeted.tests));
  assert.deepEqual(uiScope.applyBudget(selectPaths(['docs/GAPS.md']), secondsMap()).tests, []);

  const realCanarySel = uiScope.applyBudget(new Selection(SMOKE_TESTS, ['en'], []), hosted);
  assertSetsEqual(realCanarySel.tests, SMOKE_TESTS);
  for (const t of ALL_TESTS) assert.ok(uiScope.runtimeBudgetKey(t) in hosted);

  const cutRendered = render(new Selection(SMOKE_TESTS, ['en'], [], { cut: ['a', 'b'] }), 'github');
  assert.ok(cutRendered.includes('cut=a b\n'));
});

test('fixtures, lower layers, unknowns, and smoke subsets preserve contracts', () => {
  const fixtureSel = selectPaths(['Tests/Support/MeetingBundleFixture.swift']);
  assert.equal(fixtureSel.scopeUnknown, false);
  assert.ok(isSubset(FEATURE_TESTS['audio-imports'], fixtureSel.tests));

  const everything = selectPaths([
    'Sources/portavoz-app/AudioImportQueueView.swift',
    'Sources/portavoz-app/MeetingDetailPageLayout.swift',
    'Sources/portavoz-app/SkillsSettingsSection.swift',
  ]);
  assert.equal(everything.tests.some((t) => uiScope.NIGHTLY_ONLY_TESTS.includes(t)), false);
  assert.equal(everything.tests.some((t) => uiScope.ON_DEMAND_TESTS.includes(t)), false);

  const changedUITest = selectPaths(['Tests/PortavozUITests/AudioImportUITests.swift']);
  assertSetsEqual(changedUITest.tests, [...PR_TESTS.filter((t) => t.includes('/AudioImportUITests/')), ...SMOKE_TESTS]);

  for (const path of [
    'Fixtures/ApuntadorWeb/public-local-v1.json',
    'Tests/PortavozUITests/ApuntadorWebFixtureSupport.swift',
  ]) {
    const sel = selectPaths([path]);
    assert.deepEqual(sel.tests, ['PortavozUITests/LibraryUITests/testAskConversationAnswersAndSeeksToExactCitation']);
    assert.deepEqual(sel.locales, ['en']);
  }

  for (const [path, reason] of [
    ['Sources/NewCapabilityKit/Unknown.swift', 'lower-layer smoke canaries'],
    ['Sources/portavoz-app/BrandNewUnmappedSurface.swift', 'unmapped app file smoke canaries'],
  ]) {
    const sel = selectPaths([path]);
    assert.equal(sel.required, true);
    assert.deepEqual(sel.tests, smokeSelection());
    assert.deepEqual(sel.reasons, [`${path}: ${reason}`]);
  }

  for (const [path, feature] of [
    ['Sources/ApplicationKit/PortableSettingsTransfer.swift', 'settings-transfer'],
    ['Sources/IntelligenceKit/ChapterTitler.swift', 'meeting-naming'],
    ['Sources/ApplicationKit/ProcessAudioImports.swift', 'audio-imports'],
  ]) {
    const sel = selectPaths([path]);
    assert.ok(isSubset(FEATURE_TESTS[feature], sel.tests), path);
    assert.ok(sel.tests.length < ALL_TESTS.length, path);
  }
  assert.deepEqual(selectPaths(['Sources/ApplicationKit/ProcessingWakeSchedule.swift']).tests, smokeSelection());
  assertSetsEqual(
    selectPaths(['Sources/IntelligenceKit/Resources/PortavozLiveQuestionClassifier.mlmodelc/coremldata.bin']).tests,
    FEATURE_TESTS['live-assist'],
  );
  for (const unknown of ['Sources/PlatformKit/Resources/Unowned.json', 'Sources/portavoz-app/Info.plist']) {
    const sel = selectPaths([unknown]);
    assertSetsEqual(sel.tests, CONSERVATIVE_TESTS);
    assert.equal(sel.scopeUnknown, true);
  }
  for (const research of [
    'Sources/portavoz-cli-main/main.swift',
    'Sources/CSQLiteVecResearch/sqlite-vec.c',
    'Sources/SQLiteVecResearchKit/Ranker.swift',
  ]) {
    assert.equal(selectPaths([research]).required, false, research);
  }
  for (const path of ['Sources/portavoz-app/L10n.swift', 'Sources/portavoz-app/AppLanguage.swift']) {
    assert.deepEqual(selectPaths([path]).tests, smokeSelection(), path);
  }
  for (const path of ['Fixtures/NewCapability/future-app-resource.json', 'project.yml']) {
    assertSetsEqual(selectPaths([path]).tests, CONSERVATIVE_TESTS);
  }
  assert.ok(SMOKE_TESTS.length > 0);
  assert.equal(SMOKE_TESTS.length, new Set(SMOKE_TESTS).size);
  assert.ok(isSubset(SMOKE_TESTS, ALL_TESTS));
  assert.ok(SMOKE_TESTS.length < ALL_TESTS.length);
});

test('shards partition the catalog with balanced measured timings and CLI validates flags', () => {
  const budget = JSON.parse(readFileSync(join(ROOT, 'docs/evidence/ui-test-runtime-budget.json'), 'utf8'));
  const seconds = uiScope.hostedSeconds(ROOT);
  const shards = [1, 2, 3, 4].map((i) => uiScope.shardTests(ROOT, i, 4));
  const flattened = shards.flat();
  assert.equal(flattened.length, new Set(flattened).size);
  assertSetsEqual(flattened, ALL_TESTS);
  const totals = shards.map((shard) => {
    assert.ok(shard.length > 0);
    const shardSet = new Set(shard);
    assert.deepEqual([...shard], ALL_TESTS.filter((t) => shardSet.has(t)));
    return shard.reduce((sum, t) => sum + uiScope.caseSeconds(t, seconds), 0);
  });
  const maxTotal = Math.max(...totals);
  const minTotal = Math.min(...totals);
  assert.ok(maxTotal - minTotal <= 0.05 * maxTotal);
  for (const index of [0, 5]) {
    assert.throws(() => uiScope.shardTests(ROOT, index, 4), RangeError);
  }

  assert.equal(uiScope.fullSuiteTotalError(budget, ALL_TESTS.length), null);
  const rate = budget.qualifiedCandidate.englishTestDurationSeconds / budget.qualifiedCandidate.caseCount;
  const grown = Math.trunc(budget.fullSuite.maximumTestDurationSecondsPerLocale / rate) + 1;
  assert.ok(uiScope.fullSuiteTotalError(budget, grown).includes('full-suite total'));

  const errLines = [];
  assert.equal(
    uiScope.main(['--shard', '2/4', 'Sources/portavoz-app/ContentView.swift'], {
      writeStdout: () => {},
      writeStderr: (t) => errLines.push(t),
    }),
    2,
  );
  assert.ok(errLines.join('\n').includes('--shard requires --all'));
  for (const invalid of ['0/4', '5/4', 'two/4']) {
    assert.equal(
      uiScope.main(['--all', '--shard', invalid], { writeStdout: () => {}, writeStderr: () => {} }),
      2,
    );
  }
  const outLines = [];
  assert.equal(
    uiScope.main(['--all', '--shard', '2/4', '--format', 'shell'], {
      writeStdout: (t) => outLines.push(t),
      writeStderr: () => {},
    }),
    0,
  );
  const exports = {};
  for (const line of outLines.join('\n').split('\n')) {
    const clean = line.replace(/^export /, '');
    const idx = clean.indexOf('=');
    exports[clean.slice(0, idx)] = clean.slice(idx + 1);
  }
  assert.equal(exports.UI_TEST_REQUIRED, 'true');
  assert.equal(exports.UI_TEST_LOCALES, 'en');
  const unquoted = exports.UI_TESTS.replace(/^'|'$/g, '');
  assert.deepEqual(unquoted.split(' '), [...uiScope.shardTests(ROOT, 2, 4)]);
});

test('catalog validation enforces real repo and rejects every policy violation', () => {
  validateCatalog(ROOT);

  const scoped = uiScope.testId('InsightsUITests', 'testScoped');
  const outside = uiScope.testId('InsightsUITests', 'testOutside');

  // Smoke canary outside catalog
  let dir = minimalCatalogRoot(['testScoped']);
  try {
    assert.throws(
      () => validateCatalog(dir, {
        runtimeBudgetRequired: false,
        overrides: {
          FEATURE_TESTS: { insights: [scoped] },
          ALL_TESTS: [scoped],
          ALL_FEATURES: ['insights'],
          SMOKE_TESTS: [scoped, outside],
          HARNESS_SELF_TESTS: [],
          DEPENDENCY_FEATURES: {},
          FEATURE_SOURCE_SENTINELS: { insights: 'Sources/portavoz-app/InsightsView.swift' },
          RETIRED_DUPLICATE_TESTS: [],
        },
      }),
      new RegExp(`smoke canaries outside the catalog: ${outside.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`),
    );
  } finally { rmSync(dir, { recursive: true, force: true }); }

  // Self-test outside catalog
  assert.throws(
    () => validateCatalog(ROOT, {
      runtimeBudgetRequired: false,
      overrides: { HARNESS_SELF_TESTS: [outside] },
    }),
    new RegExp(outside.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
  );

  // Unscoped test
  dir = minimalCatalogRoot(['testScoped', 'testUnscoped']);
  try {
    assert.throws(
      () => validateCatalog(dir, {
        runtimeBudgetRequired: false,
        overrides: {
          FEATURE_TESTS: { insights: [scoped] },
          ALL_TESTS: [scoped],
          ALL_FEATURES: ['insights'],
          FEATURE_SOURCE_SENTINELS: { insights: 'Sources/portavoz-app/InsightsView.swift' },
          RETIRED_DUPLICATE_TESTS: [],
        },
      }),
      /unscoped tests/,
    );
  } finally { rmSync(dir, { recursive: true, force: true }); }

  // On-demand test overlapping hosted catalog
  const native = uiScope.testId('InsightsUITests', 'testNativeGate');
  dir = minimalCatalogRoot(['testNativeGate']);
  try {
    assert.throws(
      () => validateCatalog(dir, {
        runtimeBudgetRequired: false,
        overrides: {
          FEATURE_TESTS: { insights: [native] },
          ALL_TESTS: [native],
          ALL_FEATURES: ['insights'],
          ON_DEMAND_TESTS: [native],
          FEATURE_SOURCE_SENTINELS: { insights: 'Sources/portavoz-app/InsightsView.swift' },
          RETIRED_DUPLICATE_TESTS: [],
        },
      }),
      /on-demand tests in hosted catalog/,
    );
  } finally { rmSync(dir, { recursive: true, force: true }); }

  // Missing on-demand case
  dir = minimalCatalogRoot(['testScoped']);
  try {
    assert.throws(
      () => validateCatalog(dir, {
        runtimeBudgetRequired: false,
        overrides: {
          FEATURE_TESTS: { insights: [scoped] },
          ALL_TESTS: [scoped],
          ALL_FEATURES: ['insights'],
          ON_DEMAND_TESTS: [native],
          FEATURE_SOURCE_SENTINELS: { insights: 'Sources/portavoz-app/InsightsView.swift' },
          RETIRED_DUPLICATE_TESTS: [],
        },
      }),
      /stale selectors/,
    );
  } finally { rmSync(dir, { recursive: true, force: true }); }

  // Orphan scope
  dir = minimalCatalogRoot(['testScoped'], { withOwner: false });
  try {
    assert.throws(
      () => validateCatalog(dir, {
        runtimeBudgetRequired: false,
        overrides: {
          FEATURE_TESTS: { insights: [scoped] },
          ALL_TESTS: [scoped],
          ALL_FEATURES: ['insights'],
          FEATURE_SOURCE_SENTINELS: { insights: 'Sources/portavoz-app/InsightsView.swift' },
          RETIRED_DUPLICATE_TESTS: [],
        },
      }),
      /orphan feature scopes/,
    );
  } finally { rmSync(dir, { recursive: true, force: true }); }

  // No-UI fixture loaded by app
  dir = minimalCatalogRoot(['testScoped']);
  try {
    const loader = join(dir, 'Sources/portavoz-app/CorpusFixtureLoader.swift');
    writeFileSync(loader, 'let corpus = "Fixtures/ReviewedCorpus/public-synthetic-v1.json"\n', 'utf8');
    const cliDir = join(dir, 'Sources/portavoz-cli');
    mkdirSync(cliDir, { recursive: true });
    writeFileSync(join(cliDir, 'CLICorpus.swift'), readFileSync(loader, 'utf8'), 'utf8');
    assert.throws(
      () => validateCatalog(dir, {
        runtimeBudgetRequired: false,
        overrides: {
          FEATURE_TESTS: { insights: [scoped] },
          ALL_TESTS: [scoped],
          ALL_FEATURES: ['insights'],
          FEATURE_SOURCE_SENTINELS: { insights: 'Sources/portavoz-app/InsightsView.swift' },
          RETIRED_DUPLICATE_TESTS: [],
          NO_UI_FILES: ['Fixtures/ReviewedCorpus/public-synthetic-v1.json'],
        },
      }),
      /no-UI fixtures reachable from UI sources: Fixtures\/ReviewedCorpus \(Sources\/portavoz-app\/CorpusFixtureLoader\.swift\)(;|$)/,
    );
  } finally { rmSync(dir, { recursive: true, force: true }); }

  // Known retired duplicate returned
  const retired = uiScope.testId('InsightsUITests', 'testRetiredDuplicate');
  dir = minimalCatalogRoot(['testRetiredDuplicate']);
  try {
    assert.throws(
      () => validateCatalog(dir, {
        runtimeBudgetRequired: false,
        overrides: {
          FEATURE_TESTS: { insights: [retired] },
          ALL_TESTS: [retired],
          ALL_FEATURES: ['insights'],
          FEATURE_SOURCE_SENTINELS: { insights: 'Sources/portavoz-app/InsightsView.swift' },
          RETIRED_DUPLICATE_TESTS: [retired],
        },
      }),
      /known duplicate tests returned/,
    );
  } finally { rmSync(dir, { recursive: true, force: true }); }

  // Consolidated journey duplicates cannot return
  for (const [testClass, method] of [
    ['SkillsSettingsUITests', 'testSkillActivityExpandsOlderRunsOnlyAfterExplicitRequest'],
    ['SkillsSettingsUITests', 'testSkillActivityRefreshPreservesTheExpandedCurrentScope'],
    ['LibraryUITests', 'testAskConfirmedMemoryLoadsExactTopicDecisionsAndEvidence'],
    ['LibraryUITests', 'testAskConfirmedMemoryLoadsExactTopicFirstDiscussionAndEvidence'],
    ['LibraryUITests', 'testAskConfirmedMemoryLoadsExactTopicDecisionConflictsAndEvidence'],
    ['LibraryUITests', 'testAskConfirmedMemoryLoadsExactTopicChangesSinceMeetingAndEvidence'],
    ['LibraryUITests', 'testAskConfirmedMemoryLoadsExactPersonCommitmentsAndEvidence'],
    ['LibraryUITests', 'testAskConfirmedMemoryLoadsExactCommitmentBlockersAndEvidence'],
  ]) {
    const selector = uiScope.testId(testClass, method);
    const dupDir = minimalCatalogRoot([method]);
    try {
      const src = join(dupDir, 'Tests/PortavozUITests/InsightsUITests.swift');
      writeFileSync(src, readFileSync(src, 'utf8').replace('class InsightsUITests', `class ${testClass}`), 'utf8');
      renameSync(src, join(dupDir, `Tests/PortavozUITests/${testClass}.swift`));
      assert.throws(
        () => validateCatalog(dupDir, {
          runtimeBudgetRequired: false,
          overrides: {
            FEATURE_TESTS: { insights: [selector] },
            ALL_TESTS: [selector],
            ALL_FEATURES: ['insights'],
            FEATURE_SOURCE_SENTINELS: { insights: 'Sources/portavoz-app/InsightsView.swift' },
          },
        }),
        /known duplicate tests returned/,
      );
    } finally { rmSync(dupDir, { recursive: true, force: true }); }
  }

  // Duplicate selectors inside scope
  dir = minimalCatalogRoot(['testScoped']);
  try {
    assert.throws(
      () => validateCatalog(dir, {
        runtimeBudgetRequired: false,
        overrides: {
          FEATURE_TESTS: { insights: [scoped, scoped] },
          ALL_TESTS: [scoped],
          ALL_FEATURES: ['insights'],
          FEATURE_SOURCE_SENTINELS: { insights: 'Sources/portavoz-app/InsightsView.swift' },
          RETIRED_DUPLICATE_TESTS: [],
        },
      }),
      /duplicate selectors/,
    );
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('working tree paths keeps staged change hidden from worktree diff', () => {
  withTempDir('ui-scope-wt-', (repo) => {
    const target = join(repo, 'Sources/portavoz-app/RecordingView.swift');
    mkdirSync(dirname(target), { recursive: true });
    runGit(repo, 'init', '-q');
    runGit(repo, 'config', 'user.email', 'ui-scope@example.invalid');
    runGit(repo, 'config', 'user.name', 'UI Scope Test');
    writeFileSync(target, 'base\n', 'utf8');
    runGit(repo, 'add', '.');
    runGit(repo, 'commit', '-qm', 'base');
    writeFileSync(target, 'staged\n', 'utf8');
    runGit(repo, 'add', target);
    runGit(repo, 'restore', '--worktree', '--source=HEAD', '--', target);
    assert.deepEqual(workingTreePaths('HEAD', { cwd: repo }), ['Sources/portavoz-app/RecordingView.swift']);
  });
});

test('ui harness forbids blind sleeps and native existence polling', () => {
  const uiDir = join(ROOT, 'Tests/PortavozUITests');
  const sources = readdirSync(uiDir)
    .filter((n) => n.endsWith('.swift'))
    .sort()
    .map((n) => readFileSync(join(uiDir, n), 'utf8'))
    .join('\n');
  const supportSource = readFileSync(join(uiDir, 'UITestSupport.swift'), 'utf8');
  const waitSource = readFileSync(join(uiDir, 'UITestWaitSupport.swift'), 'utf8');
  assert.ok(!sources.includes('Thread.sleep'));
  assert.ok(!sources.includes('.waitForExistence('));
  assert.ok(!sources.includes('.waitForNonExistence('));
  assert.ok(waitSource.includes('func waitForUITestCondition('));
  assert.ok(supportSource.includes('func waitForExistenceFast('));
  assert.ok(supportSource.includes('func waitForDisappearance('));
  assert.ok(waitSource.includes('RunLoop.current.run'));
  const settingsSource = readFileSync(join(uiDir, 'SettingsUITests.swift'), 'utf8');
  assert.ok(!settingsSource.includes('settingsForm.scroll(byDeltaX: 0, deltaY: -18)'));
  assert.ok(settingsSource.includes('downloadFrame.maxY - visibleFormFrame.maxY'));
});

function ensureStackedRepoTemplate() {
  if (!stackedRepoTemplate) {
    const dir = mkdtempSync(join(tmpdir(), 'ui-scope-stack-tpl-'));
    cpSync(ensureEmptyGitTemplate(), dir, { recursive: true });
    const writeCommit = (relPath, content) => {
      const target = join(dir, relPath);
      mkdirSync(dirname(target), { recursive: true });
      writeFileSync(target, content, 'utf8');
      runGit(dir, 'add', relPath);
      runGit(dir, 'commit', '-qm', `Add ${relPath}`);
      return runGit(dir, 'rev-parse', 'HEAD').trim();
    };
    const rootSha = writeCommit('README.md', 'base\n');
    runGit(dir, 'update-ref', 'refs/remotes/origin/main', rootSha);
    const parentSha = writeCommit('Sources/portavoz-app/LegacyDictationViews.swift', 'parent view\n');
    const headSha = writeCommit('docs/GAPS.md', 'child documentation\n');
    stackedRepoTemplate = { dir, rootSha, parentSha, headSha };
  }
  return stackedRepoTemplate;
}

function withStackedRepo(fn) {
  const { dir: tplDir, rootSha, parentSha, headSha } = ensureStackedRepoTemplate();
  return withTempDir('ui-scope-stack-', (repo) => {
    cpSync(tplDir, repo, { recursive: true });
    const writeCommit = (relPath, content) => {
      const target = join(repo, relPath);
      mkdirSync(dirname(target), { recursive: true });
      writeFileSync(target, content, 'utf8');
      runGit(repo, 'add', relPath);
      runGit(repo, 'commit', '-qm', `Add ${relPath}`);
      return runGit(repo, 'rev-parse', 'HEAD').trim();
    };
    const select = (prBase, head, ...extra) => {
      const res = spawnSync(
        process.execPath,
        [SCOPE_SCRIPT, '--pull-request-base', prBase, '--head', head, '--format', 'github', ...extra],
        { cwd: repo, encoding: 'utf8' },
      );
      return { res, outputs: parseKeyValues(res.stdout) };
    };
    return fn({ repo, rootSha, parentSha, headSha, writeCommit, select });
  });
}

test('pull request base selection handles stacked PRs, moved main, missing origin/main, and criss-cross history', () => {
  withStackedRepo(({ parentSha, headSha, select }) => {
    const { res, outputs } = select(parentSha, headSha);
    assert.equal(res.status, 0, res.stderr);
    assert.equal(outputs.required, 'true');
    assert.ok(outputs.tests.includes('testTheDataPaneDeletesLegacyDictationHistory'));
  });

  withStackedRepo(({ repo, rootSha, headSha, writeCommit, select }) => {
    runGit(repo, 'checkout', '-q', '-b', 'newer-main', rootSha);
    const newerMain = writeCommit('Sources/portavoz-app/HomeView.swift', 'main moved on\n');
    runGit(repo, 'update-ref', 'refs/remotes/origin/main', newerMain);
    const { res, outputs } = select(newerMain, headSha);
    assert.equal(res.status, 0, res.stderr);
    const own = selectPaths(['Sources/portavoz-app/LegacyDictationViews.swift', 'docs/GAPS.md']);
    assert.deepEqual(outputs.tests.split(' '), [...own.tests]);
  });

  withStackedRepo(({ repo, parentSha, writeCommit, select }) => {
    runGit(repo, 'reset', '-q', '--hard', parentSha);
    const head = writeCommit('Sources/portavoz-app/HomeView.swift', 'child view\n');
    const child = selectPaths(['Sources/portavoz-app/HomeView.swift']);
    const parent = selectPaths(['Sources/portavoz-app/LegacyDictationViews.swift']);
    const onlyChild = child.tests.filter((t) => !SMOKE_TESTS.includes(t));
    const { res, outputs } = select(parentSha, head, '--ranked');
    assert.equal(res.status, 0, res.stderr);
    const ranked = outputs.ranked.split(' ');
    assertSetsEqual(ranked.slice(0, onlyChild.length), onlyChild);
    const onlyParent = parent.tests.filter((t) => !onlyChild.includes(t) && !SMOKE_TESTS.includes(t));
    assert.ok(isSubset(onlyParent, ranked.slice(onlyChild.length)));
  });

  withStackedRepo(({ repo, parentSha, writeCommit, select }) => {
    runGit(repo, 'reset', '-q', '--hard', parentSha);
    const newParent = writeCommit('project.yml', 'parent shared UI harness\n');
    const head = writeCommit('docs/GAPS.md', 'new child documentation\n');
    const { res, outputs } = select(newParent, head);
    assert.equal(res.status, 0, res.stderr);
    assert.ok(outputs.tests.includes('testSharedScratchProtectsOwnershipAndRoundTripsAppFixtures'));
  });

  withStackedRepo(({ repo, parentSha, headSha, select }) => {
    runGit(repo, 'update-ref', '-d', 'refs/remotes/origin/main');
    const { res } = select(parentSha, headSha);
    assert.equal(res.status, 2);
    assert.ok(res.stderr.includes('::error title=UI scope::'));
    assert.equal(res.stdout, '');
  });

  withStackedRepo(({ repo, rootSha, writeCommit, select }) => {
    runGit(repo, 'checkout', '-q', '-B', 'main-line', rootSha);
    const mainSide = writeCommit('docs/ROADMAP-public.md', 'main side\n');
    runGit(repo, 'checkout', '-q', '-B', 'child-line', rootSha);
    const childSide = writeCommit('Sources/portavoz-app/LegacyDictationViews.swift', 'child view\n');
    runGit(repo, 'merge', '-q', '--no-edit', mainSide);
    const head = runGit(repo, 'rev-parse', 'HEAD').trim();
    runGit(repo, 'checkout', '-q', 'main-line');
    runGit(repo, 'merge', '-q', '--no-edit', childSide);
    runGit(repo, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
    const roots = runGit(repo, 'merge-base', '--all', 'refs/remotes/origin/main', head).trim().split(/\s+/);
    assertSetsEqual(roots, [mainSide, childSide]);
    const { res, outputs } = select(rootSha, head);
    assert.equal(res.status, 0, res.stderr);
    assert.ok(outputs.tests.includes('testTheDataPaneDeletesLegacyDictationHistory'));
  });
});

test('every hashed interruption-control source selects the controls and unrelated fallbacks do not', () => {
  const hashed = Object.keys(safety.sourceHashes());
  assert.ok(hashed.length > 0);
  for (const path of [
    ...safety.SOURCE_PATHS,
    'scripts/check-ui-interruption-safety.mjs',
    'Tests/UIInterruptionFixtures/Tests/InterruptionSafetyTests.swift',
  ]) {
    const sel = selectPaths([path]);
    assert.equal(sel.interruptionControlsRequired, true, path);
    assert.equal(sel.required, true, path);
    assert.deepEqual(sel.locales, ['en'], path);
    assert.ok(render(sel, 'github').includes('interruption_controls=true'), path);
    assert.ok(render(sel, 'shell').includes('UI_TEST_INTERRUPTION_REQUIRED=true'), path);
  }
  for (const relativePath of hashed) {
    assert.equal(selectPaths([relativePath]).interruptionControlsRequired, true, relativePath);
  }
  for (const path of [
    'Resources/Localization/Portavoz/Localizable.xcstrings',
    'scripts/ui_test_runtime.mjs',
    'Tests/PortavozUITests/UITestSupport.swift',
  ]) {
    const sel = selectPaths([path]);
    assert.equal(sel.required, true, path);
    assert.deepEqual(sel.locales, ['en'], path);
    assert.equal(sel.interruptionControlsRequired, false, path);
    assert.ok(render(sel, 'github').includes('interruption_controls=false'), path);
  }
  const combined = selectPaths([
    'Resources/Localization/Portavoz/Localizable.xcstrings',
    'Tests/PortavozUITests/UITestKeyboardSupport.swift',
  ]);
  assert.equal(combined.interruptionControlsRequired, true);
});

test('an invalid UTF-8 byte fails the selection like the strict Python reads', () => {
  withTempDir('ui-scope-utf8-', (dir) => {
    const testsDir = join(dir, 'Tests', 'PortavozUITests');
    mkdirSync(testsDir, { recursive: true });
    const source = join(testsDir, 'InsightsUITests.swift');
    writeFileSync(source, 'final class InsightsUITests {\n    func testOne() {\n    }\n}\n', 'utf8');
    runGit(dir, 'init', '-q', '-b', 'main');
    runGit(dir, 'config', 'user.email', 'fixture@example.invalid');
    runGit(dir, 'config', 'user.name', 'Fixture');
    runGit(dir, 'add', '.');
    runGit(dir, 'commit', '-q', '-m', 'base');
    writeFileSync(source, Buffer.concat([
      Buffer.from('final class InsightsUITests {\n    func testOne() {\n        // '),
      Buffer.from([0xff]),
      Buffer.from('\n    }\n}\n'),
    ]));
    assert.throws(() => uiScope.uiTestChanges('HEAD', null, dir), TypeError);
  });
});

test('fixed-point output breaks an exact tie to even like Python format', () => {
  assert.equal(uiScope.pythonFixed(2.5, 0), '2');
  assert.equal(uiScope.pythonFixed(3.5, 0), '4');
  assert.equal(uiScope.pythonFixed(0.125, 2), '0.12');
  assert.equal(uiScope.pythonFixed(0.375, 2), '0.38');
  assert.equal(uiScope.pythonFixed(1.005, 2), '1.00', 'not an exact tie in binary');
  assert.equal(uiScope.pythonFixed(46.22, 0), '46');
  assert.equal(uiScope.pythonFixed(570, 0), '570');
});

test('a selected case without runtime evidence stops the fit instead of passing as NaN', () => {
  const [test] = SMOKE_TESTS;
  const seconds = { ...secondsMap() };
  delete seconds[uiScope.runtimeBudgetKey(test)];
  assert.throws(() => uiScope.caseSeconds(test, seconds), RangeError);
  assert.throws(() => uiScope.requireCanariesFit(seconds, 10_000), RangeError);
});

test('a lock pin without identity or revision is unreadable, as in Python', () => {
  const lock = (pin) => JSON.stringify({ pins: [pin] });
  assert.deepEqual(uiScope.resolvedPins(lock({ identity: 'grdb.swift', state: { revision: 'abc' } })),
    Object.assign(Object.create(null), { 'grdb.swift': 'abc' }));
  assert.throws(() => uiScope.resolvedPins(lock({ state: { revision: 'abc' } })), TypeError);
  assert.throws(() => uiScope.resolvedPins(lock({ identity: 'grdb.swift', state: {} })), TypeError);
  assert.throws(() => uiScope.resolvedPins(lock(null)), TypeError);
});

test('the selector and the fit run when invoked through a symlinked path', () => {
  withTempDir('ui-scope-link-', (dir) => {
    for (const [script, args, expected] of [
      [SCOPE_SCRIPT, ['--all', '--format', 'github'], 'tests='],
      [FIT_SCRIPT, ['--tests', SMOKE_TESTS.join(' '), '--elapsed', '0'], 'left='],
    ]) {
      const link = join(dir, `${script.endsWith('fit.mjs') ? 'fit' : 'scope'}.mjs`);
      symlinkSync(script, link);
      const run = spawnSync(process.execPath, [link, ...args], { encoding: 'utf8' });
      assert.equal(run.status, 0, run.stderr);
      assert.ok(run.stdout.includes(expected), `${script} printed nothing through a symlink`);
    }
  });
});

test('every UI test selector the Makefile names exists in the UI test target', () => {
  const declared = new Set();
  for (const source of listSwiftRecursive(join(ROOT, 'Tests/PortavozUITests'))) {
    const text = readFileSync(source, 'utf8');
    // Methods belong to the nearest preceding class, including extensions in sibling files.
    let owner = null;
    for (const match of text.matchAll(/(?:class|extension)\s+(\w+UITests)\b|func\s+(test\w+)\s*\(/g)) {
      if (match[1]) owner = match[1];
      else if (owner) declared.add(`${owner}/${match[2]}`);
    }
  }
  const makefile = readFileSync(join(ROOT, 'Makefile'), 'utf8');
  const named = [...makefile.matchAll(/PortavozUITests\/(\w+UITests)\/(test\w+)/g)].map((m) => `${m[1]}/${m[2]}`);
  assert.ok(named.length > 0, 'the Makefile names no UI test selectors');
  assert.deepEqual(named.filter((selector) => !declared.has(selector)), []);
});
