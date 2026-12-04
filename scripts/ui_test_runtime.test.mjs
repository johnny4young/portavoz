import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  chmodSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import {
  MEASUREMENT_POLICY,
  activityBoundarySeconds,
  budgetViolations,
  buildReceipt,
  casesRequiringActivityReview,
  collectTestCases,
  reconcileActivityBoundaryNoise,
  writeReceipt,
} from './ui_test_runtime.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const SCRIPT = join(ROOT, 'scripts', 'ui_test_runtime.mjs');

function testNode(identifier, duration, result = 'Passed') {
  return {
    nodeType: 'Test Case',
    nodeIdentifier: identifier,
    name: identifier.split('/').pop(),
    durationInSeconds: duration,
    result,
  };
}

function baseTree() {
  return {
    nodes: [
      testNode('LibraryUITests/testLibrary()', 4.0),
      { children: [testNode('InsightsUITests/testInsights()', 8.0)] },
    ],
  };
}

function baseBudget() {
  return {
    catalog: { expectedCaseCount: 2 },
    fullSuite: {
      maximumTestDurationSecondsPerLocale: 15.0,
      maximumP95Seconds: 10.0,
    },
    testBudgetsSeconds: {
      'LibraryUITests/testLibrary()': 6.0,
      'InsightsUITests/testInsights()': 9.0,
    },
  };
}

function runRecordedRuntimeCli(activities, duration, ceiling, locale, result = 'Passed') {
  const identifier = 'UITestStorageUITests/testSharedScratchProtectsOwnershipAndRoundTripsAppFixtures()';
  const dir = mkdtempSync(join(tmpdir(), 'ui-runtime-cli-'));
  try {
    writeFileSync(join(dir, 'tests.json'), JSON.stringify({ nodes: [testNode(identifier, duration, result)] }));
    writeFileSync(join(dir, 'activities.json'), JSON.stringify(activities));
    const xcrun = join(dir, 'xcrun');
    writeFileSync(
      xcrun,
      `#!${process.execPath}\n`
        + "import { readFileSync } from 'node:fs';\n"
        + "import { dirname, join } from 'node:path';\n"
        + "import { fileURLToPath } from 'node:url';\n"
        + 'const args = process.argv.slice(2);\n'
        + "if (args.slice(0, 3).join(' ') !== 'xcresulttool get test-results') process.exit(3);\n"
        + "if (args[3] !== 'tests' && args[3] !== 'activities') process.exit(4);\n"
        + `if (args[3] === 'activities' && args[args.indexOf('--test-id') + 1] !== ${JSON.stringify(identifier)}) process.exit(5);\n`
        + 'const base = dirname(fileURLToPath(import.meta.url));\n'
        + "process.stdout.write(readFileSync(join(base, `${args[3]}.json`), 'utf8'));\n",
      'utf8',
    );
    chmodSync(xcrun, 0o700);
    const budget = join(dir, 'budget.json');
    writeFileSync(budget, JSON.stringify({
      catalog: { expectedCaseCount: 1 },
      fullSuite: { maximumTestDurationSecondsPerLocale: ceiling, maximumP95Seconds: ceiling },
      testBudgetsSeconds: { [identifier]: ceiling },
    }));
    const output = join(dir, 'receipt.json');
    const invocation = spawnSync(
      process.execPath,
      [
        SCRIPT,
        '--result', join(dir, 'recorded.xcresult'),
        '--budget', budget,
        '--output', output,
        '--locale', locale,
        '--selector-count', '1',
        '--build-duration', '6',
        '--wall-duration', String(duration + 1),
        '--enforce',
      ],
      {
        env: { ...process.env, PATH: `${dir}:${process.env.PATH}` },
        encoding: 'utf8',
      },
    );
    return { invocation, receipt: JSON.parse(readFileSync(output, 'utf8')) };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function assertClose(actual, expected, epsilon = 1e-7) {
  assert.ok(Math.abs(actual - expected) <= epsilon, `expected ${actual} ≈ ${expected}`);
}

test('meeting detail text reads share one fallible snapshot', () => {
  const source = readFileSync(join(ROOT, 'Tests/PortavozUITests/MeetingDetailUITests.swift'), 'utf8');
  const helper = source.split('private func accessibleText(')[1].split('\n    }')[0];
  assert.ok(helper.includes('throws -> String'));
  assert.equal(helper.split('try element.snapshot()').length - 1, 1);
  assert.ok(helper.includes('[snapshot.label, snapshot.value as? String]'));
  assert.ok(!helper.includes('element.label'));
  assert.ok(!helper.includes('element.value'));
  assert.ok(!helper.includes('try?'));
  assert.ok(!helper.includes('catch'));
});

test('collects content-free case identity, duration, and result', () => {
  const cases = collectTestCases(baseTree());
  assert.deepEqual(cases.map((c) => c.identifier), [
    'InsightsUITests/testInsights()',
    'LibraryUITests/testLibrary()',
  ]);
  assert.equal(cases.reduce((sum, c) => sum + c.durationSeconds, 0), 12.0);
});

test('receipt reports distribution and passed budget', () => {
  const receipt = buildReceipt(collectTestCases(baseTree()), {
    locale: 'en',
    selectorCount: 0,
    buildDurationSeconds: 3.2,
    wallDurationSeconds: 14.1,
    budget: baseBudget(),
  });

  assert.equal(receipt.budgetStatus, 'passed');
  assert.equal(receipt.schemaVersion, 3);
  assert.equal(receipt.measurementPolicy, MEASUREMENT_POLICY);
  assert.deepEqual(receipt.runtimeAdjustments, []);
  assert.equal(receipt.caseCount, 2);
  assert.equal(receipt.testDurationSeconds, 12.0);
  assert.equal(receipt.p50Seconds, 4.0);
  assert.equal(receipt.p95Seconds, 8.0);
  assert.equal('name' in receipt.tests[0], false);
});

test('receipt rounds like the retired Python round(x, 3), ties to even on the exact binary value', () => {
  const tree = { nodes: [testNode('LibraryUITests/testLibrary()', 1.0625)] };
  const receipt = buildReceipt(collectTestCases(tree), {
    locale: 'en',
    selectorCount: 1,
    buildDurationSeconds: 1.0005,
    wallDurationSeconds: 0.1235,
    budget: { ...baseBudget(), testBudgetsSeconds: { 'LibraryUITests/testLibrary()': 1.0 } },
  });

  assert.equal(receipt.buildDurationSeconds, 1.0);
  assert.equal(receipt.testWallDurationSeconds, 0.123);
  assert.equal(receipt.tests[0].durationSeconds, 1.062);
  assert.ok(receipt.budgetViolations.includes('LibraryUITests/testLibrary(): 1.062s > 1.000s'));
});

test('violation text keeps a negative zero and a 1e21 budget in fixed notation', () => {
  const cases = collectTestCases({ nodes: [testNode('LibraryUITests/testLibrary()', 4.0)] });
  const violations = (maximum) => budgetViolations(
    cases,
    { ...baseBudget(), testBudgetsSeconds: { 'LibraryUITests/testLibrary()': maximum } },
    { selectorCount: 1 },
  );

  assert.deepEqual(violations(-0), ['LibraryUITests/testLibrary(): 4.000s > -0.000s']);
  const huge = collectTestCases({ nodes: [testNode('LibraryUITests/testLibrary()', 2e21)] });
  assert.deepEqual(
    budgetViolations(
      huge,
      { ...baseBudget(), testBudgetsSeconds: { 'LibraryUITests/testLibrary()': 1e21 } },
      { selectorCount: 1 },
    ),
    ['LibraryUITests/testLibrary(): 2000000000000000000000.000s > 1000000000000000000000.000s'],
  );
});

test('extracts one exact setup-to-teardown activity boundary', () => {
  const boundary = activityBoundarySeconds({
    testRuns: [{
      activities: [
        { title: 'Start Test at 2026-08-29 02:37:48', startTime: 100.0 },
        { title: 'Set Up', startTime: 130.015 },
        { title: 'Click exact control', startTime: 135.0 },
        { title: 'Tear Down', startTime: 140.353 },
      ],
    }],
  });

  assert.notEqual(boundary, null);
  assertClose(boundary.attributedDurationSeconds, 10.338);
  assertClose(boundary.excludedPreSetupSeconds, 30.015);
});

test('activity boundary rejects missing or ambiguous boundaries', () => {
  assert.equal(activityBoundarySeconds({ testRuns: [] }), null);
  assert.equal(activityBoundarySeconds({
    testRuns: [{
      activities: [
        { title: 'Start Test at now', startTime: 100.0 },
        { title: 'Set Up', startTime: 101.0 },
        { title: 'Set Up', startTime: 101.5 },
        { title: 'Tear Down', startTime: 102.0 },
      ],
    }],
  }), null);
  assert.equal(activityBoundarySeconds({
    testRuns: [{
      activities: [
        { title: 'Start Test at now', startTime: 100.0 },
        { title: 'Tear Down', startTime: 101.0 },
        { title: 'Set Up', startTime: 102.0 },
      ],
    }],
  }), null);
});

test('teardown work cannot be classified as runner noise', () => {
  const fixture = join(ROOT, 'Tests/Tooling/fixtures/ui-test-active-teardown.json');
  const tree = JSON.parse(readFileSync(fixture, 'utf8'));
  assert.equal(activityBoundarySeconds(tree).preserveReportedTeardown, true);
  const teardown = tree.testRuns[0].activities.at(-1);
  for (const children of [null, {}, false]) {
    teardown.childActivities = children;
    assert.equal(activityBoundarySeconds(tree), null);
  }
  teardown.childActivities = [{ title: 'Cerrar café’s editor' }];
  assert.equal(activityBoundarySeconds(tree).preserveReportedTeardown, true);
  teardown.childActivities = [];
  assert.equal(activityBoundarySeconds(tree).preserveReportedTeardown, false);
  tree.testRuns[0].activities.push({ title: 'Late completion', startTime: 103.0 });
  assert.equal(activityBoundarySeconds(tree).preserveReportedTeardown, true);
});

test('xcresult cli keeps real cleanup in the enforced duration', () => {
  const fixture = JSON.parse(readFileSync(join(ROOT, 'Tests/Tooling/fixtures/ui-test-active-teardown.json'), 'utf8'));
  for (const locale of ['en', 'es']) {
    const { invocation, receipt } = runRecordedRuntimeCli(fixture, 2.600, 2.0, locale);
    assert.equal(invocation.status, 1, invocation.stdout + invocation.stderr);
    assert.equal(receipt.budgetStatus, 'failed');
    assert.equal(receipt.testDurationSeconds, 2.600);
    assert.deepEqual(receipt.runtimeAdjustments, []);
  }
});

test('xcresult cli excludes only pre-setup when cleanup completion is unknown', () => {
  const tree = JSON.parse(readFileSync(join(ROOT, 'Tests/Tooling/fixtures/ui-test-active-teardown.json'), 'utf8'));
  const activities = tree.testRuns[0].activities;
  activities[1].startTime = 130.052;
  activities[2].startTime = 135.227;
  activities[2].childActivities = [{ title: 'Wait for café’s editor to close', startTime: 135.228 }];

  for (const locale of ['en', 'es']) {
    for (const [reported, expected, passed] of [
      [35.247, 5.195, true],
      [65.247, 35.195, false],
      [50.052, 20.000, true],
      [50.053, 20.001, false],
    ]) {
      const { invocation, receipt } = runRecordedRuntimeCli(tree, reported, 20.0, locale);
      assert.equal(receipt.testDurationSeconds, expected);
      assert.equal(invocation.status, passed ? 0 : 1, invocation.stdout + invocation.stderr);
      assert.equal(receipt.budgetStatus, passed ? 'passed' : 'failed');
      assert.equal(receipt.runtimeAdjustments.length, 1);
      const adjustment = receipt.runtimeAdjustments[0];
      assert.equal(adjustment.excludedPreSetupSeconds, 30.052);
      assert.equal(adjustment.excludedPostTeardownSeconds, 0.0);
      assert.equal(adjustment.reportedDurationSeconds, reported);
      assert.ok(!JSON.stringify(receipt).includes('café'));
    }
    const { invocation, receipt } = runRecordedRuntimeCli(tree, 35.247, 20.0, locale, 'Failed');
    assert.equal(invocation.status, 1);
    assert.equal(receipt.testDurationSeconds, 35.247);
    assert.deepEqual(receipt.runtimeAdjustments, []);
  }
});

test('epoch precision and late cleanup keep the exact written budget boundary', () => {
  for (const lateActivity of [false, true]) {
    const activities = [
      { title: 'Start Test at synthetic epoch', startTime: 1700000000.000 },
      { title: 'Set Up', startTime: 1700000030.052 },
      { title: 'Tear Down', startTime: 1700000035.227 },
    ];
    const cleanup = { title: 'Finish owned cleanup', startTime: 1700000035.228 };
    if (lateActivity) {
      activities.push(cleanup);
    } else {
      activities.at(-1).childActivities = [cleanup];
    }
    const tree = { testRuns: [{ activities }] };
    const { invocation, receipt } = runRecordedRuntimeCli(tree, 50.052, 20.0, 'en');
    assert.equal(invocation.status, 0, invocation.stdout + invocation.stderr);
    assert.equal(receipt.testDurationSeconds, 20.0);
    assert.equal(receipt.runtimeAdjustments[0].excludedPreSetupSeconds, 30.052);
    assert.equal(receipt.runtimeAdjustments[0].excludedPostTeardownSeconds, 0.0);
  }
});

test('base case cleanup activity keeps owned teardown in the budget', () => {
  const source = readFileSync(join(ROOT, 'Tests/PortavozUITests/PortavozUITestCase.swift'), 'utf8');
  const match = source.match(/XCTContext\.runActivity\(named: "([^"]+)"\)/);
  assert.notEqual(match, null, 'the shared base must name its owned cleanup');
  const tree = {
    testRuns: [{
      activities: [
        { title: 'Start Test at synthetic epoch', startTime: 100.0 },
        { title: 'Set Up', startTime: 101.5 },
        {
          title: 'Tear Down',
          startTime: 110.0,
          childActivities: [{ title: match[1], startTime: 110.001 }],
        },
      ],
    }],
  };
  assert.equal(activityBoundarySeconds(tree).preserveReportedTeardown, true);
  for (const locale of ['en', 'es']) {
    let { invocation, receipt } = runRecordedRuntimeCli(tree, 20.0, 18.5, locale);
    assert.equal(invocation.status, 0, invocation.stdout + invocation.stderr);
    assert.equal(receipt.testDurationSeconds, 18.5);
    assert.equal(receipt.runtimeAdjustments[0].excludedPreSetupSeconds, 1.5);
    assert.equal(receipt.runtimeAdjustments[0].excludedPostTeardownSeconds, 0.0);
    ({ invocation, receipt } = runRecordedRuntimeCli(tree, 20.0, 18.0, locale));
    assert.equal(invocation.status, 1, 'owned cleanup must not be subtracted to pass');
    assert.equal(receipt.testDurationSeconds, 18.5);
  }
  tree.testRuns[0].activities.at(-1).childActivities = [];
  assert.equal(activityBoundarySeconds(tree).preserveReportedTeardown, false);
});

test('pre-setup attribution rejects prelude work and inconsistent clocks', () => {
  const base = JSON.parse(readFileSync(join(ROOT, 'Tests/Tooling/fixtures/ui-test-active-teardown.json'), 'utf8'));
  base.testRuns[0].activities[1].startTime = 130.052;
  base.testRuns[0].activities[2].startTime = 135.227;
  for (const shape of ['intervening-work', 'start-children', 'invalid-children', 'short-duration']) {
    const tree = structuredClone(base);
    const activities = tree.testRuns[0].activities;
    let reported = 35.247;
    if (shape === 'intervening-work') {
      activities.splice(1, 0, { title: 'Launch owned app', startTime: 105.0 });
    } else if (shape === 'start-children') {
      activities[0].childActivities = [{ title: 'Work before setup', startTime: 105.0 }];
    } else if (shape === 'invalid-children') {
      activities.at(-1).childActivities = null;
    } else {
      reported = 32.0;
    }
    const { invocation, receipt } = runRecordedRuntimeCli(tree, reported, 20.0, 'es');
    assert.equal(invocation.status, 1, shape);
    assert.equal(receipt.testDurationSeconds, reported, shape);
    assert.deepEqual(receipt.runtimeAdjustments, [], shape);
  }
});

test('reconciles only passing pre-setup harness noise', () => {
  const cases = collectTestCases({
    nodes: [
      testNode('LibraryUITests/testLibrary()', 40.353),
      testNode('InsightsUITests/testInsights()', 8.0),
    ],
  });

  const [adjusted, adjustments] = reconcileActivityBoundaryNoise(cases, baseBudget(), {
    selectorCount: 2,
    activityBoundaryLoader: (identifier) => (
      identifier === 'LibraryUITests/testLibrary()'
        ? { attributedDurationSeconds: 10.338, excludedPreSetupSeconds: 30.013, preserveReportedTeardown: false }
        : null
    ),
  });

  assertClose(adjusted[1].durationSeconds, 10.338);
  assert.equal(adjustments.length, 1);
  assert.equal(adjustments[0].identifier, 'LibraryUITests/testLibrary()');
  assertClose(adjustments[0].excludedPreSetupSeconds, 30.013);
  assertClose(adjustments[0].excludedPostTeardownSeconds, 0.002);
  assertClose(adjustments[0].excludedHarnessSeconds, 30.015);
});

test('reconciles only passing post-teardown harness noise', () => {
  const cases = collectTestCases({ nodes: [testNode('LibraryUITests/testLibrary()', 40.353)] });
  const budget = baseBudget();
  budget.catalog.expectedCaseCount = 1;
  budget.testBudgetsSeconds = { 'LibraryUITests/testLibrary()': 20.0 };

  const [adjusted, adjustments] = reconcileActivityBoundaryNoise(cases, budget, {
    selectorCount: 1,
    activityBoundaryLoader: () => ({
      attributedDurationSeconds: 10.338,
      excludedPreSetupSeconds: 0.002,
      preserveReportedTeardown: false,
    }),
  });

  assertClose(adjusted[0].durationSeconds, 10.338);
  assert.equal(adjustments.length, 1);
  assertClose(adjustments[0].excludedPreSetupSeconds, 0.002);
  assertClose(adjustments[0].excludedPostTeardownSeconds, 30.013);
});

test('legitimate slow activity remains a budget failure', () => {
  const cases = collectTestCases({ nodes: [testNode('LibraryUITests/testLibrary()', 40.353)] });
  const budget = baseBudget();
  budget.catalog.expectedCaseCount = 1;
  budget.testBudgetsSeconds = { 'LibraryUITests/testLibrary()': 20.0 };

  const [adjusted, adjustments] = reconcileActivityBoundaryNoise(cases, budget, {
    selectorCount: 1,
    activityBoundaryLoader: () => ({
      attributedDurationSeconds: 40.35,
      excludedPreSetupSeconds: 0.0,
      preserveReportedTeardown: false,
    }),
  });

  assert.deepEqual(adjusted, cases);
  assert.deepEqual(adjustments, []);
  assert.ok(budgetViolations(adjusted, budget, { selectorCount: 1 })
    .includes('LibraryUITests/testLibrary(): 40.353s > 20.000s'));
});

test('missing activity evidence fails closed on reported duration', () => {
  const cases = collectTestCases({ nodes: [testNode('LibraryUITests/testLibrary()', 40.353)] });
  const budget = baseBudget();
  budget.catalog.expectedCaseCount = 1;
  budget.testBudgetsSeconds = { 'LibraryUITests/testLibrary()': 20.0 };

  const [adjusted, adjustments] = reconcileActivityBoundaryNoise(cases, budget, {
    selectorCount: 1,
    activityBoundaryLoader: () => null,
  });

  assert.deepEqual(adjusted, cases);
  assert.deepEqual(adjustments, []);
  assert.ok(budgetViolations(adjusted, budget, { selectorCount: 1 }).length > 0);
});

test('aggregate overage reviews every passing case', () => {
  const cases = collectTestCases(baseTree());
  const budget = baseBudget();
  budget.fullSuite.maximumTestDurationSecondsPerLocale = 10.0;

  assert.deepEqual(
    casesRequiringActivityReview(cases, budget, { selectorCount: 2 }),
    ['InsightsUITests/testInsights()', 'LibraryUITests/testLibrary()'],
  );
});

test('receipt preserves content-free runtime adjustment', () => {
  const cases = collectTestCases({ nodes: [testNode('LibraryUITests/testLibrary()', 10.338)] });
  const budget = baseBudget();
  budget.catalog.expectedCaseCount = 1;
  budget.fullSuite.maximumTestDurationSecondsPerLocale = 20.0;
  budget.fullSuite.maximumP95Seconds = 20.0;
  budget.testBudgetsSeconds = { 'LibraryUITests/testLibrary()': 20.0 };

  const receipt = buildReceipt(cases, {
    locale: 'en',
    selectorCount: 1,
    buildDurationSeconds: 3.0,
    wallDurationSeconds: 50.0,
    budget,
    adjustments: [{
      identifier: 'LibraryUITests/testLibrary()',
      reportedDurationSeconds: 40.353,
      attributedDurationSeconds: 10.338,
      excludedPreSetupSeconds: 30.013,
      excludedPostTeardownSeconds: 0.002,
      excludedHarnessSeconds: 30.015,
    }],
  });

  assert.equal(receipt.budgetStatus, 'passed');
  assert.deepEqual(receipt.runtimeAdjustments, [{
    identifier: 'LibraryUITests/testLibrary()',
    reportedDurationSeconds: 40.353,
    attributedDurationSeconds: 10.338,
    excludedPreSetupSeconds: 30.013,
    excludedPostTeardownSeconds: 0.002,
    excludedHarnessSeconds: 30.015,
    reason: 'outside-test-activity-boundaries',
  }]);
});

test('budget fails slow, missing, and failed cases', () => {
  const cases = collectTestCases({
    nodes: [
      testNode('LibraryUITests/testLibrary()', 7.0),
      testNode('UnknownUITests/testMissingBudget()', 1.0, 'Failed'),
    ],
  });
  const violations = budgetViolations(cases, baseBudget());

  assert.ok(violations.some((item) => item.includes('7.000s > 6.000s')));
  assert.ok(violations.some((item) => item.includes('missing runtime budget')));
  assert.ok(violations.some((item) => item.includes('result=Failed')));
});

test('full suite budget fails total and p95 regression', () => {
  const slow = collectTestCases({
    nodes: [
      testNode('LibraryUITests/testLibrary()', 7.0),
      testNode('InsightsUITests/testInsights()', 11.0),
    ],
  });
  const violations = budgetViolations(slow, baseBudget());

  assert.ok(violations.some((item) => item.startsWith('full suite:')));
  assert.ok(violations.some((item) => item.startsWith('full suite p95:')));
});

test('explicit full catalog selectors enforce aggregate budgets', () => {
  const slow = collectTestCases({
    nodes: [
      testNode('LibraryUITests/testLibrary()', 7.0),
      testNode('InsightsUITests/testInsights()', 11.0),
    ],
  });
  const budget = baseBudget();
  const violations = budgetViolations(slow, budget, {
    selectorCount: budget.catalog.expectedCaseCount,
  });

  assert.ok(violations.some((item) => item.startsWith('full suite:')));
  assert.ok(violations.some((item) => item.startsWith('full suite p95:')));
});

test('full suite rejects a missing catalog case', () => {
  const cases = collectTestCases({ nodes: [testNode('LibraryUITests/testLibrary()', 4.0)] });
  const violations = budgetViolations(cases, baseBudget());

  assert.ok(violations.includes('full suite: result contains 1 cases, catalog requires 2'));
});

test('scoped run rejects a missing selected case', () => {
  const cases = collectTestCases({ nodes: [testNode('LibraryUITests/testLibrary()', 4.0)] });
  const scopedBudget = baseBudget();
  scopedBudget.catalog.expectedCaseCount = 3;
  const violations = budgetViolations(cases, scopedBudget, { selectorCount: 2 });

  assert.ok(violations.includes('scoped run: result contains 1 cases for 2 selectors'));
});

test('runtime receipt rejects duplicate case identifiers', () => {
  const duplicate = testNode('LibraryUITests/testLibrary()', 4.0);
  const violations = budgetViolations(
    collectTestCases({ nodes: [duplicate, duplicate] }),
    baseBudget(),
    { selectorCount: 2 },
  );

  assert.ok(violations.some((item) => item.includes('duplicate cases')));
});

test('runtime receipt rejects nonfinite and negative durations', () => {
  const cases = collectTestCases({
    nodes: [
      testNode('LibraryUITests/testLibrary()', Number.NaN),
      testNode('InsightsUITests/testInsights()', -1.0),
    ],
  });
  const receipt = buildReceipt(cases, {
    locale: 'en',
    selectorCount: 2,
    buildDurationSeconds: 1.0,
    wallDurationSeconds: 2.0,
    budget: baseBudget(),
  });

  assert.equal(receipt.budgetStatus, 'failed');
  assert.deepEqual(receipt.tests.map((item) => item.durationSeconds), [null, null]);
  assert.ok(receipt.budgetViolations.every((item) => item.includes('invalid test duration')));
  assert.doesNotThrow(() => JSON.stringify(receipt));
});

test('boolean duration cannot masquerade as a numeric result', () => {
  const cases = collectTestCases({
    nodes: [
      testNode('LibraryUITests/testLibrary()', true),
      testNode('InsightsUITests/testInsights()', 8.0),
    ],
  });
  const violations = budgetViolations(cases, baseBudget(), { selectorCount: 2 });

  assert.deepEqual(cases.map((c) => c.identifier), ['InsightsUITests/testInsights()']);
  assert.ok(violations.includes('full suite: result contains 1 cases, catalog requires 2'));
});

test('runtime receipt rejects nonfinite and negative budgets', () => {
  const invalidBudget = baseBudget();
  invalidBudget.testBudgetsSeconds['LibraryUITests/testLibrary()'] = -1;
  invalidBudget.fullSuite.maximumP95Seconds = Number.POSITIVE_INFINITY;
  const violations = budgetViolations(collectTestCases(baseTree()), invalidBudget);

  assert.ok(violations.some((item) => item.includes('invalid runtime budget')));
  assert.ok(violations.includes('invalid budget: fullSuite.maximumP95Seconds'));
});

test('cli enforcement returns nonzero and keeps receipt', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-runtime-enforce-'));
  try {
    const tests = join(dir, 'tests.json');
    const budget = join(dir, 'budget.json');
    const receipt = join(dir, 'receipt.json');
    writeFileSync(tests, JSON.stringify({ nodes: [testNode('LibraryUITests/testLibrary()', 7.0)] }));
    writeFileSync(budget, JSON.stringify({
      catalog: { expectedCaseCount: 1 },
      fullSuite: { maximumTestDurationSecondsPerLocale: 6.0, maximumP95Seconds: 6.0 },
      testBudgetsSeconds: { 'LibraryUITests/testLibrary()': 6.0 },
    }));

    const result = spawnSync(
      SCRIPT,
      [
        '--tests-json', tests,
        '--budget', budget,
        '--output', receipt,
        '--locale', 'en',
        '--selector-count', '1',
        '--build-duration', '2',
        '--wall-duration', '8',
        '--enforce',
      ],
      { encoding: 'utf8' },
    );

    assert.equal(result.status, 1);
    assert.equal(JSON.parse(readFileSync(receipt, 'utf8')).budgetStatus, 'failed');
    assert.equal(statSync(receipt).mode & 0o777, 0o600);
    assert.equal(statSync(dir).mode & 0o777, 0o700);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a negative cli value fails closed with a receipt that names it', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-runtime-negative-'));
  try {
    const tests = join(dir, 'tests.json');
    const budget = join(dir, 'budget.json');
    writeFileSync(tests, JSON.stringify([]), 'utf8');
    writeFileSync(budget, JSON.stringify(baseBudget()), 'utf8');
    for (const [option, violation] of [
      ['--selector-count', 'invalid-selector-count'],
      ['--build-duration', 'invalid-build-duration'],
    ]) {
      const receipt = join(dir, `${violation}.json`);
      const values = { '--selector-count': '2', '--build-duration': '2', [option]: '-1' };
      const result = spawnSync(
        SCRIPT,
        [
          '--tests-json', tests,
          '--budget', budget,
          '--output', receipt,
          '--locale', 'en',
          '--selector-count', values['--selector-count'],
          '--build-duration', values['--build-duration'],
          '--wall-duration', '8',
        ],
        { encoding: 'utf8' },
      );
      assert.equal(result.status, 2, option);
      const payload = JSON.parse(readFileSync(receipt, 'utf8'));
      assert.deepEqual(payload.budgetViolations, [`runtime input error: ${violation}`], option);
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('cli invalid json fails closed with content-free receipt', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-runtime-invalid-'));
  try {
    const tests = join(dir, 'tests.json');
    const budget = join(dir, 'budget.json');
    const receipt = join(dir, 'receipt.json');
    writeFileSync(tests, '{private transcript', 'utf8');
    writeFileSync(budget, JSON.stringify(baseBudget()), 'utf8');

    const result = spawnSync(
      SCRIPT,
      [
        '--tests-json', tests,
        '--budget', budget,
        '--output', receipt,
        '--locale', 'en',
        '--selector-count', '2',
        '--build-duration', '2',
        '--wall-duration', '8',
        '--enforce',
      ],
      { encoding: 'utf8' },
    );

    const payload = JSON.parse(readFileSync(receipt, 'utf8'));
    assert.equal(result.status, 2);
    assert.equal(payload.budgetStatus, 'failed');
    assert.deepEqual(payload.budgetViolations, ['runtime input error: invalid-json']);
    assert.ok(!JSON.stringify(payload).includes('transcript'));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('atomic receipt keeps previous file when serialization fails', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-runtime-atomic-'));
  try {
    const path = join(dir, 'runtime.json');
    writeFileSync(path, 'previous\n', 'utf8');
    assert.throws(() => writeReceipt(path, { duration: Number.NaN }), RangeError);
    assert.equal(readFileSync(path, 'utf8'), 'previous\n');
    assert.deepEqual(readdirSync(dir).filter((name) => name.startsWith('.') && name.endsWith('.tmp')), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

function runTestsJsonCli(dir, testsBytes, budget) {
  const tests = join(dir, 'tests.json');
  const budgetPath = join(dir, 'budget.json');
  const receipt = join(dir, 'receipt.json');
  writeFileSync(tests, testsBytes);
  writeFileSync(budgetPath, budget);
  const result = spawnSync(
    SCRIPT,
    [
      '--tests-json', tests,
      '--budget', budgetPath,
      '--output', receipt,
      '--locale', 'en',
      '--selector-count', '2',
      '--build-duration', '2',
      '--wall-duration', '8',
      '--enforce',
    ],
    { encoding: 'utf8' },
  );
  return { result, payload: JSON.parse(readFileSync(receipt, 'utf8')) };
}

test('a nested expectedCaseCount namesake does not void the catalog count', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-runtime-namesake-'));
  try {
    const budget = JSON.stringify(baseBudget()).replace(/}$/, ',"notes":{"expectedCaseCount":2.5}}');
    const { result, payload } = runTestsJsonCli(dir, JSON.stringify(baseTree()), budget);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(payload.budgetStatus, 'passed');

    const fractional = JSON.stringify(baseBudget()).replace('"expectedCaseCount":2', '"expectedCaseCount":2.0');
    const voided = runTestsJsonCli(dir, JSON.stringify(baseTree()), fractional);
    assert.equal(voided.result.status, 1);
    assert.ok(voided.payload.budgetViolations.includes('invalid budget: catalog.expectedCaseCount'));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('cli input with invalid UTF-8 fails closed instead of being repaired', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-runtime-utf8-'));
  try {
    const [head, tail] = JSON.stringify(baseTree()).split('LibraryUITests');
    const bytes = Buffer.concat([Buffer.from(head), Buffer.from([0xff]), Buffer.from(tail)]);
    const { result, payload } = runTestsJsonCli(dir, bytes, JSON.stringify(baseBudget()));
    assert.equal(result.status, 2);
    assert.deepEqual(payload.budgetViolations, ['runtime input error: unreadable-input']);

    const [budgetHead, budgetTail] = JSON.stringify(baseBudget()).split('InsightsUITests');
    const budget = Buffer.concat([Buffer.from(budgetHead), Buffer.from([0xff]), Buffer.from(budgetTail)]);
    const repaired = runTestsJsonCli(dir, JSON.stringify(baseTree()), budget);
    assert.equal(repaired.result.status, 2);
    assert.deepEqual(repaired.payload.budgetViolations, ['runtime input error: unreadable-input']);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
