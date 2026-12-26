#!/usr/bin/env node
// Select the smallest safe Portavoz XCUITest set for a Git diff.
//
// Known presentation files map to their feature's tests, an edited UI test to that
// method and the tests using an edited helper, and localized copy to the tests quoting
// it. Lower-layer Swift and unrecognized app files run the smoke canaries plus any
// owner they name; shared harness files add the harness self-test. A path nothing can
// map is reported as scope-unknown, never as zero tests. With --budget, a pull request
// always runs the canaries, and candidates that do not fit its test budget are cut and
// reported for nightly to own. No path selects the complete catalog by itself. Every
// selection runs in English only. Documentation, governance, CLI, and
// package-test-only changes do not spend a macOS UI runner.

import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { basename, dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

import { isEntryPoint } from './entry_point.mjs';

import {
  ALL_FEATURES,
  ALL_TESTS,
  DEPENDENCY_FEATURES,
  FEATURE_SOURCE_SENTINELS,
  FEATURE_TESTS,
  FEATURE_TIERS,
  HARNESS_SELF_TESTS,
  MEETING_DETAIL_EXTRA_JOURNEYS,
  MEETING_FEATURES,
  NIGHTLY_ONLY_TESTS,
  ON_DEMAND_TESTS,
  PR_TESTS,
  RETIRED_DUPLICATE_TESTS,
  SMOKE_TESTS,
  TARGET,
  UI_TEST_BUDGET_SECONDS,
  UI_TEST_OVERHEAD_PER_TEST_SECONDS,
  UI_TEST_OVERHEAD_SECONDS,
  testId,
} from './ui_test_catalog.mjs';

export {
  ALL_FEATURES,
  ALL_TESTS,
  DEPENDENCY_FEATURES,
  FEATURE_SOURCE_SENTINELS,
  FEATURE_TESTS,
  FEATURE_TIERS,
  HARNESS_SELF_TESTS,
  MEETING_DETAIL_EXTRA_JOURNEYS,
  MEETING_FEATURES,
  NIGHTLY_ONLY_TESTS,
  ON_DEMAND_TESTS,
  PR_TESTS,
  RETIRED_DUPLICATE_TESTS,
  SMOKE_TESTS,
  TARGET,
  UI_TEST_BUDGET_SECONDS,
  UI_TEST_OVERHEAD_PER_TEST_SECONDS,
  UI_TEST_OVERHEAD_SECONDS,
  testId,
};

const THIS_FILE = fileURLToPath(import.meta.url);
const REPO_ROOT = resolve(dirname(THIS_FILE), '..');

export const MAX_SUMMARY_BYTES = 16 * 1024;
const SWIFT_FUNCTION =
  /^(\s*)(?:@[\w.]+(?:\([^)]*\))?\s+)*(?:(?:private|fileprivate|internal|public|package|static|class|final|override|nonisolated|mutating)\s+)*func\s+(\w+)/;
const HUNK = /^@@ -\S+ \+(\d+)(?:,(\d+))? @@/;
const SWIFT_NON_CODE = /"(?:[^"\\]|\\.)*"|\/\/.*$/g;
// XCTest calls these itself, so no test body names them.
export const XCTEST_LIFECYCLE = new Set(['setUp', 'setUpWithError', 'tearDown', 'tearDownWithError']);

// What a change here breaks shows up first in the self-test, and in any journey
// on the nightly run. Tooling tests own the selector and its catalog data.
export const CONSERVATIVE_TESTS = Object.freeze([...new Set([...SMOKE_TESTS, ...HARNESS_SELF_TESTS])]);

// Changes to these shared owners can alter what gets built, measured or accepted
// as UI evidence, without changing product presentation directly.
export const HARNESS_FILES = new Set([
  'packaging/portavoz-uitests.entitlements',
  '.github/workflows/ci.yml',
  'Makefile',
  'project.yml',
  'project-ui-runner.yml',
  'scripts/build-ui-host-products.sh',
  'scripts/make-ui-host.sh',
  'scripts/ui_host.mjs',
  'scripts/ui_test_fit.mjs',
  'scripts/candidate_automation.mjs',
  'scripts/check-ui-test-host.mjs',
  'scripts/check-ui-interruption-safety.mjs',
  'scripts/check-url-scheme-handlers.sh',
  'scripts/run-ui-tests.sh',
  'scripts/ui_test_ci_gate.mjs',
  'scripts/ui_test_execution.mjs',
  'scripts/ui_test_runtime.mjs',
  'Sources/portavoz-app/UITestWindowPlacement.swift',
  'Sources/portavoz-app/SettingsSkillReceiptNavigation.swift',
  'Tests/PortavozUITests/UITestSupport.swift',
  'Tests/PortavozUITests/UITestSnapshotSupport.swift',
  'Tests/PortavozUITests/PortavozUITestCase.swift',
  'Tests/PortavozUITests/UITestWaitSupport.swift',
  'Tests/PortavozUITests/UITestKeyboardSupport.swift',
  'Tests/PortavozUITests/UITestStorageSupport.swift',
  'Tests/Support/UITestScratch.swift',
  'Tests/Support/UITestActionGeometry.swift',
]);

// The native interruption controls compile and qualify only these owners. A
// change here, or anywhere in the fixture target, requires the controls.
export const INTERRUPTION_CONTROL_FILES = new Set([
  'packaging/portavoz-uitests.entitlements',
  'scripts/check-ui-interruption-safety.mjs',
  'scripts/ui_test_execution.mjs',
  'Tests/PortavozUITests/PortavozUITestCase.swift',
  'Tests/PortavozUITests/UITestKeyboardSupport.swift',
  'Tests/PortavozUITests/UITestStorageSupport.swift',
  'Tests/PortavozUITests/UITestWaitSupport.swift',
  'Tests/Support/UITestScratch.swift',
  'Tests/Support/UITestActionGeometry.swift',
]);
export const INTERRUPTION_FIXTURE_PREFIX = 'Tests/UIInterruptionFixtures/';

export function requiresInterruptionControls(path) {
  return INTERRUPTION_CONTROL_FILES.has(path) || path.startsWith(INTERRUPTION_FIXTURE_PREFIX);
}

// The compact column decides which detail content exists for every journey that
// opens a meeting, including recording input, recovery and Skills.
export const MEETING_DETAIL_LAYOUT_FEATURES = new Set([
  ...MEETING_FEATURES,
  'live-assist',
  'recording-recovery',
  'settings-skills',
]);

// These owners can change which real Apuntador workloads qualify, but they do
// not build, select, measure, or accept XCUITest itself. Exercise the exact
// user-visible owners reached by the leak matrix instead of paying for every
// unrelated UI journey. Candidate automation stays a harness owner above
// because it validates the UI receipt itself.
export const APUNTADOR_LEAK_EVIDENCE_FILES = new Set([
  'Sources/portavoz-app/BenchMode.swift',
  'Sources/portavoz-app/BenchMode+ResourceAsk.swift',
  'Sources/portavoz-app/BenchMode+ResourceIndexing.swift',
  'Sources/portavoz-app/BenchResourceScenarioProbe.swift',
  'scripts/apuntador_leak_baseline.mjs',
  'scripts/run-apuntador-leak-baseline.sh',
  'docs/evidence/apuntador-leak-baseline.json',
]);

export const NO_UI_PREFIXES = Object.freeze([
  '.design-sync/',
  '.github/ISSUE_TEMPLATE/',
  'Tests/Tooling/',
  'Tests/PortavozKitTests/',
  'Tests/PortavozAppTests/',
  'Tests/PortavozTestSupport/',
  'Sources/portavoz-cli/',
  'Sources/portavoz-cli-main/',
  // Research-only targets: only PortavozKitTests links them, never the app.
  'Sources/CSQLiteVecResearch/',
  'Sources/SQLiteVecResearchKit/',
  'docs/',
  'site/',
  'packaging/',
]);

export const NO_UI_FILES = new Set([
  'Sources/TranscriptionKit/LiveTranscriptionBench.swift',
  '.gitignore',
  '.swiftlint.yml',
  'AGENTS.md',
  'CLAUDE.md',
  'CHANGELOG.md',
  'CODE_OF_CONDUCT.md',
  'CONTRIBUTING.md',
  'LICENSE',
  'README.md',
  'SECURITY.md',
]);

// Automatic selection never schedules Spanish; `make test-ui-es` stays a
// manual, non-gating pass and localization parity is a unit-test concern.
export const SELECTION_LOCALES = Object.freeze(['en']);

export const CATALOG = 'Resources/Localization/Portavoz/Localizable.xcstrings';
const PLACEHOLDER = /%(?:\d+\$)?[-+ 0#]*\d*(?:\.\d+)?(?:hh|h|ll|l)?[@dfsuxXeEgGc]|%#@\w+@|%%/g;
const SHIPPED_STATES = new Set([null, undefined, 'translated', 'needs_review']);
const PR_TEST_SET = new Set(PR_TESTS);
const ALL_TEST_SET = new Set(ALL_TESTS);
const SMOKE_TEST_SET = new Set(SMOKE_TESTS);

export class UITestChange {
  constructor(functions = new Set(), outsideFunctions = false) {
    this.functions = new Set(functions);
    this.outsideFunctions = Boolean(outsideFunctions);
    Object.freeze(this);
  }
}

export class Selection {
  constructor(
    tests,
    locales,
    reasons,
    {
      interruptionControls = false,
      scopeUnknown = false,
      priority = {},
      cut = [],
      ranked = [],
    } = {},
  ) {
    this.tests = Object.freeze([...tests]);
    this.locales = Object.freeze([...locales]);
    this.reasons = Object.freeze([...reasons]);
    this.interruptionControls = Boolean(interruptionControls);
    this.scopeUnknown = Boolean(scopeUnknown);
    this.priority = Object.freeze({ ...priority });
    this.cut = Object.freeze([...cut]);
    this.ranked = Object.freeze([...ranked]);
    Object.freeze(this);
  }

  get required() {
    return this.tests.length > 0;
  }

  get deferredToNightly() {
    return this.tests.length > 0 ? ALL_TESTS.length - this.tests.length : 0;
  }

  get interruptionControlsRequired() {
    return this.interruptionControls;
  }

  with(overrides) {
    return new Selection(
      overrides.tests ?? this.tests,
      overrides.locales ?? this.locales,
      overrides.reasons ?? this.reasons,
      {
        interruptionControls: overrides.interruptionControls ?? this.interruptionControls,
        scopeUnknown: overrides.scopeUnknown ?? this.scopeUnknown,
        priority: overrides.priority ?? this.priority,
        cut: overrides.cut ?? this.cut,
        ranked: overrides.ranked ?? this.ranked,
      },
    );
  }
}

function compareStrings(a, b) {
  return a < b ? -1 : a > b ? 1 : 0;
}

function escapeRegExp(text) {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function shellQuote(value) {
  if (value === '') return "''";
  if (/^[A-Za-z0-9_@%+=:,./-]+$/.test(value)) return value;
  return `'${value.replace(/'/g, "'\"'\"'")}'`;
}

function splitLines(text) {
  if (!text) return [];
  const normalized = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const lines = normalized.split('\n');
  if (lines.length > 0 && lines[lines.length - 1] === '') lines.pop();
  return lines;
}

function isFile(filePath) {
  try {
    return statSync(filePath).isFile();
  } catch {
    return false;
  }
}

function isDirectory(dirPath) {
  try {
    return statSync(dirPath).isDirectory();
  } catch {
    return false;
  }
}

function listFiles(dirPath, filterFn, recursive = false) {
  if (!isDirectory(dirPath)) return [];
  const results = [];
  function walk(current) {
    for (const entry of readdirSync(current, { withFileTypes: true })) {
      const fullPath = join(current, entry.name);
      if (entry.isDirectory()) {
        if (recursive) walk(fullPath);
      } else if (entry.isFile() && filterFn(entry.name)) {
        results.push(fullPath);
      }
    }
  }
  walk(dirPath);
  return results.sort(compareStrings);
}

// Strict UTF-8 like Python's read_text and text=True: an invalid byte fails
// the selection instead of being replaced; a BOM stays in the text.
const STRICT_UTF8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
const LENIENT_UTF8 = new TextDecoder('utf-8', { ignoreBOM: true });

function readUtf8(path) {
  return STRICT_UTF8.decode(readFileSync(path));
}

export { isEntryPoint };

// Python's format rounds an exact tie to the even digit; toFixed rounds it up.
export function pythonFixed(value, digits) {
  const text = value.toFixed(digits);
  if (!Number.isFinite(value) || Math.abs(value) >= 1e21) return text;
  const exact = value.toFixed(digits + 60);
  const cut = exact.length - 60;
  if (exact.slice(cut) !== `5${'0'.repeat(59)}`) return text;
  const kept = exact.slice(0, cut).replace(/\.$/, '');
  return Number(kept.at(-1)) % 2 === 0 ? kept : text;
}

function runGit(args, { cwd = process.cwd(), timeoutMs, lenient = false } = {}) {
  const result = spawnSync('git', args, {
    cwd,
    timeout: timeoutMs,
    maxBuffer: 64 * 1024 * 1024,
  });
  if (result.error) throw result.error;
  if (result.status !== 0) {
    const error = new Error(
      `git ${args.join(' ')} failed (${result.status}): ${LENIENT_UTF8.decode(result.stderr).trim()}`,
    );
    error.status = result.status;
    error.stderr = LENIENT_UTF8.decode(result.stderr);
    throw error;
  }
  return (lenient ? LENIENT_UTF8 : STRICT_UTF8).decode(result.stdout);
}

export function featureTests(features) {
  const result = new Set();
  for (const feature of features) {
    for (const test of FEATURE_TESTS[feature]) {
      result.add(test);
    }
  }
  return result;
}

export function uiTestClass(path) {
  const match = path.match(/^Tests\/PortavozUITests\/(\w+UITests)\.swift$/);
  return match ? match[1] : null;
}

export function testsForUITestFile(path) {
  const name = uiTestClass(path);
  if (name === null) return new Set();
  const prefix = `${TARGET}/${name}/`;
  return new Set(PR_TESTS.filter((test) => test.startsWith(prefix)));
}

export function functionSpans(source) {
  const lines = splitLines(source);
  const spans = [];
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index];
    const match = SWIFT_FUNCTION.exec(line);
    if (!match) continue;
    const closing = `${match[1]}}`;
    let last = index;
    const code = line.replace(SWIFT_NON_CODE, '');
    const opens = (code.match(/\{/g) || []).length;
    const closes = (code.match(/\}/g) || []).length;
    if (opens === 0 || opens !== closes) {
      for (let later = index + 1; later < lines.length; later += 1) {
        if (lines[later].startsWith(closing)) {
          last = later;
          break;
        }
      }
    }
    spans.push([match[2], index + 1, last + 1]);
  }
  return spans;
}

export function enclosingFunction(spans, line) {
  // A nested function belongs to the test around it, which starts first.
  for (const [name, first, last] of spans) {
    if (first <= line && line <= last) return name;
  }
  return null;
}

export function uiTestChanges(base, head, root) {
  const args = ['diff', '--unified=0', '--no-color', '--no-renames', base];
  if (head !== null && head !== undefined) args.push(head);
  args.push('--', 'Tests/PortavozUITests');
  const output = runGit(args, { cwd: root, lenient: true });
  const touched = new Map();
  let currentPath = null;
  for (const line of splitLines(output)) {
    if (line.startsWith('+++ ')) {
      currentPath = line.startsWith('+++ b/') ? line.slice(6) : null;
      if (currentPath) touched.set(currentPath, []);
    } else if (currentPath) {
      const hunk = HUNK.exec(line);
      if (hunk) {
        const first = Number.parseInt(hunk[1], 10);
        const count = hunk[2] !== undefined ? Number.parseInt(hunk[2], 10) : 1;
        const numbers = touched.get(currentPath);
        const total = Math.max(count, 1);
        for (let offset = 0; offset < total; offset += 1) {
          numbers.push(first + offset);
        }
      }
    }
  }
  const changes = {};
  for (const [filePath, numbers] of touched.entries()) {
    const source = head === null || head === undefined
      ? readUtf8(join(root, filePath))
      : runGit(['show', `${head}:${filePath}`], { cwd: root, lenient: true });
    const spans = functionSpans(source);
    const names = numbers.map((number) => enclosingFunction(spans, number));
    changes[filePath] = new UITestChange(
      new Set(names.filter((name) => name !== null)),
      names.includes(null),
    );
  }
  return changes;
}

export function testsUsing(helpers, root) {
  const helperSet = new Set(helpers);
  if (helperSet.size === 0) return new Set();
  const bodies = new Map();
  const owners = new Map();
  const outside = new Map();
  for (const source of listFiles(join(root, 'Tests/PortavozUITests'), (name) => name.endsWith('.swift'))) {
    const stem = basename(source, '.swift');
    const lines = splitLines(readUtf8(source));
    const spans = functionSpans(lines.join('\n'));
    const covered = new Set();
    for (const [, first, last] of spans) {
      for (let number = first; number <= last; number += 1) covered.add(number);
    }
    outside.set(
      stem,
      lines.filter((_, index) => !covered.has(index + 1)).join('\n'),
    );
    for (const [name, first, last] of spans) {
      const key = `${stem}/${name}`;
      bodies.set(key, lines.slice(first - 1, last).join('\n'));
      owners.set(key, name);
    }
  }
  const reached = new Set(helperSet);
  let pending = new Set(helperSet);
  while (pending.size > 0) {
    const pattern = new RegExp(`\\b(?:${[...pending].sort(compareStrings).map(escapeRegExp).join('|')})\\b`);
    // A body names itself in its own declaration, which is not a use.
    const nextPending = new Set();
    for (const [key, body] of bodies.entries()) {
      const owner = owners.get(key);
      if (!reached.has(owner) && pattern.test(body)) {
        nextPending.add(owner);
      }
    }
    pending = nextPending;
    for (const item of pending) reached.add(item);
  }
  const finalPattern = new RegExp(`\\b(?:${[...reached].sort(compareStrings).map(escapeRegExp).join('|')})\\b`);
  const classes = new Set();
  for (const [stem, text] of outside.entries()) {
    if (finalPattern.test(text)) classes.add(stem);
  }
  for (const [key, name] of owners.entries()) {
    if (reached.has(name) && XCTEST_LIFECYCLE.has(name)) {
      classes.add(key.split('/')[0]);
    }
  }
  const result = new Set();
  for (const selector of PR_TESTS) {
    const slash = selector.indexOf('/');
    const rest = selector.slice(slash + 1);
    const className = selector.split('/')[1];
    if (reached.has(owners.get(rest)) || classes.has(className)) {
      result.add(selector);
    }
  }
  return result;
}

function hasAnyToken(text, tokens) {
  return tokens.some((token) => text.includes(token));
}

export function appFeatures(filename) {
  const lowered = filename.toLowerCase();
  if (lowered.includes('commandlinetool') || lowered === 'byoksettingssection.swift' ||
    lowered === 'mcplivewindowmodel.swift') {
    return new Set(['settings-integrations']);
  }
  if (lowered.includes('liveassistvalidation')) return new Set(['live-assist']);
  if (lowered.includes('backgroundwork')) return new Set(['background-work']);
  if (lowered === 'uitestfeaturehandshake.swift') return new Set(['ask', 'settings-skills']);
  if (lowered.includes('automationentit')) return new Set(['automation-entry', 'commitment-radar']);
  if (lowered === 'applaunchmodel.swift' || lowered === 'applaunchrecoveryview.swift') {
    const features = new Set(['launch-recovery', 'main-shell']);
    if (lowered === 'applaunchmodel.swift') features.add('background-work');
    return features;
  }
  if (new Set([
    'benchmode.swift',
    'benchmode+resourcerefinepreparation.swift',
    'benchresourcelaunchprobe.swift',
    'benchresourceprocesswatchdog.swift',
    'benchresourcescenarioprobe.swift',
  ]).has(lowered)) {
    // Hidden isolated-benchmark owners have no presentation: canaries only.
    return new Set();
  }
  if (lowered.startsWith('productionsyncqualification')) return new Set(['production-sync']);
  if (lowered === 'meetingdetailbreadcrumbbar.swift') return new Set(['meeting-chrome']);
  if (['meetingmergeviews.swift', 'meetingdetailmodel+merge.swift'].includes(lowered)) return new Set(['meeting-chrome']);
  if (lowered === 'detailnavigationhistory.swift') return new Set(['meeting-chrome', 'window-navigation']);
  if (lowered === 'librarycommands.swift') return new Set(['library', 'window-navigation']);
  if (lowered === 'pvsegmentedcontrol.swift') {
    return new Set(['ask', 'commitment-radar', 'insights', 'meeting-translation', 'window-navigation']);
  }
  if (lowered === 'pvtitlebar.swift') return new Set(['home', 'meeting-chrome']);
  if (lowered === 'meetingrowtitle.swift') return new Set(['meeting-chrome', 'library', 'home']);
  if (lowered === 'meetingdetailview.swift' || lowered === 'meetingdetailscene.swift') {
    return new Set(['meeting-chrome', 'meeting-processing']);
  }
  if (lowered === 'contentview.swift') {
    return new Set(['background-work', 'main-shell', 'dictation', 'meeting-chrome', 'window-navigation']);
  }
  if (lowered === 'settingsview.swift') return new Set(['settings-navigation', 'dictation']);
  if (new Set([
    'meetingexecutivebriefview.swift',
    'appservices+longsummaryuitestfixture.swift',
  ]).has(lowered)) {
    return new Set(['meeting-chrome', 'meeting-summary']);
  }
  if (lowered === 'appservices+speakernameproposaluitestfixture.swift') {
    return new Set(['home', 'meeting-commitments', 'meeting-naming']);
  }
  if (new Set([
    'homeview.swift',
    'homeaskfield.swift',
    'homenextmeetinghero.swift',
    'homebriefcard.swift',
    'homewhospoketoday.swift',
    'homedayaxis.swift',
    'appservices+todayvoicesuitestfixture.swift',
    'homeyourstodo.swift',
    'homepickup.swift',
    'hometoolbar.swift',
    'appservices+briefpreviewuitestfixture.swift',
  ]).has(lowered)) {
    return new Set(['home', 'library']);
  }
  if (new Set([
    'audioimportqueuemodel.swift',
    'audioimportqueueview.swift',
    'audioimportqueuepresentation.swift',
    'libraryimportstatusview.swift',
    'appservices+audioimportuitestfixture.swift',
  ]).has(lowered)) {
    return new Set(['audio-imports', 'library']);
  }
  if (lowered === 'librarynavigationcontrols.swift') return new Set(['home', 'library']);
  if (new Set([
    'postcaptureprocessingcoordinator.swift',
    'recordingrecoverycoordinator.swift',
    'semanticcorpusindexingsupervisor.swift',
    'spotlightindexer.swift',
  ]).has(lowered)) {
    return new Set(['background-work']);
  }
  if (lowered === 'appservices+ask.swift') return new Set(['ask', 'background-work', 'library']);
  if (lowered === 'portavozappdelegate.swift') return new Set(['automation-entry', 'commitment-radar']);
  if (new Set([
    'appservices+meetingsync.swift',
    'typefacecreditssection.swift',
    'settingsrecordingssection.swift',
    'audiostoragesettingsmodel.swift',
    'appservices+audiostorage.swift',
    'databasebackupssection.swift',
    'databasebackupsmodel.swift',
  ]).has(lowered)) {
    return new Set(['settings-data']);
  }
  if (lowered === 'microphoneinputselection.swift') return new Set(['recording-recovery', 'settings-audio']);
  if (lowered === 'appservices+settingstransfer.swift') return new Set(['settings-transfer']);
  if (new Set([
    'appportablesettingsstore.swift',
    'portablesettings.swift',
    'portablesettingstransfer.swift',
    'portablesettingsfile.swift',
    'settingstransfermodel.swift',
    'settingstransfersection.swift',
  ]).has(lowered)) {
    return new Set(['settings-transfer']);
  }
  if (hasAnyToken(lowered, ['settingspro', 'propaywall', 'proentitlement'])) {
    return new Set(['settings-pro']);
  }
  if (lowered === 'appservices.swift' || lowered === 'portavozapp.swift') {
    return new Set(['background-work', 'launch-recovery', 'main-shell', 'menu-bar-brief', 'dictation']);
  }
  if (lowered.includes('commitmentreminder')) return new Set(['commitment-radar', 'meeting-commitments']);
  if (hasAnyToken(lowered, [
    'commitmentradar',
    'commitmentreview',
    'commitmentdue',
    'commitmentfieldquality',
    'reminderdraft',
  ])) {
    return new Set(['commitment-radar']);
  }
  if (hasAnyToken(lowered, ['l10n', 'applanguage'])) return new Set();
  if (hasAnyToken(lowered, ['applespeech', 'livespeechselection'])) {
    return new Set(['settings-intelligence', 'recording-recovery']);
  }
  if (lowered.includes('livetranscriptionattacher')) return new Set(['recording-recovery']);
  if (lowered.includes('showcase')) return new Set();
  if (lowered.includes('dictation')) return new Set(['dictation']);
  if (lowered.includes('semanticsearchpreparation')) return new Set(['settings-intelligence']);
  if (lowered.includes('mlxmodel')) return new Set(['settings-intelligence']);
  if (hasAnyToken(lowered, ['ask', 'commandpalette', 'searchquerytextfield'])) return new Set(['ask', 'library']);
  if (hasAnyToken(lowered, ['transcriptcorrection', 'transcriptstructuralcorrection'])) {
    return new Set(['meeting-correction']);
  }
  if (lowered.includes('insight')) return new Set(['insights']);
  if (hasAnyToken(lowered, ['onboarding', 'firstrun', 'firstlisten'])) {
    return new Set(['onboarding', 'settings-voice', 'settings-intelligence']);
  }
  if (lowered.includes('recordingtoolbar')) {
    return new Set(['automation-entry', 'recording-interview', 'recording-recovery', 'recording-stage']);
  }
  if (hasAnyToken(lowered, [
    'recordingstage',
    'recordinglivevoices',
    'livevoicesuitestfixture',
    'recordingcontroller+livetimeline',
  ])) {
    return new Set(['automation-entry', 'recording-recovery', 'recording-stage']);
  }
  if (lowered.includes('companionsettingssection')) return new Set(['live-assist']);
  if (lowered.includes('interviewassist')) return new Set(['recording-interview']);
  if (lowered.includes('proactiveassist')) return new Set(['recording-recovery']);
  if (hasAnyToken(lowered, [
    'recording',
    'startrecording',
    'stoprecording',
    'postcapture',
    'livetranslation',
    'livesummary',
  ])) {
    return new Set(['library', 'recording-interview', 'recording-recovery']);
  }
  if (lowered === 'voicestrip.swift') return new Set(['home', 'library']);
  if (hasAnyToken(lowered, ['library', 'trash'])) return new Set(['library']);
  if (lowered.includes('menubar')) return new Set(['menu-bar-brief']);
  if (hasAnyToken(lowered, ['standingskill', 'standingpremeetingbriefsupervisor'])) {
    return new Set(['settings-standing-skills']);
  }
  if (hasAnyToken(lowered, ['meetingbrief', 'meetingreminder'])) return new Set(['meeting-brief', 'library']);
  if (hasAnyToken(lowered, ['meetingdetailperformancetrace', 'scalebenchmark'])) {
    return new Set(['meeting-performance']);
  }
  if (hasAnyToken(lowered, ['transcripttranslation', 'meetingtranslation'])) {
    return new Set(['meeting-translation']);
  }
  if (lowered.includes('transcriptsegments')) {
    return new Set(['meeting-audio', 'meeting-correction', 'meeting-evidence', 'meeting-performance']);
  }
  if (lowered.includes('meetingtranscriptsection')) {
    return new Set([
      'meeting-audio',
      'meeting-correction',
      'meeting-evidence',
      'meeting-health',
      'meeting-performance',
    ]);
  }
  if (lowered.includes('meetingdetailheadersection')) {
    return new Set(['meeting-export', 'meeting-naming', 'meeting-processing']);
  }
  if (lowered.includes('meetinggenerateddocumentsection')) {
    return new Set(['meeting-correction', 'meeting-evidence', 'meeting-summary']);
  }
  if (lowered.includes('meetingdetailsummaryplaceholder')) {
    return new Set(['meeting-processing', 'meeting-summary']);
  }
  if (lowered.includes('meetingcommitmentinbox')) return new Set(['meeting-commitments']);
  if (lowered.includes('meetingmarginnotes')) {
    return new Set(['meeting-commitments', 'meeting-evidence', 'meeting-naming']);
  }
  if (hasAnyToken(lowered, ['skillofferbanner', 'skillconfirmsheet', 'meetingdetailcoordinator+skills'])) {
    return new Set(['meeting-skills']);
  }
  if (lowered.includes('skill')) {
    return new Set(['commitment-radar', 'meeting-skills', 'menu-bar-brief', 'settings-skills']);
  }
  if (lowered.includes('reminderdraft')) return new Set(['commitment-radar']);
  if (lowered.includes('meetingdetailtrustsection')) {
    return new Set(['meeting-health', 'meeting-processing', 'meeting-skills']);
  }
  if (lowered.includes('meetingdetailactionsection')) {
    return new Set(['meeting-export', 'meeting-processing', 'meeting-recap']);
  }
  if (lowered.includes('meetingdetailcoordinator+identity') || lowered.includes('speakerrenamesheet')) {
    return new Set(['meeting-naming']);
  }
  if (lowered.includes('meetingdetailcoordinator+documents')) {
    return new Set([
      'meeting-correction',
      'meeting-evidence',
      'meeting-export',
      'meeting-processing',
      'meeting-recap',
      'meeting-summary',
    ]);
  }
  if (lowered.includes('meetingdetailcoordinator+commitments')) return new Set(['meeting-commitments']);
  if (lowered === 'meetingdetailcoordinator.swift') {
    return new Set(['meeting-audio', 'meeting-correction', 'meeting-evidence', 'meeting-processing']);
  }
  if (lowered.includes('meetingdetailflowhost')) {
    return new Set([
      'meeting-correction',
      'meeting-export',
      'meeting-health',
      'meeting-naming',
      'meeting-processing',
      'meeting-recap',
      'meeting-summary',
    ]);
  }
  if (lowered.includes('meetingdetailnotessection')) return new Set(['meeting-commitments', 'meeting-summary']);
  if (lowered.includes('meetingdetailrefinereviewsheet')) return new Set(['meeting-processing']);
  if (lowered.includes('meetingdetailplaybacknavigation')) {
    return new Set(['meeting-audio', 'meeting-evidence', 'meeting-performance']);
  }
  if (lowered.includes('meetingdetailrailsection')) {
    return new Set([
      'meeting-commitments',
      'meeting-correction',
      'meeting-evidence',
      'meeting-health',
      'meeting-processing',
    ]);
  }
  if (lowered.includes('meetingdetailpeoplesection')) return new Set(['meeting-commitments', 'meeting-naming']);
  if (lowered.includes('meetingdetailplayersection')) return new Set(['meeting-audio']);
  if (lowered.includes('meetingdetailflowstate')) {
    return new Set([
      'meeting-correction',
      'meeting-export',
      'meeting-naming',
      'meeting-processing',
      'meeting-recap',
      'meeting-summary',
    ]);
  }
  if (lowered.includes('focusedtranscript')) return new Set(['meeting-audio', 'recording-recovery']);
  if (hasAnyToken(lowered, ['meetingplayer', 'audioworkflow', 'meetingaudio'])) return new Set(['meeting-audio']);
  if (lowered.includes('exportdocument')) return new Set(['meeting-export']);
  if (lowered.includes('appintents')) return new Set(['automation-entry']);
  if (lowered.includes('recap')) return new Set(['meeting-recap']);
  if (hasAnyToken(lowered, ['summary', 'companion'])) {
    return new Set([
      'meeting-correction',
      'meeting-summary',
      'meeting-evidence',
      'meeting-processing',
      'settings-intelligence',
    ]);
  }
  if (hasAnyToken(lowered, ['speaker', 'meetingname', 'voicememory', 'voicecast'])) {
    return new Set(['meeting-naming', 'meeting-health', 'settings-voice']);
  }
  if (hasAnyToken(lowered, ['meetingdetail', 'meetinghealth', 'mirrorcard', 'refine'])) {
    return new Set(['meeting-processing']);
  }
  if (lowered.includes('appservices+searchhistory')) return new Set(['ask', 'library', 'settings-data']);
  if (lowered.includes('searchhistorysettings')) return new Set(['settings-data', 'library']);
  if (lowered === 'audiosection.swift') return new Set(['settings-audio']);
  if (lowered === 'settingsvoicesection.swift') return new Set(['settings-voice']);
  if (hasAnyToken(lowered, ['settings', 'section', 'localdata', 'whispermodel', 'mlxmodel'])) {
    return new Set(['settings-navigation']);
  }
  if (lowered.includes('markdown')) return new Set(['ask', 'meeting-summary']);
  return new Set();
}

const AUDIO_IMPORT_LOWER_LAYER_FILES = new Set([
  'sources/applicationkit/processaudioimports+ownedadapters.swift',
  'sources/applicationkit/audioimportformats.swift',
  'sources/applicationkit/processaudioimports.swift',
  'sources/platformkit/audioimportfiletransfer.swift',
  'sources/platformkit/localaudioimportfiles+acquisition.swift',
  'sources/platformkit/localaudioimportfiles.swift',
  'sources/portavozcore/audioimport.swift',
  'sources/portavozcore/audioimportfiles.swift',
  'sources/portavozcore/audioimportqueue.swift',
  'sources/storagekit/meetingstore+audioimportpublication.swift',
  'sources/storagekit/meetingstore+audioimportqueue.swift',
  'sources/storagekit/meetingstore+audioimports.swift',
  'sources/storagekit/records+audioimport.swift',
  'sources/storagekit/schema+audioimport.swift',
]);

const EXACT_LOWER_LAYER_OWNERS = Object.freeze({
  'sources/modelstorekit/modelstore.swift': ['settings-intelligence'],
  'sources/storagekit/meetingstore.swift': ['launch-recovery', 'library'],
  'sources/diarizationkit/voiceprintstore.swift': [
    'meeting-health', 'meeting-naming', 'onboarding', 'settings-voice',
  ],
  'sources/intelligencekit/briefsynthesizer.swift': ['meeting-brief'],
  'sources/intelligencekit/chaptertitler.swift': ['meeting-naming'],
  'sources/intelligencekit/meetingtypedetector.swift': ['meeting-naming'],
  'sources/intelligencekit/objectivecheck.swift': ['live-assist'],
  'sources/intelligencekit/titlesuggester.swift': ['meeting-naming'],
  'sources/applicationkit/speakernamecandidates.swift': ['meeting-naming'],
  'sources/applicationkit/refinedspeakernamecarryover.swift': ['meeting-naming'],
  'sources/storagekit/meetingstore+knownspeakernames.swift': ['meeting-naming'],
  'sources/portavozcore/commitmentreplicamerge.swift': ['meeting-commitments', 'production-sync'],
  'sources/portavozcore/deferredmacwork.swift': ['background-work'],
  'sources/integrationskit/cloudkitmeetingsyncplatform.swift': ['production-sync'],
  'sources/portavozcore/searchqueryhistory.swift': ['ask', 'library', 'settings-data'],
  'sources/storagekit/schema+searchqueryhistory.swift': ['ask', 'library', 'settings-data'],
  'sources/storagekit/meetingstore+searchqueryhistory.swift': ['ask', 'library', 'settings-data'],
  'sources/applicationkit/managesearchqueryhistory.swift': ['ask', 'library', 'settings-data'],
  'sources/applicationkit/audiostoragemanagement.swift': ['settings-data'],
  'sources/applicationkit/audiostoragecoordination.swift': ['settings-data'],
  'sources/portavozcore/premigrationbackup.swift': ['settings-data'],
  'sources/storagekit/meetingstore+premigrationbackups.swift': ['launch-recovery', 'settings-data'],
  'sources/applicationkit/managepremigrationbackups.swift': ['settings-data'],
  'sources/applicationkit/meetingpurgeusecases.swift': ['library', 'settings-data'],
});

const COMPANION_LOWER_LAYER_FILES = new Set([
  'sources/intelligencekit/companion.swift',
  'sources/intelligencekit/companiongenerationprovenance.swift',
  'sources/intelligencekit/livequestiondetector.swift',
  'sources/intelligencekit/providerneutralcompanion.swift',
  'sources/intelligencekit/turnendpointpolicy.swift',
]);

const CORRECTION_LOWER_LAYER_FILES = new Set([
  'sources/applicationkit/correctmeetingtranscript.swift',
  'sources/applicationkit/meetingtranscriptgenerationmaterial.swift',
  'sources/applicationkit/restructuremeetingtranscript.swift',
  'sources/portavozcore/transcriptcorrection.swift',
  'sources/portavozcore/transcriptcorrectionrevision.swift',
  'sources/storagekit/meetingstore+transcriptcorrections.swift',
  'sources/storagekit/meetingstore+transcriptprojection.swift',
  'sources/storagekit/schema+transcriptcorrection.swift',
  'sources/storagekit/transcriptcorrectionrecords.swift',
]);

export function lowerLayerFeatures(path) {
  if (
    path === 'Sources/ApplicationKit/PortableSettings.swift'
    || path === 'Sources/ApplicationKit/PortableSettingsTransfer.swift'
  ) {
    return new Set(['settings-transfer']);
  }
  const lowered = path.toLowerCase();
  if (AUDIO_IMPORT_LOWER_LAYER_FILES.has(lowered)) {
    return new Set(['audio-imports', 'library']);
  }
  if (Object.prototype.hasOwnProperty.call(EXACT_LOWER_LAYER_OWNERS, lowered)) {
    return new Set(EXACT_LOWER_LAYER_OWNERS[lowered]);
  }
  if (hasAnyToken(lowered, ['standingskill', 'standingpremeetingbrief'])) {
    return new Set(['settings-standing-skills']);
  }
  if (lowered.includes('livequestionclassifier')) return new Set(['live-assist']);
  if (COMPANION_LOWER_LAYER_FILES.has(lowered)) return new Set(['live-assist']);
  if (hasAnyToken(lowered, [
    'processsemanticcorpusmaintenance',
    'processmeetingmemorygraphmaintenance',
    'recoverinterruptedmeetings',
    'derivedmaintenance',
  ])) {
    return new Set(['background-work']);
  }
  if (lowered.includes('livevoicetable') || lowered.includes('livevoicestage')) {
    return new Set(['recording-stage']);
  }
  if (lowered.includes('proactivemeetingassist')) return new Set(['recording-recovery']);
  if (hasAnyToken(lowered, [
    'asknotes',
    'localasknote',
    'contextitemsearch',
    'meetingstore+notesearch',
  ])) {
    return new Set(['ask']);
  }
  if (hasAnyToken(lowered, ['numberedcitationanswer', 'ragtextanswering', 'raganswerer'])) {
    return new Set(['ask', 'recording-interview']);
  }
  if (lowered.includes('interview')) return new Set(['recording-interview']);
  if (lowered.includes('loadcommitmentblockers')) return new Set(['ask']);
  if (lowered.includes('decisionrelationship')) return new Set(['ask']);
  if (lowered.includes('topicfirstdiscussion')) return new Set(['ask']);
  if (lowered.includes('confirmedtopiccatalog')) return new Set(['ask']);
  if (lowered.includes('semanticsearchassetpreparation')) return new Set(['settings-intelligence']);
  if (lowered.includes('automationentit')) return new Set(['automation-entry', 'commitment-radar']);
  if (lowered.includes('launchrecovery')) return new Set(['launch-recovery', 'settings-data']);
  if (lowered.includes('skill')) {
    return new Set(['commitment-radar', 'meeting-skills', 'menu-bar-brief', 'settings-skills']);
  }
  if (lowered.includes('reminderdraft')) return new Set(['commitment-radar']);
  if (hasAnyToken(lowered, ['commitmentradar', 'commitmentreview', 'commitmentdue', 'commitmentfieldquality'])) {
    return new Set(['commitment-radar']);
  }
  if (hasAnyToken(lowered, ['managemeetingcommitmentinbox', 'meetingcommitmentinbox', 'meetingmarginnotes'])) {
    return new Set(['meeting-commitments']);
  }
  if (CORRECTION_LOWER_LAYER_FILES.has(lowered)) return new Set(['meeting-correction']);
  if (
    lowered === 'sources/applicationkit/meetingdetailreadmodels.swift'
    || lowered === 'sources/storagekit/meetingstore+meetingdetailobservation.swift'
  ) {
    return new Set(MEETING_FEATURES);
  }
  if (lowered === 'sources/applicationkit/composetranscript.swift') return new Set(['meeting-correction']);
  if (lowered.includes('meetingtranscriptcontent')) {
    return new Set(['meeting-audio', 'meeting-evidence', 'meeting-health', 'meeting-performance']);
  }
  if (lowered.includes('meetinggenerateddocumentpresentation')) {
    return new Set(['meeting-evidence', 'meeting-summary']);
  }
  if (lowered.includes('queryexpander')) return new Set(['ask', 'library', 'meeting-brief']);
  if (lowered.includes('micbleed')) return new Set(['recording-recovery', 'meeting-processing']);
  if (lowered.includes('stoprecording') || lowered.includes('startrecording')) {
    return new Set(['library', 'recording-recovery']);
  }
  if (lowered.includes('dictation')) return new Set(['dictation']);
  if (lowered.includes('subtitle') || lowered.includes('meetingexporter')) return new Set(['meeting-export']);
  if (lowered.includes('markdowndocument')) return new Set(['ask', 'meeting-export', 'meeting-summary']);
  if (lowered.includes('recap')) return new Set(['meeting-recap']);
  if (lowered.includes('insight')) return new Set(['insights']);
  if (hasAnyToken(lowered, ['ask', 'brief'])) return new Set(['ask', 'meeting-brief', 'menu-bar-brief']);
  if (hasAnyToken(lowered, ['recording', 'capture', 'postcapture'])) {
    return new Set(['library', 'recording-recovery', 'settings-audio']);
  }
  if (hasAnyToken(lowered, ['playback', 'waveform', 'audio'])) {
    return new Set(['meeting-audio', 'settings-audio']);
  }
  if (lowered.includes('companion')) {
    return new Set(['ask', 'meeting-correction', 'meeting-processing']);
  }
  if (hasAnyToken(lowered, ['summary', 'summaries', 'intelligence'])) {
    return new Set(['ask', 'meeting-processing']);
  }
  if (hasAnyToken(lowered, ['voice', 'speaker', 'person'])) {
    return new Set(['meeting-naming', 'meeting-health', 'settings-voice', 'onboarding']);
  }
  if (lowered.includes('sync')) return new Set(['settings-data']);
  return new Set();
}

function isPlainObject(value) {
  return Boolean(value && typeof value === 'object' && !Array.isArray(value));
}

export function catalogEnglish(text) {
  const catalog = JSON.parse(text);
  if (!isPlainObject(catalog) || !isPlainObject(catalog.strings)) {
    throw new RangeError('Invalid string catalog');
  }
  const values = Object.create(null);
  for (const [key, entry] of Object.entries(catalog.strings)) {
    let english = entry;
    for (const field of ['localizations', 'en']) {
      if (!isPlainObject(english)) {
        throw new RangeError('Invalid English localization');
      }
      english = Object.prototype.hasOwnProperty.call(english, field) ? english[field] : {};
    }
    if (!isPlainObject(english)) {
      throw new RangeError('Invalid English localization');
    }
    if ('variations' in english || 'substitutions' in english) {
      values[key] = null;
      continue;
    }
    const unit = Object.prototype.hasOwnProperty.call(english, 'stringUnit') ? english.stringUnit : {};
    if (!isPlainObject(unit)) {
      throw new RangeError('Invalid English string unit');
    }
    const value = Object.prototype.hasOwnProperty.call(unit, 'value') ? unit.value : null;
    if (value !== null && typeof value !== 'string') {
      throw new RangeError('Invalid English string value');
    }
    values[key] = !SHIPPED_STATES.has(unit.state) ? null : value === null ? key : value;
  }
  return values;
}

export function swiftLiteral(text) {
  return text.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\n/g, '\\n');
}

export function copyTests(changedKeys, root) {
  const needles = new Set();
  for (const key of changedKeys) {
    const parts = key
      .split(PLACEHOLDER)
      .map((part) => part.trim())
      .filter((part) => part.length >= 12)
      .map((part) => swiftLiteral(part));
    if (parts.length > 0) {
      for (const part of parts) needles.add(part);
    } else {
      needles.add(`"${swiftLiteral(key)}"`);
    }
  }
  const needleList = [...needles];
  const selected = new Set();
  const helpers = new Set();
  for (const source of listFiles(join(root, 'Tests/PortavozUITests'), (name) => name.endsWith('UITests.swift'))) {
    const text = readUtf8(source);
    const spans = functionSpans(text);
    const stem = basename(source, '.swift');
    const lines = splitLines(text);
    for (let index = 0; index < lines.length; index += 1) {
      const line = lines[index];
      if (!needleList.some((needle) => line.includes(needle))) continue;
      const name = enclosingFunction(spans, index + 1);
      const selector = name ? testId(stem, name) : null;
      if (name === null) {
        const relPath = relative(root, source).split('\\').join('/');
        for (const item of testsForUITestFile(relPath)) selected.add(item);
      } else if (PR_TEST_SET.has(selector)) {
        selected.add(selector);
      } else if (!name.startsWith('test')) {
        helpers.add(name);
      }
    }
  }
  for (const item of testsUsing(helpers, root)) selected.add(item);
  return selected;
}

const SEED_FIXTURE_FILES = new Set([
  'AppServices+UITestFixtures.swift',
  'AppServices+LiveAssistUITestFixture.swift',
  'AppServices+StorageComposition.swift',
  'AppServices+AskTopicMemoryUITestFixture.swift',
  'UITestDefaults.swift',
]);

export function selectPaths(
  paths,
  {
    catalogChanges: catalogChangedKeys = null,
    root = null,
    dependencyChanges: changedPins = null,
    uiChanges = null,
  } = {},
) {
  const selected = new Map();
  const addSelected = (items) => {
    for (const item of items) {
      selected.set(item, (selected.get(item) ?? 0) + 1);
    }
  };
  const first = new Set();
  const consumers = new Set();
  const reasons = [];
  let interruptionControls = false;
  let scopeUnknown = false;

  const effectiveRoot = root ?? REPO_ROOT;

  const unknown = (reason) => {
    scopeUnknown = true;
    addSelected(CONSERVATIVE_TESTS);
    for (const item of HARNESS_SELF_TESTS) first.add(item);
    reasons.push(`scope-unknown: ${reason}`);
  };

  const helpersChanged = (filePath) => {
    const change = uiChanges && Object.prototype.hasOwnProperty.call(uiChanges, filePath)
      ? uiChanges[filePath]
      : null;
    const names = change
      ? [...change.functions].filter((name) => !name.startsWith('test'))
      : [];
    const found = names.length > 0 ? testsUsing(names, effectiveRoot) : new Set();
    for (const item of found) consumers.add(item);
    return found.size > 0 || names.length === 0;
  };

  for (const rawPath of paths) {
    const path = rawPath.trim().replace(/^\.\//, '');
    if (!path) continue;
    interruptionControls = interruptionControls || requiresInterruptionControls(path);

    if (path === 'Package.resolved') {
      addSelected(SMOKE_TESTS);
      if (changedPins === null) {
        unknown(`${path}: changed pins unknown`);
        continue;
      }
      const pinSet = new Set(changedPins);
      const unmapped = [...pinSet]
        .filter((pin) => !Object.prototype.hasOwnProperty.call(DEPENDENCY_FEATURES, pin))
        .sort(compareStrings);
      if (unmapped.length > 0) {
        unknown(`${path}: no owner for ${unmapped.join(', ')}`);
      }
      const owned = [...pinSet]
        .filter((pin) => Object.prototype.hasOwnProperty.call(DEPENDENCY_FEATURES, pin))
        .sort(compareStrings);
      const ownedFeatures = [];
      for (const dependency of owned) {
        for (const feature of DEPENDENCY_FEATURES[dependency]) ownedFeatures.push(feature);
      }
      addSelected(featureTests(ownedFeatures));
      reasons.push(`${path}: canaries and owners of ${owned.join(', ') || 'no changed pin'}`);
      continue;
    }

    if (path === 'Package.swift') {
      unknown(`${path}: a manifest change has no known owner`);
      continue;
    }

    if (path === CATALOG) {
      if (catalogChangedKeys === null) {
        unknown(`${path}: changed keys unknown`);
        continue;
      }
      const keySet = new Set(catalogChangedKeys);
      if (keySet.size > 0) {
        addSelected(copyTests(keySet, effectiveRoot));
        addSelected(SMOKE_TESTS);
        reasons.push(`${path}: journeys quoting ${keySet.size} changed English strings`);
      }
      continue;
    }

    if (HARNESS_FILES.has(path) || path.startsWith(INTERRUPTION_FIXTURE_PREFIX)) {
      addSelected(CONSERVATIVE_TESTS);
      for (const item of HARNESS_SELF_TESTS) first.add(item);
      helpersChanged(path);
      if (path.startsWith('Sources/portavoz-app/')) {
        addSelected(featureTests(appFeatures(basename(path))));
      }
      reasons.push(`${path}: canaries and harness self-test`);
      continue;
    }

    if (path === 'Sources/portavoz-app/MeetingDetailPageLayout.swift') {
      addSelected(featureTests(MEETING_DETAIL_LAYOUT_FEATURES));
      addSelected(MEETING_DETAIL_EXTRA_JOURNEYS.filter((test) => PR_TEST_SET.has(test)));
      reasons.push(`${path}: journeys that open a meeting`);
      continue;
    }

    if (APUNTADOR_LEAK_EVIDENCE_FILES.has(path)) {
      addSelected(SMOKE_TESTS);
      reasons.push(`${path}: benchmark owner, canaries only`);
      continue;
    }

    if (
      path === 'Fixtures/ApuntadorWeb/public-local-v1.json'
      || path === 'Tests/PortavozUITests/ApuntadorWebFixtureSupport.swift'
    ) {
      addSelected([testId('LibraryUITests', 'testAskConversationAnswersAndSeeksToExactCitation')]);
      reasons.push(`${path}: deterministic Web Ask journey`);
      continue;
    }

    if (
      path === 'Fixtures/LiveAssistValidation/public-bilingual-v1.json'
      || path === 'docs/evidence/live-assist-validation-budget.json'
    ) {
      addSelected(featureTests(['live-assist']));
      reasons.push(`${path}: live-assistance evidence journey`);
      continue;
    }

    if (path === 'Tests/Support/MeetingBundleFixture.swift') {
      addSelected(featureTests(['audio-imports']));
      reasons.push(`${path}: audio-imports`);
      continue;
    }

    if (path === 'Tests/PortavozUITests/FeatureUITestHandshakeSupport.swift') {
      addSelected(featureTests(['ask', 'settings-skills']));
      reasons.push(`${path}: Ask and Skills handshake contracts`);
      continue;
    }

    const name = uiTestClass(path);
    const change = uiChanges && Object.prototype.hasOwnProperty.call(uiChanges, path)
      ? uiChanges[path]
      : null;
    if (name !== null && change !== null) {
      const methods = new Set(
        [...change.functions]
          .filter((method) => method.startsWith('test'))
          .map((method) => testId(name, method)),
      );
      const inCatalog = [...methods].filter((item) => ALL_TEST_SET.has(item));
      for (const item of inCatalog) first.add(item);
      addSelected(inCatalog);
      addSelected(SMOKE_TESTS);
      const traced = helpersChanged(path);
      reasons.push(`${path}: ${methods.size} edited methods, helper consumers and canaries`);
      if ([...methods].some((item) => !ALL_TEST_SET.has(item))) {
        reasons.push(`${path}: edited methods outside the catalog's runs need their own run`);
      }
      const touchedLifecycle = [...change.functions].some((fn) => XCTEST_LIFECYCLE.has(fn));
      if (traced && !change.outsideFunctions && !touchedLifecycle) {
        continue;
      }
    }

    const changedUITests = testsForUITestFile(path);
    if (changedUITests.size > 0) {
      for (const item of changedUITests) first.add(item);
      addSelected(changedUITests);
      addSelected(SMOKE_TESTS);
      reasons.push(`${path}: changed UI-test contract and canaries`);
      continue;
    }

    if (path.startsWith('Sources/portavoz-app/') && path.endsWith('.swift')) {
      const fileName = basename(path);
      if (SEED_FIXTURE_FILES.has(fileName)) {
        unknown(`${path}: a seed fixture has no known owner`);
        continue;
      }
      const features = appFeatures(fileName);
      if (features.size === 0) {
        addSelected(SMOKE_TESTS);
        reasons.push(`${path}: unmapped app file smoke canaries`);
        continue;
      }
      addSelected(featureTests(features));
      reasons.push(`${path}: ${[...features].sort(compareStrings).join(', ')}`);
      continue;
    }

    if (
      NO_UI_PREFIXES.some((prefix) => path.startsWith(prefix))
      || NO_UI_FILES.has(path)
      || path.startsWith('.github/')
      || path.startsWith('scripts/')
    ) {
      continue;
    }

    if (path.startsWith('Sources/') && path.endsWith('.swift')) {
      const features = lowerLayerFeatures(path);
      if (features.size === 0) {
        addSelected(SMOKE_TESTS);
        reasons.push(`${path}: lower-layer smoke canaries`);
        continue;
      }
      addSelected(featureTests(features));
      reasons.push(`${path}: ${[...features].sort(compareStrings).join(', ')}`);
      continue;
    }

    if (path.startsWith('Sources/') && !path.startsWith('Sources/portavoz-app/')) {
      const features = lowerLayerFeatures(path);
      if (features.size > 0) {
        addSelected(featureTests(features));
        reasons.push(`${path}: ${[...features].sort(compareStrings).join(', ')}`);
        continue;
      }
    }

    unknown(`${path}: unknown executable impact`);
  }

  addSelected(consumers);
  const orderedTests = ALL_TESTS.filter((test) => selected.has(test));

  const rankOf = (test) => (first.has(test) ? 0 : consumers.has(test) ? 1 : 2);
  const priority = {};
  for (const test of orderedTests) {
    priority[test] = [rankOf(test), -selected.get(test)];
  }

  return new Selection(
    orderedTests,
    orderedTests.length > 0 ? SELECTION_LOCALES : [],
    [...new Set(reasons)],
    {
      interruptionControls,
      scopeUnknown,
      priority,
    },
  );
}

export function runtimeBudgetKey(selector) {
  return `${selector.split('/').slice(1).join('/')}()`;
}

export function hostedSeconds(root) {
  const ceilings = JSON.parse(
    readUtf8(join(root, 'docs/evidence/ui-test-runtime-budget.json')),
  );
  const hosted = JSON.parse(
    readUtf8(join(root, 'docs/evidence/ui-test-hosted-seconds.json')),
  );
  return { ...ceilings.testBudgetsSeconds, ...hosted.hostedSeconds };
}

export function featureTier(test) {
  let best = 2;
  for (const [feature, tests] of Object.entries(FEATURE_TESTS)) {
    if (tests.includes(test)) {
      const tier = Object.prototype.hasOwnProperty.call(FEATURE_TIERS, feature)
        ? FEATURE_TIERS[feature]
        : 2;
      if (tier < best) best = tier;
    }
  }
  return best;
}

export function caseSeconds(test, seconds) {
  const key = runtimeBudgetKey(test);
  const measured = Object.hasOwn(seconds, key) ? seconds[key] : undefined;
  // A missing runtime must stop the fit, as Python's KeyError did; NaN would pass every comparison.
  if (!Number.isFinite(measured)) throw new RangeError(`no runtime evidence for ${test}`);
  return measured + UI_TEST_OVERHEAD_PER_TEST_SECONDS;
}

export function requireCanariesFit(seconds, budget) {
  const used = UI_TEST_OVERHEAD_SECONDS
    + SMOKE_TESTS.reduce((sum, test) => sum + caseSeconds(test, seconds), 0);
  if (used > budget) {
    throw new RangeError(`the canaries need ${pythonFixed(used, 0)} s against a budget of ${pythonFixed(budget, 0)} s`);
  }
}

export function rankedCandidates(selection, seconds, { featureTierFn = featureTier } = {}) {
  const candidates = selection.tests.filter((test) => !SMOKE_TEST_SET.has(test));
  return Object.freeze(
    candidates.sort((left, right) => {
      const [lRank, lWeight] = selection.priority[left] ?? [2, 0];
      const [rRank, rWeight] = selection.priority[right] ?? [2, 0];
      if (lRank !== rRank) return lRank - rRank;
      if (lWeight !== rWeight) return lWeight - rWeight;
      const lTier = featureTierFn(left);
      const rTier = featureTierFn(right);
      if (lTier !== rTier) return lTier - rTier;
      const lSecs = caseSeconds(left, seconds);
      const rSecs = caseSeconds(right, seconds);
      if (lSecs !== rSecs) return lSecs - rSecs;
      return compareStrings(left, right);
    }),
  );
}

export function fitRanked(tests, ranked, seconds, budget) {
  const rankedSet = new Set(ranked);
  const chosen = tests.filter((test) => !rankedSet.has(test));
  let used = UI_TEST_OVERHEAD_SECONDS
    + chosen.reduce((sum, test) => sum + caseSeconds(test, seconds), 0);
  const cut = [];
  for (const test of ranked) {
    const cost = caseSeconds(test, seconds);
    if (used + cost <= budget) {
      chosen.push(test);
      used += cost;
    } else {
      cut.push(test);
    }
  }
  const chosenSet = new Set(chosen);
  return [
    Object.freeze(ALL_TESTS.filter((test) => chosenSet.has(test))),
    Object.freeze(cut),
  ];
}

export function rankForJob(selection, seconds, options) {
  if (selection.tests.length === 0) return selection;
  requireCanariesFit(seconds, UI_TEST_BUDGET_SECONDS);
  const chosen = new Set([...SMOKE_TESTS, ...selection.tests]);
  return selection.with({
    tests: ALL_TESTS.filter((test) => chosen.has(test)),
    ranked: rankedCandidates(selection, seconds, options),
  });
}

export function applyBudget(
  selection,
  seconds,
  budget = UI_TEST_BUDGET_SECONDS,
  options,
) {
  if (selection.tests.length === 0) return selection;
  requireCanariesFit(seconds, budget);
  const ranked = rankedCandidates(selection, seconds, options);
  const [tests, cut] = fitRanked([...SMOKE_TESTS, ...ranked], ranked, seconds, budget);
  return selection.with({ tests, cut });
}

// The branch a stack finally enters.
export const DEFAULT_BRANCH_REF = 'refs/remotes/origin/main';

export function mergeRoot(first, second, { cwd = process.cwd() } = {}) {
  const lines = (...args) => splitLines(runGit(['merge-base', ...args], { cwd, timeoutMs: 10_000 }));
  let roots = lines('--all', first, second);
  if (roots.length > 1) {
    roots = lines('--octopus', ...roots);
  }
  if (roots.length !== 1) {
    throw new RangeError(`no single merge base between ${first} and ${second}`);
  }
  return roots[0];
}

export function stackedSelection(own, cumulative) {
  const chosen = new Set([...own.tests, ...cumulative.tests]);
  const priority = {};
  for (const [test, [rank, weight]] of Object.entries(cumulative.priority)) {
    priority[test] = [rank + 3, weight];
  }
  for (const [test, tuple] of Object.entries(own.priority)) {
    priority[test] = tuple;
  }
  return cumulative.with({
    tests: ALL_TESTS.filter((test) => chosen.has(test)),
    locales: chosen.size > 0 ? SELECTION_LOCALES : [],
    reasons: [...new Set([...own.reasons, ...cumulative.reasons])],
    interruptionControls: own.interruptionControls || cumulative.interruptionControls,
    scopeUnknown: own.scopeUnknown || cumulative.scopeUnknown,
    priority,
  });
}

export function changedPaths(base, head, { cwd = process.cwd() } = {}) {
  return splitLines(
    runGit(['diff', '--name-only', '--diff-filter=ACDMRTUXB', base, head, '--'], { cwd }),
  );
}

export function catalogChanges(base, head, root) {
  try {
    const before = runGit(['show', `${base}:${CATALOG}`], { cwd: root });
    const after = head === null || head === undefined
      ? readUtf8(join(root, CATALOG))
      : runGit(['show', `${head}:${CATALOG}`], { cwd: root });
    const oldValues = catalogEnglish(before);
    const newValues = catalogEnglish(after);
    const changed = new Set();
    const keys = new Set([...Object.keys(oldValues), ...Object.keys(newValues)]);
    for (const key of keys) {
      const sides = [];
      if (key in oldValues) sides.push(oldValues[key]);
      if (key in newValues) sides.push(newValues[key]);
      if (sides.length === 2 && sides[0] === sides[1]) continue;
      if (sides.includes(null)) return null;
      changed.add(key);
      for (const value of sides) {
        if (value) changed.add(value);
      }
    }
    return changed;
  } catch {
    return null;
  }
}

export function resolvedPins(text) {
  const parsed = JSON.parse(text);
  const pins = parsed.pins;
  if (!Array.isArray(pins)) throw new TypeError('Invalid Package.resolved pins');
  const mapping = Object.create(null);
  for (const pin of pins) {
    // Python's KeyError made a pin without identity or revision unreadable.
    if (!Object.hasOwn(pin ?? {}, 'identity') || !Object.hasOwn(pin.state ?? {}, 'revision')) {
      throw new TypeError('Invalid Package.resolved pin');
    }
    mapping[pin.identity] = pin.state.revision;
  }
  return mapping;
}

export function dependencyChanges(base, head, root) {
  try {
    const before = runGit(['show', `${base}:Package.resolved`], { cwd: root });
    const after = head === null || head === undefined
      ? readUtf8(join(root, 'Package.resolved'))
      : runGit(['show', `${head}:Package.resolved`], { cwd: root });
    const oldPins = resolvedPins(before);
    const newPins = resolvedPins(after);
    const names = new Set([...Object.keys(oldPins), ...Object.keys(newPins)]);
    const changed = new Set();
    for (const name of names) {
      if (oldPins[name] !== newPins[name]) changed.add(name);
    }
    return changed;
  } catch {
    return null;
  }
}

export function workingTreePaths(base, { cwd = process.cwd() } = {}) {
  const workingTree = splitLines(
    runGit(['diff', '--name-only', '--diff-filter=ACDMRTUXB', base, '--'], { cwd }),
  );
  const staged = splitLines(
    runGit(['diff', '--cached', '--name-only', '--diff-filter=ACDMRTUXB', base, '--'], { cwd }),
  );
  const untracked = splitLines(
    runGit(['ls-files', '--others', '--exclude-standard'], { cwd }),
  );
  return [...new Set([...workingTree, ...staged, ...untracked])];
}

export function discoveredTestCatalog(root) {
  const discovered = new Set();
  for (const source of listFiles(join(root, 'Tests/PortavozUITests'), (name) => name.endsWith('UITests.swift'))) {
    const content = readUtf8(source);
    const classMatch = content.match(/final class\s+(\w+UITests)\s*:/);
    if (!classMatch) continue;
    for (const match of content.matchAll(/func\s+(test\w+)\s*\(/g)) {
      discovered.add(testId(classMatch[1], match[1]));
    }
  }
  return discovered;
}

export function fullSuiteTotalError(budget, caseCount) {
  const qualified = budget.qualifiedCandidate || {};
  const rate = (qualified.englishTestDurationSeconds || 0) / Math.max(qualified.caseCount || 0, 1);
  const total = (budget.fullSuite || {}).maximumTestDurationSecondsPerLocale || 0;
  const required = caseCount * rate;
  if (total < required) {
    return `full-suite total ${total}s is below ${caseCount} cases at the qualified ${pythonFixed(rate, 2)}s per case (${pythonFixed(required, 0)}s)`;
  }
  return null;
}

export function validateCatalog(root, { runtimeBudgetRequired = true, overrides = {} } = {}) {
  const featureTestsMap = overrides.FEATURE_TESTS ?? FEATURE_TESTS;
  const allTests = overrides.ALL_TESTS ?? ALL_TESTS;
  const allFeatures = new Set(overrides.ALL_FEATURES ?? ALL_FEATURES);
  const nightlyOnly = new Set(overrides.NIGHTLY_ONLY_TESTS ?? NIGHTLY_ONLY_TESTS);
  const onDemand = new Set(overrides.ON_DEMAND_TESTS ?? ON_DEMAND_TESTS);
  const smokeTests = overrides.SMOKE_TESTS ?? SMOKE_TESTS;
  const harnessSelfTests = overrides.HARNESS_SELF_TESTS ?? HARNESS_SELF_TESTS;
  const featureTiers = overrides.FEATURE_TIERS ?? FEATURE_TIERS;
  const dependencyFeatures = overrides.DEPENDENCY_FEATURES ?? DEPENDENCY_FEATURES;
  const featureSourceSentinels = overrides.FEATURE_SOURCE_SENTINELS ?? FEATURE_SOURCE_SENTINELS;
  const retiredDuplicates = new Set(overrides.RETIRED_DUPLICATE_TESTS ?? RETIRED_DUPLICATE_TESTS);
  const noUIFiles = new Set(overrides.NO_UI_FILES ?? NO_UI_FILES);

  const allTestsSet = new Set(allTests);
  const expected = new Set([...allTestsSet, ...onDemand]);
  const discovered = discoveredTestCatalog(root);
  const missing = [...discovered].filter((t) => !expected.has(t)).sort(compareStrings);
  const stale = [...expected].filter((t) => !discovered.has(t)).sort(compareStrings);
  const duplicates = Object.entries(featureTestsMap)
    .filter(([, tests]) => tests.length !== new Set(tests).size)
    .map(([feature]) => feature)
    .sort(compareStrings);
  const emptyScopes = Object.entries(featureTestsMap)
    .filter(([, tests]) => tests.length === 0)
    .map(([feature]) => feature)
    .sort(compareStrings);
  const retired = [...discovered].filter((t) => retiredDuplicates.has(t)).sort(compareStrings);
  const onDemandOverlap = [...allTestsSet].filter((t) => onDemand.has(t)).sort(compareStrings);
  const smokeAndSelf = new Set([...smokeTests, ...harnessSelfTests]);
  const smokeErrors = [...smokeAndSelf].filter((t) => !allTestsSet.has(t)).sort(compareStrings);
  smokeErrors.push(...[...new Set(smokeTests)].filter((t) => nightlyOnly.has(t)).sort(compareStrings));
  if (smokeTests.length !== new Set(smokeTests).size) {
    smokeErrors.push('duplicate smoke canary');
  }
  const tierErrors = Object.keys(featureTiers).filter((f) => !allFeatures.has(f)).sort(compareStrings);

  const lockPath = join(root, 'Package.resolved');
  const pins = isFile(lockPath)
    ? new Set(Object.keys(resolvedPins(readUtf8(lockPath))))
    : new Set(Object.keys(dependencyFeatures));
  const dependencyErrors = Object.keys(dependencyFeatures)
    .filter((dep) => !pins.has(dep))
    .sort(compareStrings);
  const missingDepFeatures = [];
  for (const features of Object.values(dependencyFeatures)) {
    for (const feature of features) {
      if (!allFeatures.has(feature)) missingDepFeatures.push(feature);
    }
  }
  dependencyErrors.push(...missingDepFeatures.sort(compareStrings));

  const sentinelKeys = new Set(Object.keys(featureSourceSentinels));
  const sentinelMismatch = [
    ...[...allFeatures].filter((f) => !sentinelKeys.has(f)),
    ...[...sentinelKeys].filter((f) => !allFeatures.has(f)),
  ].sort(compareStrings);

  const orphanScopes = [];
  for (const [feature, relPath] of Object.entries(featureSourceSentinels)) {
    const sourcePath = join(root, relPath);
    if (!isFile(sourcePath)) {
      orphanScopes.push(`${feature} (missing ${relPath})`);
      continue;
    }
    const mapped = appFeatures(basename(sourcePath));
    if (!mapped.has(feature)) {
      orphanScopes.push(`${feature} (${relPath})`);
    }
  }

  // A no-UI fixture must stay unreachable from the app and its UI tests.
  const noUIFixtureDirs = [...new Set(
    [...noUIFiles]
      .filter((p) => p.startsWith('Fixtures/'))
      .map((p) => p.slice(0, p.lastIndexOf('/'))),
  )].sort(compareStrings);
  const reachableFixtures = [];
  for (const tree of ['Sources', 'Tests/PortavozUITests']) {
    for (const source of listFiles(join(root, tree), (name) => name.endsWith('.swift'), true)) {
      const relPath = relative(root, source).split('\\').join('/');
      if (NO_UI_PREFIXES.some((prefix) => relPath.startsWith(prefix))) continue;
      const text = readUtf8(source);
      for (const directory of noUIFixtureDirs) {
        const token = directory.slice(directory.indexOf('/') + 1);
        if (text.includes(token)) {
          reachableFixtures.push(`${directory} (${relPath})`);
        }
      }
    }
  }

  const runtimeBudgetErrors = [];
  if (runtimeBudgetRequired) {
    const budgetPath = join(root, 'docs/evidence/ui-test-runtime-budget.json');
    if (!isFile(budgetPath)) {
      runtimeBudgetErrors.push('missing docs/evidence/ui-test-runtime-budget.json');
    } else {
      const budget = JSON.parse(readUtf8(budgetPath));
      const runtimeIds = new Set(Object.keys(budget.testBudgetsSeconds || {}));
      const expectedRuntimeIds = new Set(allTests.map(runtimeBudgetKey));
      const missingBudgets = [...expectedRuntimeIds].filter((id) => !runtimeIds.has(id)).sort(compareStrings);
      const staleBudgets = [...runtimeIds].filter((id) => !expectedRuntimeIds.has(id)).sort(compareStrings);
      const budgetCount = budget.catalog?.expectedCaseCount;
      if (missingBudgets.length > 0) {
        runtimeBudgetErrors.push(`tests without runtime budget: ${missingBudgets.join(', ')}`);
      }
      if (staleBudgets.length > 0) {
        runtimeBudgetErrors.push(`stale runtime budgets: ${staleBudgets.join(', ')}`);
      }
      if (budgetCount !== allTests.length) {
        runtimeBudgetErrors.push(`runtime budget count ${JSON.stringify(budgetCount)} != ${allTests.length}`);
      }
      const totalError = fullSuiteTotalError(budget, allTests.length);
      if (totalError !== null) runtimeBudgetErrors.push(totalError);
    }

    const onDemandPath = join(root, 'docs/evidence/ui-test-on-demand-runtime-budget.json');
    const onDemandIds = isFile(onDemandPath)
      ? new Set(Object.keys(JSON.parse(readUtf8(onDemandPath)).testBudgetsSeconds || {}))
      : new Set();
    const expectedOnDemandIds = new Set([...onDemand].map(runtimeBudgetKey));
    const onDemandMatches = onDemandIds.size === expectedOnDemandIds.size
      && [...onDemandIds].every((id) => expectedOnDemandIds.has(id));
    if (!onDemandMatches) {
      runtimeBudgetErrors.push('on-demand runtime budgets do not match their catalog');
    }
  }

  const details = [];
  if (missing.length > 0) details.push(`unscoped tests: ${missing.join(', ')}`);
  if (stale.length > 0) details.push(`stale selectors: ${stale.join(', ')}`);
  if (duplicates.length > 0) details.push(`duplicate selectors inside scopes: ${duplicates.join(', ')}`);
  if (emptyScopes.length > 0) details.push(`empty feature scopes: ${emptyScopes.join(', ')}`);
  if (retired.length > 0) details.push(`known duplicate tests returned: ${retired.join(', ')}`);
  if (onDemandOverlap.length > 0) details.push(`on-demand tests in hosted catalog: ${onDemandOverlap.join(', ')}`);
  if (sentinelMismatch.length > 0) details.push(`feature/source sentinel mismatch: ${sentinelMismatch.join(', ')}`);
  if (orphanScopes.length > 0) details.push(`orphan feature scopes: ${orphanScopes.join(', ')}`);
  if (reachableFixtures.length > 0) {
    details.push(`no-UI fixtures reachable from UI sources: ${reachableFixtures.join(', ')}`);
  }
  details.push(...runtimeBudgetErrors);
  if (tierErrors.length > 0) details.push(`tiers for features that do not exist: ${tierErrors.join(', ')}`);
  if (smokeErrors.length > 0) details.push(`smoke canaries outside the catalog: ${smokeErrors.join(', ')}`);
  if (dependencyErrors.length > 0) {
    details.push(`dependency owners that do not exist: ${dependencyErrors.join(', ')}`);
  }
  if (details.length > 0) {
    throw new Error(`UI-test scope catalog is stale; ${details.join('; ')}`);
  }
}

export function shardTests(root, index, count) {
  if (!(index >= 1 && index <= count)) {
    throw new RangeError('a shard must be K/N with 1 <= K <= N');
  }
  const seconds = hostedSeconds(root);
  const costs = new Map(ALL_TESTS.map((test) => [test, caseSeconds(test, seconds)]));
  const loads = new Array(count).fill(0.0);
  const owners = new Map();
  const ordered = [...ALL_TESTS].sort((left, right) => {
    const lCost = costs.get(left);
    const rCost = costs.get(right);
    if (lCost !== rCost) return rCost - lCost;
    return compareStrings(left, right);
  });
  for (const test of ordered) {
    let bestShard = 0;
    for (let candidate = 1; candidate < count; candidate += 1) {
      if (loads[candidate] < loads[bestShard]) bestShard = candidate;
    }
    owners.set(test, bestShard);
    loads[bestShard] += costs.get(test);
  }
  return Object.freeze(ALL_TESTS.filter((test) => owners.get(test) === index - 1));
}

export function boundedSummary(reasons) {
  if (!reasons || reasons.length === 0) return 'no UI-impacting paths';
  const fullSummary = reasons.join('; ');
  if (Buffer.byteLength(fullSummary, 'utf8') <= MAX_SUMMARY_BYTES) return fullSummary;

  const digest = createHash('sha256').update(fullSummary, 'utf8').digest('hex');
  let kept = [];
  for (const reason of reasons) {
    const candidate = [...kept, reason];
    const omitted = reasons.length - candidate.length;
    const suffix = `; ... ${omitted} additional reason${omitted !== 1 ? 's' : ''} omitted`
      + `; full-summary-sha256=${digest}`;
    const rendered = candidate.join('; ') + suffix;
    if (Buffer.byteLength(rendered, 'utf8') > MAX_SUMMARY_BYTES) break;
    kept = candidate;
  }

  if (kept.length === 0) {
    return `${reasons.length} reasons omitted; full-summary-sha256=${digest}`;
  }
  const omitted = reasons.length - kept.length;
  return `${kept.join('; ')}; ... ${omitted} additional reason${omitted !== 1 ? 's' : ''}`
    + ` omitted; full-summary-sha256=${digest}`;
}

export function render(selection, outputFormat) {
  const tests = selection.tests.join(' ');
  const locales = selection.locales.join(' ');
  const summary = boundedSummary(selection.reasons);
  if (outputFormat === 'github') {
    return [
      `required=${selection.required ? 'true' : 'false'}`,
      `interruption_controls=${selection.interruptionControlsRequired ? 'true' : 'false'}`,
      `tests=${tests}`,
      `scope_unknown=${selection.scopeUnknown ? 'true' : 'false'}`,
      `deferred=${selection.deferredToNightly}`,
      `cut=${selection.cut.join(' ')}`,
      `ranked=${selection.ranked.join(' ')}`,
      `summary=${summary}`,
    ].join('\n');
  }
  if (outputFormat === 'shell') {
    return [
      `export UI_TEST_REQUIRED=${selection.required ? 'true' : 'false'}`,
      `export UI_TEST_INTERRUPTION_REQUIRED=${selection.interruptionControlsRequired ? 'true' : 'false'}`,
      `export UI_TESTS=${shellQuote(tests)}`,
      `export UI_TEST_LOCALES=${shellQuote(locales)}`,
      `export UI_TEST_SCOPE_SUMMARY=${shellQuote(summary)}`,
    ].join('\n');
  }
  if (!selection.required) return 'No UI tests required.';
  let output = `UI tests: ${selection.tests.length}/${ALL_TESTS.length}\n`
    + `Locales: ${locales}\n`
    + `Selectors:\n  ${selection.tests.join('\n  ')}\n`
    + `Reasons: ${summary}\n`
    + `Deferred to nightly: ${selection.deferredToNightly}`;
  if (selection.cut.length > 0) {
    output += `\nCut by the budget: ${selection.cut.length}\n  ${selection.cut.join('\n  ')}`;
  }
  return output;
}

export function diffSelection(base, head, root, paths = null, { cwd = process.cwd() } = {}) {
  const effectivePaths = paths ?? changedPaths(base, head, { cwd });
  const changes = effectivePaths.includes(CATALOG) ? catalogChanges(base, head, cwd) : null;
  const pinChanges = effectivePaths.includes('Package.resolved') ? dependencyChanges(base, head, cwd) : null;
  return selectPaths(effectivePaths, {
    catalogChanges: changes,
    root,
    dependencyChanges: pinChanges,
    uiChanges: uiTestChanges(base, head, cwd),
  });
}

export function helpText() {
  return [
    'Usage: ui_test_scope.mjs [options] [paths...]',
    '',
    'Options:',
    '  --base <rev>               Base Git revision',
    '  --head <rev>               Head Git revision (default: HEAD)',
    '  --pull-request-base <rev>  Diff from the merge base with this revision and with the default branch',
    '  --working-tree             Compare --base with the current index, working tree, and untracked files',
    '  --all                      Select every UI test in English',
    '  --shard <K/N>              With --all, select balanced shard K of N (for example 2/3)',
    '  --format <fmt>             Output format: human, github, shell (default: human)',
    '  --validate-catalog         Fail if a UI test lacks a selector',
    '  --budget                   Cut what does not fit a pull request\'s nominal test budget',
    '  --ranked                   Rank the candidates for the UI job to fit after its build',
    '  -h, --help                 Show this help message',
  ].join('\n');
}

function parseCliArgs(argv) {
  const { values, positionals } = parseArgs({
    args: argv,
    strict: true,
    allowPositionals: true,
    options: {
      base: { type: 'string' },
      head: { type: 'string', default: 'HEAD' },
      'pull-request-base': { type: 'string' },
      'working-tree': { type: 'boolean', default: false },
      all: { type: 'boolean', default: false },
      shard: { type: 'string' },
      format: { type: 'string', default: 'human' },
      'validate-catalog': { type: 'boolean', default: false },
      budget: { type: 'boolean', default: false },
      ranked: { type: 'boolean', default: false },
      help: { type: 'boolean', short: 'h', default: false },
    },
  });
  if (!['human', 'github', 'shell'].includes(values.format)) {
    throw new TypeError(`invalid --format: ${values.format}`);
  }
  return { values, positionals };
}

export function main(
  argv = process.argv.slice(2),
  {
    writeStdout = (text) => process.stdout.write(`${text}\n`),
    writeStderr = (text) => process.stderr.write(`${text}\n`),
    cwd = process.cwd(),
  } = {},
) {
  let values;
  let positionals;
  try {
    ({ values, positionals } = parseCliArgs(argv));
  } catch (error) {
    writeStderr(error.message);
    return 2;
  }
  if (values.help) {
    writeStdout(helpText());
    return 0;
  }

  const root = REPO_ROOT;
  if (values['validate-catalog']) {
    validateCatalog(root);
    if (positionals.length === 0 && !values.base && !values.all) {
      writeStdout(`UI-test scope catalog is complete (${ALL_TESTS.length} tests).`);
      return 0;
    }
  }

  if (values.shard !== undefined && !values.all) {
    writeStderr('--shard requires --all.');
    return 2;
  }

  let selection;
  if (values.all && values.shard !== undefined) {
    const parts = values.shard.split('/');
    if (parts.length !== 2 || !/^-?\d+$/.test(parts[0]) || !/^-?\d+$/.test(parts[1])) {
      writeStderr(`Invalid --shard ${JSON.stringify(values.shard)}: expected K/N`);
      return 2;
    }
    const index = Number.parseInt(parts[0], 10);
    const count = Number.parseInt(parts[1], 10);
    let tests;
    try {
      tests = shardTests(root, index, count);
    } catch (error) {
      writeStderr(`Cannot select shard ${values.shard}: ${error.message}`);
      return 2;
    }
    selection = new Selection(tests, SELECTION_LOCALES, [`full-suite shard ${index}/${count}`]);
  } else if (values.all) {
    selection = new Selection(ALL_TESTS, SELECTION_LOCALES, ['explicit full-suite request'], {
      interruptionControls: true,
    });
  } else {
    if (values['pull-request-base']) {
      const head = values.head;
      let ownRoot;
      let defaultRoot;
      try {
        ownRoot = mergeRoot(values['pull-request-base'], head, { cwd });
        defaultRoot = mergeRoot(DEFAULT_BRANCH_REF, head, { cwd });
      } catch (error) {
        // A parent-branch diff alone would silently omit the parent's changes.
        writeStderr(`::error title=UI scope::cannot resolve the pull request's bases: ${error.message}`);
        return 2;
      }
      selection = diffSelection(defaultRoot, head, root, null, { cwd });
      if (ownRoot !== defaultRoot) {
        selection = stackedSelection(diffSelection(ownRoot, head, root, null, { cwd }), selection);
      }
    } else if (values['working-tree']) {
      if (!values.base) {
        writeStderr('--working-tree requires --base.');
        return 2;
      }
      selection = diffSelection(values.base, null, root, workingTreePaths(values.base, { cwd }), { cwd });
    } else if (values.base) {
      selection = diffSelection(values.base, values.head, root, null, { cwd });
    } else if (positionals.length > 0) {
      selection = selectPaths(positionals, { root });
    } else {
      writeStderr('Provide changed paths, --base, or --all.');
      return 2;
    }
    if (values.budget || values.ranked) {
      try {
        selection = values.budget
          ? applyBudget(selection, hostedSeconds(root))
          : rankForJob(selection, hostedSeconds(root));
      } catch (error) {
        writeStderr(`UI budget exceeded: ${error.message}`);
        return 2;
      }
    }
  }
  writeStdout(render(selection, values.format));
  return 0;
}

if (isEntryPoint(process.argv[1], THIS_FILE)) {
  // exitCode lets a piped stdout drain; process.exit can cut it short.
  process.exitCode = main();
}
