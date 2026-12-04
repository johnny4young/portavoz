#!/usr/bin/env node
// Classify hosted XCUITest evidence without treating runner speed as truth.

import { appendFileSync, mkdirSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

export const RECEIPT_KEYS = new Set([
  'budgetStatus',
  'budgetViolations',
  'buildDurationSeconds',
  'caseCount',
  'locale',
  'maximumSeconds',
  'measurementPolicy',
  'p50Seconds',
  'p95Seconds',
  'runtimeAdjustments',
  'schemaVersion',
  'selectorCount',
  'testDurationSeconds',
  'testWallDurationSeconds',
  'tests',
]);
export const TEST_KEYS = new Set(['durationSeconds', 'identifier', 'result']);
export const ADJUSTMENT_KEYS = new Set([
  'attributedDurationSeconds',
  'excludedHarnessSeconds',
  'excludedPostTeardownSeconds',
  'excludedPreSetupSeconds',
  'identifier',
  'reason',
  'reportedDurationSeconds',
]);
export const RECEIPT_SCHEMA_VERSION = 3;
export const MEASUREMENT_POLICY = 'xcresult-duration-with-activity-boundary-exclusions-v2';
export const HARNESS_NOISE_THRESHOLD_SECONDS = 1.0;
const CASE_RUNTIME_DRIFT_PATTERN =
  /^(?<identifier>[^:]+): [0-9]+(?:\.[0-9]+)?s > [0-9]+(?:\.[0-9]+)?s$/;
const SUITE_RUNTIME_DRIFT_PATTERNS = [
  /^full suite: [0-9]+(?:\.[0-9]+)?s > [0-9]+(?:\.[0-9]+)?s$/,
  /^full suite p95: [0-9]+(?:\.[0-9]+)?s > [0-9]+(?:\.[0-9]+)?s$/,
];
// Hosted evidence is English only; a Spanish pass is manual and non-gating.
export const SUPPORTED_LOCALES = Object.freeze(['en']);
const LANE_EVIDENCE_PATTERN =
  /^(?<locale>[A-Za-z_-]+?)-(?:runtime\.json|execution\.json|outcome\.txt)$/;
export const SUPPORTED_OUTCOMES = new Set(['success', 'failure', 'cancelled', 'skipped']);
export const EXECUTION_KEYS = new Set([
  'classification',
  'failureSignature',
  'locale',
  'logSHA256',
  'resultBundlePresent',
  'runtimeReceiptPresent',
  'schemaVersion',
  'selectorCount',
  'xcodebuildExitStatus',
]);
export const EXECUTION_SCHEMA_VERSION = 1;
export const EXECUTION_CLASSIFICATIONS = new Set([
  'completed',
  'evidence-failure',
  'known-host-infrastructure',
  'test-failure',
  'unclassified-failure',
]);
export const KNOWN_HOST_SIGNATURES = new Set(['automation-mode-timeout']);
const SHA256_PATTERN = /^[0-9a-f]{64}$/;
const FUNCTIONAL_RESULT_PATTERN = /^(?<identifier>[^:]+): result=(?<result>[A-Za-z]+)$/;

export class GateError extends Error {
  constructor(message) {
    super(message);
    this.name = 'GateError';
  }
}

export function finiteNonnegative(value) {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0;
}

function isPlainObject(value) {
  return Boolean(value && typeof value === 'object' && !Array.isArray(value));
}

function hasExactKeys(object, expectedKeys) {
  const keys = Object.keys(object);
  return keys.length === expectedKeys.size && keys.every((key) => expectedKeys.has(key));
}

function readStrictUtf8(path) {
  return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(readFileSync(path));
}

function parseJsonWithStrictInts(raw, intKeys) {
  const badInts = new Set();
  const parsed = JSON.parse(raw, (key, value, context) => {
    if (intKeys.has(key) && typeof value === 'number' && !/^-?\d+$/.test(context.source)) {
      badInts.add(key);
    }
    return value;
  });
  return { parsed, badInts };
}

export function isRuntimeDriftViolation(value, caseIdentifiersSet) {
  if (SUITE_RUNTIME_DRIFT_PATTERNS.some((pattern) => pattern.test(value))) {
    return true;
  }
  const caseMatch = CASE_RUNTIME_DRIFT_PATTERN.exec(value);
  if (caseMatch !== null) {
    return caseIdentifiersSet.has(caseMatch.groups.identifier);
  }
  return false;
}

export function isFunctionalResultViolation(value, casesByIdentifier) {
  const match = FUNCTIONAL_RESULT_PATTERN.exec(value);
  if (match === null) return false;
  const testCase = casesByIdentifier.get(match.groups.identifier);
  return Boolean(
    testCase
    && testCase.result === match.groups.result
    && testCase.result !== 'Passed',
  );
}

export function loadReceipt(path, expectedLocale) {
  let receipt;
  let badInts;
  try {
    ({ parsed: receipt, badInts } = parseJsonWithStrictInts(
      readStrictUtf8(path),
      new Set(['schemaVersion', 'caseCount', 'selectorCount']),
    ));
  } catch {
    throw new GateError(`${expectedLocale}: runtime receipt is unreadable`);
  }
  if (!isPlainObject(receipt) || !hasExactKeys(receipt, RECEIPT_KEYS)) {
    throw new GateError(`${expectedLocale}: runtime receipt shape differs`);
  }
  if (
    badInts.has('schemaVersion')
    || receipt.schemaVersion !== RECEIPT_SCHEMA_VERSION
    || receipt.measurementPolicy !== MEASUREMENT_POLICY
    || receipt.locale !== expectedLocale
  ) {
    throw new GateError(`${expectedLocale}: runtime receipt identity differs`);
  }
  const cases = receipt.tests;
  if (
    badInts.has('caseCount')
    || typeof receipt.caseCount !== 'number'
    || !Number.isInteger(receipt.caseCount)
    || receipt.caseCount <= 0
    || !Array.isArray(cases)
    || cases.length !== receipt.caseCount
  ) {
    throw new GateError(`${expectedLocale}: runtime receipt case count differs`);
  }
  for (const testCase of cases) {
    if (!isPlainObject(testCase) || !hasExactKeys(testCase, TEST_KEYS)) {
      throw new GateError(`${expectedLocale}: runtime test case shape differs`);
    }
    if (
      typeof testCase.identifier !== 'string'
      || !testCase.identifier
      || typeof testCase.result !== 'string'
      || !testCase.result
      || !finiteNonnegative(testCase.durationSeconds)
    ) {
      throw new GateError(`${expectedLocale}: runtime test case is invalid`);
    }
  }
  const testsByIdentifier = new Map(cases.map((testCase) => [testCase.identifier, testCase]));
  if (testsByIdentifier.size !== cases.length) {
    throw new GateError(`${expectedLocale}: runtime receipt repeats a test case`);
  }
  const adjustments = receipt.runtimeAdjustments;
  if (!Array.isArray(adjustments)) {
    throw new GateError(`${expectedLocale}: runtime adjustments are invalid`);
  }
  const adjustedIdentifiers = new Set();
  for (const adjustment of adjustments) {
    if (!isPlainObject(adjustment) || !hasExactKeys(adjustment, ADJUSTMENT_KEYS)) {
      throw new GateError(`${expectedLocale}: runtime adjustment shape differs`);
    }
    const identifier = adjustment.identifier;
    if (
      typeof identifier !== 'string'
      || !testsByIdentifier.has(identifier)
      || adjustedIdentifiers.has(identifier)
      || testsByIdentifier.get(identifier).result !== 'Passed'
      || adjustment.reason !== 'outside-test-activity-boundaries'
    ) {
      throw new GateError(`${expectedLocale}: runtime adjustment identity differs`);
    }
    const reported = adjustment.reportedDurationSeconds;
    const attributed = adjustment.attributedDurationSeconds;
    const excludedPreSetup = adjustment.excludedPreSetupSeconds;
    const excludedPostTeardown = adjustment.excludedPostTeardownSeconds;
    const excluded = adjustment.excludedHarnessSeconds;
    if (
      !finiteNonnegative(reported)
      || !finiteNonnegative(attributed)
      || !finiteNonnegative(excludedPreSetup)
      || !finiteNonnegative(excludedPostTeardown)
      || !finiteNonnegative(excluded)
      || attributed > reported
      || excluded < HARNESS_NOISE_THRESHOLD_SECONDS
      || Math.abs((reported - attributed) - excluded) > 0.002
      || Math.abs((excludedPreSetup + excludedPostTeardown) - excluded) > 0.003
      || Math.abs(testsByIdentifier.get(identifier).durationSeconds - attributed) > 0.002
    ) {
      throw new GateError(`${expectedLocale}: runtime adjustment values differ`);
    }
    adjustedIdentifiers.add(identifier);
  }
  for (const key of [
    'buildDurationSeconds',
    'maximumSeconds',
    'p50Seconds',
    'p95Seconds',
    'testDurationSeconds',
    'testWallDurationSeconds',
  ]) {
    if (!finiteNonnegative(receipt[key])) {
      throw new GateError(`${expectedLocale}: ${key} is invalid`);
    }
  }
  if (
    badInts.has('selectorCount')
    || typeof receipt.selectorCount !== 'number'
    || !Number.isInteger(receipt.selectorCount)
    || receipt.selectorCount < 0
  ) {
    throw new GateError(`${expectedLocale}: selector count is invalid`);
  }
  const violations = receipt.budgetViolations;
  if (
    (receipt.budgetStatus !== 'passed' && receipt.budgetStatus !== 'failed')
    || !Array.isArray(violations)
    || !violations.every((item) => typeof item === 'string' && item.length > 0)
    || (receipt.budgetStatus === 'passed') !== (violations.length === 0)
  ) {
    throw new GateError(`${expectedLocale}: runtime budget classification differs`);
  }
  const caseIdSet = new Set(testsByIdentifier.keys());
  const nonRuntimeViolations = violations.filter(
    (violation) =>
      !isRuntimeDriftViolation(violation, caseIdSet)
      && !isFunctionalResultViolation(violation, testsByIdentifier),
  );
  if (nonRuntimeViolations.length > 0) {
    throw new GateError(`${expectedLocale}: runtime receipt has evidence-contract violations`);
  }
  return receipt;
}

export function loadExecution(path, expectedLocale) {
  let execution;
  let badInts;
  try {
    ({ parsed: execution, badInts } = parseJsonWithStrictInts(
      readStrictUtf8(path),
      new Set(['schemaVersion', 'selectorCount', 'xcodebuildExitStatus']),
    ));
  } catch {
    throw new GateError(`${expectedLocale}: execution receipt is unreadable`);
  }
  if (!isPlainObject(execution) || !hasExactKeys(execution, EXECUTION_KEYS)) {
    throw new GateError(`${expectedLocale}: execution receipt shape differs`);
  }
  if (
    badInts.has('schemaVersion')
    || execution.schemaVersion !== EXECUTION_SCHEMA_VERSION
    || typeof execution.schemaVersion !== 'number'
    || !Number.isInteger(execution.schemaVersion)
    || execution.locale !== expectedLocale
    || typeof execution.classification !== 'string'
    || !EXECUTION_CLASSIFICATIONS.has(execution.classification)
    || (execution.failureSignature !== null && typeof execution.failureSignature !== 'string')
    || typeof execution.logSHA256 !== 'string'
    || !SHA256_PATTERN.test(execution.logSHA256)
    || typeof execution.resultBundlePresent !== 'boolean'
    || typeof execution.runtimeReceiptPresent !== 'boolean'
    || badInts.has('selectorCount')
    || typeof execution.selectorCount !== 'number'
    || !Number.isInteger(execution.selectorCount)
    || execution.selectorCount < 0
    || badInts.has('xcodebuildExitStatus')
    || typeof execution.xcodebuildExitStatus !== 'number'
    || !Number.isInteger(execution.xcodebuildExitStatus)
    || execution.xcodebuildExitStatus < 0
    || execution.xcodebuildExitStatus > 255
  ) {
    throw new GateError(`${expectedLocale}: execution receipt is invalid`);
  }

  const {
    classification,
    failureSignature: signature,
    xcodebuildExitStatus: exitStatus,
    resultBundlePresent: resultPresent,
    runtimeReceiptPresent: runtimePresent,
  } = execution;

  let valid;
  if (classification === 'completed') {
    valid = exitStatus === 0 && resultPresent && runtimePresent && signature === null;
  } else if (classification === 'evidence-failure') {
    // Present files are not necessarily usable evidence: an interrupted
    // worker can leave both artifacts and even restart with exit zero.
    // The producer also uses this state for malformed runtime receipts.
    valid = signature === null;
  } else if (classification === 'known-host-infrastructure') {
    valid = exitStatus > 0 && !runtimePresent && KNOWN_HOST_SIGNATURES.has(signature);
  } else if (classification === 'test-failure' || classification === 'unclassified-failure') {
    valid = exitStatus > 0 && signature === null;
    if (classification === 'test-failure') {
      valid = valid && runtimePresent;
    }
  } else {
    valid = false;
  }
  if (!valid) {
    throw new GateError(`${expectedLocale}: execution classification contradicts its evidence`);
  }
  return execution;
}

export function caseIdentifiers(cases) {
  if (!Array.isArray(cases) || !cases.every((testCase) => isPlainObject(testCase))) {
    return null;
  }
  return cases
    .map((testCase) => (testCase.identifier === undefined ? 'None' : String(testCase.identifier)))
    .sort();
}

function arraysEqual(left, right) {
  if (!Array.isArray(left) || !Array.isArray(right) || left.length !== right.length) {
    return false;
  }
  return left.every((item, index) => item === right[index]);
}

export function laneReceiptProblem(results, locale, sha, attempt) {
  let lane;
  let runtime;
  try {
    lane = JSON.parse(readStrictUtf8(join(results, `${locale}-lane.json`)));
    runtime = JSON.parse(readStrictUtf8(join(results, `${locale}-runtime.json`)));
  } catch {
    return `${locale}: evidence-contract: lane receipt is unreadable`;
  }
  if (!isPlainObject(lane) || !isPlainObject(runtime) || !isPlainObject(lane.selection)) {
    return `${locale}: evidence-contract: lane receipt shape differs`;
  }
  if (lane.sha !== sha) {
    return `${locale}: evidence-contract: lane receipt belongs to another head`;
  }
  if (String(lane.attempt) !== attempt) {
    return `${locale}: evidence-contract: lane receipt belongs to another attempt`;
  }
  const executed = caseIdentifiers(lane.executed);
  if (!executed || executed.length === 0) {
    return `${locale}: evidence-contract: lane receipt shows zero tests`;
  }
  if (!Array.isArray(lane.notExecuted) || lane.notExecuted.length !== 0) {
    return `${locale}: evidence-contract: lane receipt names selected tests that did not run`;
  }
  const selected = lane.selection.selected;
  if (!Array.isArray(selected) || selected.length !== executed.length) {
    return `${locale}: evidence-contract: lane receipt selected and executed different counts`;
  }
  if (!arraysEqual(executed, caseIdentifiers(runtime.tests))) {
    return `${locale}: evidence-contract: lane receipt disagrees with the runtime receipt`;
  }
  return null;
}

export function annotation(message) {
  return message.replace(/%/g, '%25').replace(/\r/g, '%0D').replace(/\n/g, '%0A');
}

export function classifyFailure(receipt) {
  if (receipt === null) return 'infrastructure-or-harness';
  if (receipt.tests.some((testCase) => testCase.result !== 'Passed')) {
    return 'product-or-test-regression';
  }
  if (receipt.budgetStatus === 'failed') return 'hosted-runtime-drift';
  return 'infrastructure-or-harness';
}

export function writeSummary(path, rows) {
  if (!path) return;
  mkdirSync(dirname(path), { recursive: true });
  const lines = [
    '## UI evidence\n\n',
    '| Locale | Step | Cases | Functional | Hosted runtime | Excluded harness stalls |\n',
    '| --- | --- | ---: | --- | --- | ---: |\n',
    ...rows.map((row) => `${row}\n`),
  ];
  appendFileSync(path, lines.join(''), 'utf8');
}

export function writeGithubOutputs(path, { verified, state }) {
  if (!path) return;
  appendFileSync(path, `verified=${verified ? 'true' : 'false'}\nstate=${state}\n`, 'utf8');
}

function parseCliArgs(argv) {
  const { values } = parseArgs({
    args: argv,
    strict: true,
    allowPositionals: false,
    options: {
      results: { type: 'string' },
      locales: { type: 'string' },
      'english-outcome': { type: 'string' },
      summary: { type: 'string' },
      'github-output': { type: 'string' },
      'head-sha': { type: 'string' },
      attempt: { type: 'string' },
    },
  });
  for (const required of ['results', 'locales', 'english-outcome']) {
    if (values[required] === undefined) {
      throw new TypeError(`missing required option --${required}`);
    }
  }
  return values;
}

export function main(argv = process.argv.slice(2)) {
  let values;
  try {
    values = parseCliArgs(argv);
  } catch (error) {
    console.error(error.message);
    return 2;
  }

  const selected = values.locales.trim().split(/\s+/).filter(Boolean);
  if (
    selected.length !== SUPPORTED_LOCALES.length
    || !selected.every((item, index) => item === SUPPORTED_LOCALES[index])
  ) {
    console.error('UI CI gate failed: unsupported selected locales.');
    return 2;
  }
  const outcomes = { en: values['english-outcome'] };
  if (Object.values(outcomes).some((outcome) => !SUPPORTED_OUTCOMES.has(outcome))) {
    console.error('UI CI gate failed: unsupported step outcome.');
    return 2;
  }

  const failures = [];
  const infrastructureAdvisories = [];
  const summaryRows = [];

  // A lane for any other locale means hosted evidence was widened.
  let entries = [];
  try {
    if (statSync(values.results).isDirectory()) {
      entries = readdirSync(values.results);
    }
  } catch {
    entries = [];
  }
  const straySet = new Set();
  for (const entryName of entries) {
    const match = LANE_EVIDENCE_PATTERN.exec(entryName);
    if (match !== null && !SUPPORTED_LOCALES.includes(match.groups.locale)) {
      straySet.add(match.groups.locale);
    }
  }
  for (const locale of [...straySet].sort()) {
    failures.push(`${locale}: unsupported locale lane produced hosted evidence`);
    summaryRows.push(`| ${locale} | - | - | unsupported locale | - | - |`);
  }

  for (const locale of selected) {
    const outcome = outcomes[locale];
    let execution = null;
    let executionError = null;
    try {
      execution = loadExecution(join(values.results, `${locale}-execution.json`), locale);
    } catch (error) {
      if (error instanceof GateError) {
        executionError = error.message;
      } else {
        throw error;
      }
    }

    let receipt = null;
    let receiptError = null;
    try {
      receipt = loadReceipt(join(values.results, `${locale}-runtime.json`), locale);
    } catch (error) {
      if (error instanceof GateError) {
        receiptError = error.message;
      } else {
        throw error;
      }
    }

    if (executionError !== null) {
      failures.push(`${locale}: evidence-contract: ${executionError}`);
      summaryRows.push(
        `| ${locale} | ${outcome} | ${receipt ? receipt.caseCount : '-'} | `
          + 'evidence-contract | unavailable | - |',
      );
      continue;
    }

    if (execution.classification === 'evidence-failure') {
      failures.push(`${locale}: infrastructure-or-harness: unusable execution evidence`);
      summaryRows.push(
        `| ${locale} | ${outcome} | ${receipt ? receipt.caseCount : '-'} | `
          + 'unusable execution evidence | unavailable | - |',
      );
      continue;
    }

    if (
      outcome === 'failure'
      && execution.classification === 'known-host-infrastructure'
      && receipt === null
    ) {
      const detail = execution.failureSignature;
      infrastructureAdvisories.push(`${locale}: ${detail}`);
      console.log(
        '::warning title=Hosted UI infrastructure advisory::'
          + annotation(`${locale}: ${detail}; functional evidence remains unverified`),
      );
      summaryRows.push(
        `| ${locale} | ${outcome} | - | infrastructure advisory | unavailable | - |`,
      );
      continue;
    }

    if (outcome !== 'success' || receiptError !== null) {
      const classification = classifyFailure(receipt);
      const detail = receiptError || `step outcome ${outcome}`;
      failures.push(`${locale}: ${classification}: ${detail}`);
      summaryRows.push(
        `| ${locale} | ${outcome} | ${receipt ? receipt.caseCount : '-'} | `
          + `${classification} | unavailable | - |`,
      );
      continue;
    }

    if (execution.classification !== 'completed') {
      failures.push(`${locale}: evidence-contract: successful step lacks completed execution`);
      summaryRows.push(
        `| ${locale} | ${outcome} | ${receipt.caseCount} | evidence-contract | unavailable | - |`,
      );
      continue;
    }

    if (execution.selectorCount !== receipt.selectorCount) {
      failures.push(`${locale}: evidence-contract: selector counts disagree`);
      summaryRows.push(
        `| ${locale} | ${outcome} | ${receipt.caseCount} | evidence-contract | unavailable | - |`,
      );
      continue;
    }

    // The receipt's own diagnostics cannot be the only proof that nothing was skipped.
    if (receipt.selectorCount > 0 && receipt.selectorCount !== receipt.caseCount) {
      failures.push(
        `${locale}: evidence-contract: executed ${receipt.caseCount} of `
          + `${receipt.selectorCount} selected cases`,
      );
      summaryRows.push(
        `| ${locale} | ${outcome} | ${receipt.caseCount} | evidence-contract | unavailable | - |`,
      );
      continue;
    }

    const nonpassing = receipt.tests.filter((testCase) => testCase.result !== 'Passed');
    let functional;
    if (nonpassing.length > 0) {
      failures.push(`${locale}: product-or-test-regression: non-passing cases`);
      functional = 'failed';
    } else {
      functional = 'passed';
    }

    const runtimeStatus = receipt.budgetStatus;
    if (runtimeStatus === 'failed') {
      const detail = receipt.budgetViolations.join('; ');
      console.log(
        '::warning title=Hosted UI runtime advisory::' + annotation(`${locale}: ${detail}`),
      );
    }
    summaryRows.push(
      `| ${locale} | ${outcome} | ${receipt.caseCount} | ${functional} | `
        + `advisory ${runtimeStatus} | ${receipt.runtimeAdjustments.length} |`,
    );
  }

  // A hosted timeout ran nothing, so its empty receipt says nothing more about the head.
  if (values['head-sha'] !== undefined && infrastructureAdvisories.length === 0) {
    for (const locale of selected) {
      const problem = laneReceiptProblem(
        values.results,
        locale,
        values['head-sha'],
        values.attempt ?? '',
      );
      if (problem !== null) failures.push(problem);
    }
  }

  const summaryPath = values.summary ?? (process.env.GITHUB_STEP_SUMMARY || null);
  writeSummary(summaryPath, summaryRows);
  const verified = failures.length === 0 && infrastructureAdvisories.length === 0;
  const state = failures.length > 0
    ? 'regression-or-evidence-failure'
    : infrastructureAdvisories.length > 0
      ? 'infrastructure-advisory'
      : 'passed';
  writeGithubOutputs(values['github-output'] ?? null, { verified, state });

  if (failures.length > 0) {
    for (const failure of failures) {
      console.error(`UI CI gate failed: ${failure}`);
    }
    return 1;
  }
  if (infrastructureAdvisories.length > 0) {
    console.log(
      'Hosted UI infrastructure was unavailable; functional evidence remains unverified.',
    );
  } else {
    console.log(
      'Hosted UI functional gate passed; wall-clock budgets remain advisory '
        + 'outside controlled performance authority.',
    );
  }
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exit(main());
}
