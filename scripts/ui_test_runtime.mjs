#!/usr/bin/env node
// Emit a content-free XCUITest runtime receipt and enforce accepted budgets.

import { spawnSync } from 'node:child_process';
import { chmodSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

// spawnSync's 1 MiB default would silently drop a long test's activities.
const XCRESULT_OUTPUT_LIMIT = 64 * 1024 * 1024;

export const RECEIPT_SCHEMA_VERSION = 3;
export const MEASUREMENT_POLICY = 'xcresult-duration-with-activity-boundary-exclusions-v2';
export const HARNESS_NOISE_THRESHOLD_SECONDS = 1.0;
export const TIMING_PRECISION_TOLERANCE_SECONDS = 0.002;

export function finiteNonnegative(value) {
  if (typeof value !== 'number') return null;
  return Number.isFinite(value) && value >= 0 ? value : null;
}

function parseDecimalParts(value) {
  const text = String(value);
  const match = text.match(/^([+-]?)(\d+)(?:\.(\d+))?(?:[eE]([+-]?\d+))?$/);
  if (!match) {
    throw new RangeError(`invalid finite decimal: ${text}`);
  }
  const sign = match[1] === '-' ? -1n : 1n;
  const integer = match[2];
  const fraction = match[3] ?? '';
  const exponent = (match[4] ? Number.parseInt(match[4], 10) : 0) - fraction.length;
  return { coeff: sign * BigInt(integer + fraction), exp: exponent };
}

export function durationDifference(end, start) {
  // Honor the decimal precision written by xcresult, not cancellation error
  // from subtracting epoch-sized binary floats at an exact budget boundary.
  const left = parseDecimalParts(end);
  const right = parseDecimalParts(start);
  const exp = Math.min(left.exp, right.exp);
  const diff = left.coeff * (10n ** BigInt(left.exp - exp))
    - right.coeff * (10n ** BigInt(right.exp - exp));
  if (diff === 0n) return 0;
  const negative = diff < 0n;
  const digits = (negative ? -diff : diff).toString();
  let formatted;
  if (exp >= 0) {
    formatted = `${digits}${'0'.repeat(exp)}`;
  } else {
    const split = digits.length + exp;
    if (split > 0) {
      formatted = `${digits.slice(0, split)}.${digits.slice(split)}`;
    } else {
      formatted = `0.${'0'.repeat(-split)}${digits}`;
    }
  }
  return Number(negative ? `-${formatted}` : formatted);
}

// Rounds the exact binary value to 3 places, ties to even, like Python's
// round() and format(); toFixed alone sends an exact tie away from zero.
export function fixed3(value) {
  if (Object.is(value, -0)) return '-0.000';
  const text = value.toFixed(3);
  // toFixed switches to exponent form here; such a double is an integer.
  if (Math.abs(value) >= 1e21) return Number.isFinite(value) ? `${BigInt(value)}.000` : text;
  const exact = value.toFixed(40);
  const tail = exact.slice(-37);
  if (tail !== `5${'0'.repeat(36)}`) return text;
  const truncated = exact.slice(0, -37);
  return Number(truncated.slice(-1)) % 2 === 0 ? truncated : text;
}

function round3(value) {
  const rounded = Number(fixed3(value));
  return Object.is(rounded, -0) ? 0 : rounded;
}

export function expectedCaseCount(budget) {
  const catalog = budget?.catalog;
  if (!catalog || typeof catalog !== 'object' || Array.isArray(catalog)) {
    return null;
  }
  const value = catalog.expectedCaseCount;
  if (typeof value !== 'number' || !Number.isInteger(value) || value <= 0) {
    return null;
  }
  return value;
}

export function percentile(values, fraction) {
  if (!values.length) return 0.0;
  const ordered = [...values].sort((a, b) => a - b);
  const index = Math.ceil(fraction * ordered.length) - 1;
  return ordered[Math.max(0, Math.min(index, ordered.length - 1))];
}

export function collectTestCases(tree) {
  const cases = [];

  function visit(node) {
    if (Array.isArray(node)) {
      for (const item of node) visit(item);
      return;
    }
    if (node && typeof node === 'object') {
      if (node.nodeType === 'Test Case') {
        const identifier = node.nodeIdentifier;
        const name = node.name;
        const duration = node.durationInSeconds;
        const result = node.result;
        if (
          typeof identifier === 'string'
          && typeof name === 'string'
          && typeof duration === 'number'
          && typeof result === 'string'
        ) {
          cases.push(Object.freeze({
            identifier,
            name,
            durationSeconds: duration,
            result,
          }));
        }
      }
      for (const value of Object.values(node)) {
        visit(value);
      }
    }
  }

  visit(tree);
  return cases.sort((left, right) => (left.identifier < right.identifier ? -1 : left.identifier > right.identifier ? 1 : 0));
}

export function fullCatalogExecution(budget, selectorCount) {
  const expectedCount = expectedCaseCount(budget);
  return expectedCount !== null && (selectorCount === 0 || selectorCount === expectedCount);
}

export function casesRequiringActivityReview(cases, budget, { selectorCount }) {
  const rawBudgets = budget?.testBudgetsSeconds;
  const testBudgets = rawBudgets && typeof rawBudgets === 'object' && !Array.isArray(rawBudgets)
    ? rawBudgets
    : {};
  const identifiers = new Set();
  for (const testCase of cases) {
    if (testCase.result !== 'Passed') continue;
    const maximum = finiteNonnegative(testBudgets[testCase.identifier]);
    const duration = finiteNonnegative(testCase.durationSeconds);
    if (maximum !== null && duration !== null && duration > maximum) {
      identifiers.add(testCase.identifier);
    }
  }

  if (
    fullCatalogExecution(budget, selectorCount)
    && cases.length === expectedCaseCount(budget)
  ) {
    const rawSuite = budget?.fullSuite;
    const suite = rawSuite && typeof rawSuite === 'object' && !Array.isArray(rawSuite)
      ? rawSuite
      : {};
    const maximumTotal = finiteNonnegative(suite.maximumTestDurationSecondsPerLocale);
    const maximumP95 = finiteNonnegative(suite.maximumP95Seconds);
    const durations = [];
    for (const testCase of cases) {
      if (testCase.result !== 'Passed') continue;
      const duration = finiteNonnegative(testCase.durationSeconds);
      if (duration !== null) durations.push(duration);
    }
    const total = durations.reduce((sum, item) => sum + item, 0);
    if (
      (maximumTotal !== null && total > maximumTotal)
      || (maximumP95 !== null && percentile(durations, 0.95) > maximumP95)
    ) {
      for (const testCase of cases) {
        if (testCase.result === 'Passed') identifiers.add(testCase.identifier);
      }
    }
  }
  return [...identifiers].sort();
}

export function activityBoundarySeconds(tree) {
  if (!tree || typeof tree !== 'object' || Array.isArray(tree)) return null;
  const runs = tree.testRuns;
  if (!Array.isArray(runs) || runs.length !== 1 || !runs[0] || typeof runs[0] !== 'object' || Array.isArray(runs[0])) {
    return null;
  }
  const activities = runs[0].activities;
  if (!Array.isArray(activities)) return null;
  const starts = activities.filter(
    (activity) =>
      activity
      && typeof activity === 'object'
      && !Array.isArray(activity)
      && typeof activity.title === 'string'
      && activity.title.startsWith('Start Test at '),
  );
  const setups = activities.filter(
    (activity) =>
      activity
      && typeof activity === 'object'
      && !Array.isArray(activity)
      && activity.title === 'Set Up',
  );
  const teardowns = activities.filter(
    (activity) =>
      activity
      && typeof activity === 'object'
      && !Array.isArray(activity)
      && activity.title === 'Tear Down',
  );
  if (starts.length !== 1 || setups.length !== 1 || teardowns.length !== 1) {
    return null;
  }
  // Work logged before setup is not an empty framework-admission interval.
  if (activities[0] !== starts[0] || activities[1] !== setups[0]) {
    return null;
  }
  const startChildren = starts[0].childActivities === undefined ? [] : starts[0].childActivities;
  if (!Array.isArray(startChildren) || startChildren.length !== 0) {
    return null;
  }
  const teardownActivity = teardowns[0];
  const children = teardownActivity.childActivities === undefined ? [] : teardownActivity.childActivities;
  // Start markers cannot prove cleanup completion. A known pre-setup gap
  // remains independent evidence, but everything after setup stays owned.
  if (!Array.isArray(children)) return null;
  const preserveTeardown = children.length > 0 || activities[activities.length - 1] !== teardownActivity;
  const start = finiteNonnegative(starts[0].startTime);
  const setup = finiteNonnegative(setups[0].startTime);
  const teardown = finiteNonnegative(teardownActivity.startTime);
  if (
    start === null
    || setup === null
    || teardown === null
    || setup < start
    || teardown <= setup
  ) {
    return null;
  }
  return Object.freeze({
    attributedDurationSeconds: durationDifference(teardown, setup),
    excludedPreSetupSeconds: durationDifference(setup, start),
    preserveReportedTeardown: preserveTeardown,
  });
}

export function loadActivityBoundary(path, identifier) {
  const result = spawnSync(
    'xcrun',
    [
      'xcresulttool',
      'get',
      'test-results',
      'activities',
      '--path',
      String(path),
      '--test-id',
      identifier,
    ],
    { encoding: 'utf8', maxBuffer: XCRESULT_OUTPUT_LIMIT },
  );
  if (result.error || result.status !== 0) return null;
  try {
    return activityBoundarySeconds(JSON.parse(result.stdout));
  } catch {
    return null;
  }
}

export function reconcileActivityBoundaryNoise(
  cases,
  budget,
  { selectorCount, activityBoundaryLoader },
) {
  const review = new Set(casesRequiringActivityReview(cases, budget, { selectorCount }));
  const adjustedCases = [];
  const adjustments = [];
  for (const testCase of cases) {
    const reported = finiteNonnegative(testCase.durationSeconds);
    const boundary = review.has(testCase.identifier)
      ? activityBoundaryLoader(testCase.identifier)
      : null;
    let attributed = finiteNonnegative(
      boundary !== null ? boundary.attributedDurationSeconds : null,
    );
    const excludedPreSetup = finiteNonnegative(
      boundary !== null ? boundary.excludedPreSetupSeconds : null,
    );
    if (boundary !== null && boundary.preserveReportedTeardown) {
      const retained = reported !== null && excludedPreSetup !== null
        ? durationDifference(reported, excludedPreSetup)
        : null;
      // The marker span is only a lower bound when cleanup is active.
      // An inconsistent reported duration must never yield an exclusion.
      attributed = retained !== null && attributed !== null && retained >= attributed
        ? retained
        : null;
    }
    const excluded = reported !== null && attributed !== null
      ? durationDifference(reported, attributed)
      : null;
    const rawExcludedPostTeardown = excluded !== null && excludedPreSetup !== null
      ? durationDifference(excluded, excludedPreSetup)
      : null;
    const excludedPostTeardown =
      rawExcludedPostTeardown !== null
      && rawExcludedPostTeardown >= -TIMING_PRECISION_TOLERANCE_SECONDS
        ? Math.max(0.0, rawExcludedPostTeardown)
        : null;
    if (
      testCase.result === 'Passed'
      && reported !== null
      && attributed !== null
      && excludedPreSetup !== null
      && attributed <= reported
      && excluded !== null
      && excluded >= HARNESS_NOISE_THRESHOLD_SECONDS
      && excludedPostTeardown !== null
      && excludedPostTeardown >= 0
    ) {
      adjustedCases.push(Object.freeze({
        identifier: testCase.identifier,
        name: testCase.name,
        durationSeconds: attributed,
        result: testCase.result,
      }));
      adjustments.push(Object.freeze({
        identifier: testCase.identifier,
        reportedDurationSeconds: reported,
        attributedDurationSeconds: attributed,
        excludedPreSetupSeconds: excludedPreSetup,
        excludedPostTeardownSeconds: excludedPostTeardown,
        excludedHarnessSeconds: excluded,
      }));
    } else {
      adjustedCases.push(testCase);
    }
  }
  return [adjustedCases, adjustments];
}

export function budgetViolations(cases, budget, { selectorCount = 0 } = {}) {
  const violations = [];
  if (selectorCount < 0) {
    violations.push(`invalid selector count: ${selectorCount}`);
  }

  const expectedCount = expectedCaseCount(budget);
  if (expectedCount === null) {
    violations.push('invalid budget: catalog.expectedCaseCount');
  }

  const rawTestBudgets = budget?.testBudgetsSeconds;
  const hasTestBudgets = Boolean(rawTestBudgets && typeof rawTestBudgets === 'object' && !Array.isArray(rawTestBudgets));
  const testBudgets = hasTestBudgets ? rawTestBudgets : {};
  if (!hasTestBudgets) {
    violations.push('invalid budget: testBudgetsSeconds');
  }

  const counts = new Map();
  for (const testCase of cases) {
    counts.set(testCase.identifier, (counts.get(testCase.identifier) ?? 0) + 1);
  }
  const duplicateIdentifiers = [...counts.entries()]
    .filter(([, count]) => count > 1)
    .map(([identifier]) => identifier)
    .sort();
  if (duplicateIdentifiers.length > 0) {
    violations.push(`result contains duplicate cases: ${duplicateIdentifiers.join(', ')}`);
  }

  for (const testCase of cases) {
    if (testCase.result !== 'Passed') {
      violations.push(`${testCase.identifier}: result=${testCase.result}`);
    }
    const duration = finiteNonnegative(testCase.durationSeconds);
    if (duration === null) {
      violations.push(`${testCase.identifier}: invalid test duration`);
    }
    const maximum = Object.prototype.hasOwnProperty.call(testBudgets, testCase.identifier)
      ? testBudgets[testCase.identifier]
      : undefined;
    if (maximum === undefined || maximum === null) {
      violations.push(`${testCase.identifier}: missing runtime budget`);
      continue;
    }
    const acceptedMaximum = finiteNonnegative(maximum);
    if (acceptedMaximum === null) {
      violations.push(`${testCase.identifier}: invalid runtime budget`);
    } else if (duration !== null && duration > acceptedMaximum) {
      violations.push(`${testCase.identifier}: ${fixed3(duration)}s > ${fixed3(acceptedMaximum)}s`);
    }
  }

  const isFullCatalog = fullCatalogExecution(budget, selectorCount);
  if (isFullCatalog && cases.length !== expectedCount) {
    violations.push(
      `full suite: result contains ${cases.length} cases, catalog requires ${expectedCount}`,
    );
  } else if (selectorCount > 0 && cases.length !== selectorCount) {
    violations.push(
      `scoped run: result contains ${cases.length} cases for ${selectorCount} selectors`,
    );
  }

  if (isFullCatalog && cases.length === expectedCount) {
    const rawSuite = budget?.fullSuite;
    const hasSuite = Boolean(rawSuite && typeof rawSuite === 'object' && !Array.isArray(rawSuite));
    const suite = hasSuite ? rawSuite : {};
    const maximumTotal = finiteNonnegative(suite.maximumTestDurationSecondsPerLocale);
    const maximumP95 = finiteNonnegative(suite.maximumP95Seconds);
    if (!hasSuite || maximumTotal === null) {
      violations.push('invalid budget: fullSuite.maximumTestDurationSecondsPerLocale');
    }
    if (!hasSuite || maximumP95 === null) {
      violations.push('invalid budget: fullSuite.maximumP95Seconds');
    }

    const validDurations = [];
    for (const testCase of cases) {
      const duration = finiteNonnegative(testCase.durationSeconds);
      if (duration !== null) validDurations.push(duration);
    }
    const total = validDurations.reduce((sum, item) => sum + item, 0);
    const p95 = percentile(validDurations, 0.95);
    if (maximumTotal !== null && total > maximumTotal) {
      violations.push(`full suite: ${fixed3(total)}s > ${fixed3(maximumTotal)}s`);
    }
    if (maximumP95 !== null && p95 > maximumP95) {
      violations.push(`full suite p95: ${fixed3(p95)}s > ${fixed3(maximumP95)}s`);
    }
  }
  return violations;
}

export function buildReceipt(
  cases,
  {
    locale,
    selectorCount,
    buildDurationSeconds,
    wallDurationSeconds,
    budget,
    adjustments = [],
  },
) {
  const durations = [];
  for (const testCase of cases) {
    const duration = finiteNonnegative(testCase.durationSeconds);
    if (duration !== null) durations.push(duration);
  }
  const violations = budgetViolations(cases, budget, { selectorCount });
  const totalDuration = durations.reduce((sum, item) => sum + item, 0);
  const maxDuration = durations.length > 0 ? Math.max(...durations) : 0.0;
  return {
    schemaVersion: RECEIPT_SCHEMA_VERSION,
    measurementPolicy: MEASUREMENT_POLICY,
    locale,
    selectorCount,
    caseCount: cases.length,
    buildDurationSeconds: round3(buildDurationSeconds),
    testWallDurationSeconds: round3(wallDurationSeconds),
    testDurationSeconds: round3(totalDuration),
    p50Seconds: round3(percentile(durations, 0.50)),
    p95Seconds: round3(percentile(durations, 0.95)),
    maximumSeconds: round3(maxDuration),
    budgetStatus: violations.length === 0 ? 'passed' : 'failed',
    budgetViolations: violations,
    runtimeAdjustments: adjustments.map((adjustment) => ({
      identifier: adjustment.identifier,
      reportedDurationSeconds: round3(adjustment.reportedDurationSeconds),
      attributedDurationSeconds: round3(adjustment.attributedDurationSeconds),
      excludedPreSetupSeconds: round3(adjustment.excludedPreSetupSeconds),
      excludedPostTeardownSeconds: round3(adjustment.excludedPostTeardownSeconds),
      excludedHarnessSeconds: round3(adjustment.excludedHarnessSeconds),
      reason: 'outside-test-activity-boundaries',
    })),
    tests: cases.map((testCase) => {
      const duration = finiteNonnegative(testCase.durationSeconds);
      return {
        identifier: testCase.identifier,
        durationSeconds: duration !== null ? round3(duration) : null,
        result: testCase.result,
      };
    }),
  };
}

export function loadXcresultTree(path) {
  const result = spawnSync(
    'xcrun',
    ['xcresulttool', 'get', 'test-results', 'tests', '--path', String(path)],
    { encoding: 'utf8', maxBuffer: XCRESULT_OUTPUT_LIMIT },
  );
  if (result.error) throw result.error;
  if (result.status !== 0) {
    const error = new Error(`xcresulttool exited with status ${result.status}`);
    error.code = 'XCRESULT_FAILED';
    throw error;
  }
  return JSON.parse(result.stdout);
}

export function inputFailureReceipt({
  locale,
  selectorCount,
  buildDurationSeconds,
  wallDurationSeconds,
  errorClass,
}) {
  return {
    schemaVersion: RECEIPT_SCHEMA_VERSION,
    measurementPolicy: MEASUREMENT_POLICY,
    locale,
    selectorCount,
    caseCount: 0,
    buildDurationSeconds: finiteNonnegative(buildDurationSeconds),
    testWallDurationSeconds: finiteNonnegative(wallDurationSeconds),
    testDurationSeconds: 0.0,
    p50Seconds: 0.0,
    p95Seconds: 0.0,
    maximumSeconds: 0.0,
    budgetStatus: 'failed',
    budgetViolations: [`runtime input error: ${errorClass}`],
    runtimeAdjustments: [],
    tests: [],
  };
}

function canonicalizeStrict(value) {
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) {
      throw new RangeError('Out of range float values are not JSON compliant');
    }
    return value;
  }
  if (Array.isArray(value)) return value.map(canonicalizeStrict);
  if (value !== null && typeof value === 'object') {
    const ordered = {};
    for (const key of Object.keys(value).sort()) {
      ordered[key] = canonicalizeStrict(value[key]);
    }
    return ordered;
  }
  return value;
}

export function writeReceipt(path, receipt) {
  const payload = `${JSON.stringify(canonicalizeStrict(receipt), null, 2)}\n`;
  const parent = dirname(path);
  mkdirSync(parent, { recursive: true, mode: 0o700 });
  chmodSync(parent, 0o700);
  const temporary = join(parent, `.${basename(path)}.${process.pid}.tmp`);
  try {
    writeFileSync(temporary, payload, { encoding: 'utf8', mode: 0o600 });
    chmodSync(temporary, 0o600);
    renameSync(temporary, path);
  } finally {
    rmSync(temporary, { force: true });
  }
}

function parseIntegerArg(raw, label) {
  const trimmed = raw.trim();
  if (!/^[+-]?\d+$/.test(trimmed)) {
    throw new TypeError(`invalid int value for ${label}: ${raw}`);
  }
  return Number.parseInt(trimmed, 10);
}

function parseFloatArg(raw, label) {
  const trimmed = raw.trim().toLowerCase();
  if (trimmed === 'nan' || trimmed === '+nan' || trimmed === '-nan') return Number.NaN;
  if (trimmed === 'inf' || trimmed === '+inf' || trimmed === 'infinity' || trimmed === '+infinity') {
    return Number.POSITIVE_INFINITY;
  }
  if (trimmed === '-inf' || trimmed === '-infinity') return Number.NEGATIVE_INFINITY;
  if (!/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(raw.trim())) {
    throw new TypeError(`invalid float value for ${label}: ${raw}`);
  }
  return Number(raw.trim());
}

// argparse took `--build-duration -1` as a value; parseArgs calls it ambiguous.
const NUMERIC_OPTIONS = new Set(['--selector-count', '--build-duration', '--wall-duration']);
const NEGATIVE_NUMBER = /^-\d+$|^-\d*\.\d+$/;

function joinNegativeValues(argv) {
  const joined = [];
  for (let index = 0; index < argv.length; index += 1) {
    const next = argv[index + 1];
    if (NUMERIC_OPTIONS.has(argv[index]) && next !== undefined && NEGATIVE_NUMBER.test(next)) {
      joined.push(`${argv[index]}=${next}`);
      index += 1;
    } else {
      joined.push(argv[index]);
    }
  }
  return joined;
}

function parseCliArgs(argv) {
  const { values } = parseArgs({
    args: joinNegativeValues(argv),
    strict: true,
    allowPositionals: false,
    options: {
      result: { type: 'string' },
      'tests-json': { type: 'string' },
      budget: { type: 'string' },
      output: { type: 'string' },
      locale: { type: 'string' },
      'selector-count': { type: 'string' },
      'build-duration': { type: 'string' },
      'wall-duration': { type: 'string' },
      enforce: { type: 'boolean', default: false },
    },
  });
  for (const required of ['budget', 'output', 'locale', 'selector-count', 'build-duration', 'wall-duration']) {
    if (values[required] === undefined) {
      throw new TypeError(`missing required option --${required}`);
    }
  }
  return {
    result: values.result ?? null,
    testsJson: values['tests-json'] ?? null,
    budget: values.budget,
    output: values.output,
    locale: values.locale,
    selectorCount: parseIntegerArg(values['selector-count'], '--selector-count'),
    buildDuration: parseFloatArg(values['build-duration'], '--build-duration'),
    wallDuration: parseFloatArg(values['wall-duration'], '--wall-duration'),
    enforce: values.enforce,
  };
}

function readStrictUtf8(path) {
  return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(readFileSync(path));
}

function parseStrictBudget(raw) {
  // Only catalog.expectedCaseCount is typed; a namesake elsewhere is not.
  const holders = [];
  const parsed = JSON.parse(raw, function typed(key, value, context) {
    if (key === 'expectedCaseCount' && typeof value === 'number' && !/^-?\d+$/.test(context.source)) {
      holders.push(this);
    }
    return value;
  });
  const catalog = parsed?.catalog;
  if (catalog && typeof catalog === 'object' && holders.includes(catalog)) {
    catalog.expectedCaseCount = Number.NaN;
  }
  return parsed;
}

export function main(argv = process.argv.slice(2)) {
  let args;
  try {
    args = parseCliArgs(argv);
  } catch (error) {
    console.error(error.message);
    return 2;
  }

  if ((args.result === null) === (args.testsJson === null)) {
    console.error('Provide exactly one of --result or --tests-json.');
    return 2;
  }

  let inputError = null;
  if (args.selectorCount < 0) {
    inputError = 'invalid-selector-count';
  } else if (finiteNonnegative(args.buildDuration) === null) {
    inputError = 'invalid-build-duration';
  } else if (finiteNonnegative(args.wallDuration) === null) {
    inputError = 'invalid-wall-duration';
  }

  let tree = null;
  let budget = null;
  if (inputError === null) {
    try {
      tree = args.result !== null
        ? loadXcresultTree(args.result)
        : JSON.parse(readStrictUtf8(args.testsJson));
      budget = parseStrictBudget(readStrictUtf8(args.budget));
    } catch (error) {
      if (error?.code === 'XCRESULT_FAILED') {
        inputError = 'unreadable-xcresult';
      } else if (error instanceof SyntaxError) {
        inputError = 'invalid-json';
      } else {
        inputError = 'unreadable-input';
      }
    }
  }

  if (inputError !== null || !budget || typeof budget !== 'object' || Array.isArray(budget)) {
    const receipt = inputFailureReceipt({
      locale: args.locale,
      selectorCount: args.selectorCount,
      buildDurationSeconds: args.buildDuration,
      wallDurationSeconds: args.wallDuration,
      errorClass: inputError || 'invalid-budget-root',
    });
    writeReceipt(args.output, receipt);
    console.error(`UI runtime receipt failed closed: ${receipt.budgetViolations[0]}`);
    return 2;
  }

  let cases = collectTestCases(tree);
  let adjustments = [];
  if (args.result !== null) {
    [cases, adjustments] = reconcileActivityBoundaryNoise(cases, budget, {
      selectorCount: args.selectorCount,
      activityBoundaryLoader: (identifier) => loadActivityBoundary(args.result, identifier),
    });
  }
  const receipt = buildReceipt(cases, {
    locale: args.locale,
    selectorCount: args.selectorCount,
    buildDurationSeconds: args.buildDuration,
    wallDurationSeconds: args.wallDuration,
    budget,
    adjustments,
  });
  writeReceipt(args.output, receipt);
  console.log(
    `UI runtime receipt: ${receipt.caseCount} cases, ${fixed3(receipt.testDurationSeconds)}s, `
      + `p95 ${fixed3(receipt.p95Seconds)}s, budget ${receipt.budgetStatus}, `
      + `harness adjustments ${receipt.runtimeAdjustments.length}`,
  );
  if (args.enforce && receipt.budgetViolations.length > 0) {
    for (const violation of receipt.budgetViolations) {
      console.error(`UI runtime budget violation: ${violation}`);
    }
    return 1;
  }
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exit(main());
}
