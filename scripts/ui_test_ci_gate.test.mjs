import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import { GateError, laneReceiptProblem, loadExecution, loadReceipt } from './ui_test_ci_gate.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const SCRIPT = join(ROOT, 'scripts', 'ui_test_ci_gate.mjs');
const EXECUTION_SCRIPT = join(ROOT, 'scripts', 'ui_test_execution.mjs');

function makeReceipt(locale, { result = 'Passed', drift = false } = {}) {
  return {
    budgetStatus: drift ? 'failed' : 'passed',
    budgetViolations: drift ? ['full suite: 20.000s > 10.000s'] : [],
    buildDurationSeconds: 2.0,
    caseCount: 1,
    locale,
    maximumSeconds: 1.0,
    measurementPolicy: 'xcresult-duration-with-activity-boundary-exclusions-v2',
    p50Seconds: 1.0,
    p95Seconds: 1.0,
    runtimeAdjustments: [],
    schemaVersion: 3,
    selectorCount: 1,
    testDurationSeconds: 1.0,
    testWallDurationSeconds: 2.0,
    tests: [{
      durationSeconds: 1.0,
      identifier: 'LibraryUITests/testLibrary()',
      result,
    }],
  };
}

function makeExecution(locale, {
  classification = 'completed',
  exitStatus = 0,
  runtimePresent = true,
  signature = null,
} = {}) {
  return {
    classification,
    failureSignature: signature,
    locale,
    logSHA256: 'a'.repeat(64),
    resultBundlePresent: true,
    runtimeReceiptPresent: runtimePresent,
    schemaVersion: 1,
    selectorCount: 1,
    xcodebuildExitStatus: exitStatus,
  };
}

function parseOutputs(path) {
  if (!existsSync(path)) return {};
  const entries = {};
  for (const line of readFileSync(path, 'utf8').split(/\r?\n/)) {
    if (!line) continue;
    const index = line.indexOf('=');
    entries[line.slice(0, index)] = line.slice(index + 1);
  }
  return entries;
}

function runGate({
  locales = 'en',
  englishOutcome = 'success',
  receipts = null,
  executions = null,
  rawExecutions = null,
  extraArguments = [],
} = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'ui-ci-gate-'));
  try {
    const documents = receipts === null ? { en: makeReceipt('en') } : receipts;
    for (const [locale, doc] of Object.entries(documents)) {
      writeFileSync(join(dir, `${locale}-runtime.json`), JSON.stringify(doc), 'utf8');
    }
    if (rawExecutions !== null) {
      for (const [locale, raw] of Object.entries(rawExecutions)) {
        writeFileSync(join(dir, `${locale}-execution.json`), raw, 'utf8');
      }
    } else {
      let executionDocs;
      if (executions === null) {
        executionDocs = {};
        for (const locale of locales.split(/\s+/).filter(Boolean)) {
          const hasRuntime = Object.prototype.hasOwnProperty.call(documents, locale);
          if (englishOutcome === 'failure' && hasRuntime) {
            executionDocs[locale] = makeExecution(locale, {
              classification: 'test-failure',
              exitStatus: 65,
            });
          } else if (hasRuntime) {
            executionDocs[locale] = makeExecution(locale);
          } else {
            executionDocs[locale] = makeExecution(locale, {
              classification: 'evidence-failure',
              runtimePresent: false,
            });
          }
        }
      } else {
        executionDocs = executions;
      }
      for (const [locale, doc] of Object.entries(executionDocs)) {
        writeFileSync(join(dir, `${locale}-execution.json`), JSON.stringify(doc), 'utf8');
      }
    }
    const summaryPath = join(dir, 'summary.md');
    const githubOutputPath = join(dir, 'github-output.txt');
    writeFileSync(githubOutputPath, '', 'utf8');
    const result = spawnSync(
      process.execPath,
      [
        SCRIPT,
        '--results', dir,
        '--locales', locales,
        '--english-outcome', englishOutcome,
        '--summary', summaryPath,
        '--github-output', githubOutputPath,
        ...extraArguments,
      ],
      { cwd: ROOT, encoding: 'utf8' },
    );
    return {
      result,
      summary: existsSync(summaryPath) ? readFileSync(summaryPath, 'utf8') : '',
      outputs: parseOutputs(githubOutputPath),
    };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('functional receipt passes', () => {
  const { result, summary, outputs } = runGate();
  assert.equal(result.status, 0, result.stderr);
  assert.ok(result.stdout.includes('functional gate passed'));
  assert.ok(summary.includes('| en | success | 1 | passed | advisory passed | 0 |'));
  assert.deepEqual(outputs, { verified: 'true', state: 'passed' });
});

test('hosted runtime drift is advisory when functional tests pass', () => {
  const { result, summary } = runGate({ receipts: { en: makeReceipt('en', { drift: true }) } });
  assert.equal(result.status, 0, result.stderr);
  assert.ok(result.stdout.includes('Hosted UI runtime advisory'));
  assert.ok(summary.includes('advisory failed | 0 |'));
});

test('catalog completeness violation is never a runtime advisory', () => {
  const doc = makeReceipt('en', { drift: true });
  doc.budgetViolations = ['scoped run: result contains 1 cases for 2 selectors'];
  const { result } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('evidence-contract violations'));
});

test('missing budget violation is never a runtime advisory', () => {
  const doc = makeReceipt('en', { drift: true });
  doc.budgetViolations = ['LibraryUITests/testLibrary(): missing runtime budget'];
  const { result } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('evidence-contract violations'));
});

test('runtime advisory must name a case in the receipt', () => {
  const doc = makeReceipt('en', { drift: true });
  doc.budgetViolations = ['ForgedUITests/testUnknown(): 20.000s > 10.000s'];
  const { result } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('evidence-contract violations'));
});

test('duplicate test identity fails closed', () => {
  const doc = makeReceipt('en');
  doc.tests.push({ ...doc.tests[0] });
  doc.caseCount = 2;
  const { result } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('repeats a test case'));
});

test('nonpassing case is a product or test regression', () => {
  const { result } = runGate({ receipts: { en: makeReceipt('en', { result: 'Failed' }) } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('product-or-test-regression'));
});

test('missing receipt without known signature fails closed', () => {
  const { result, outputs } = runGate({ receipts: {} });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('infrastructure-or-harness'));
  assert.equal(outputs.verified, 'false');
});

test('exact known host failure is advisory and never verified', () => {
  const { result, outputs } = runGate({
    englishOutcome: 'failure',
    receipts: {},
    executions: {
      en: makeExecution('en', {
        classification: 'known-host-infrastructure',
        exitStatus: 65,
        runtimePresent: false,
        signature: 'automation-mode-timeout',
      }),
    },
  });
  assert.equal(result.status, 0, result.stderr);
  assert.ok(result.stdout.includes('infrastructure was unavailable'));
  assert.deepEqual(outputs, { verified: 'false', state: 'infrastructure-advisory' });
});

test('hosted timeout keeps its classification beside an empty lane receipt', () => {
  const { result, outputs } = runGate({
    englishOutcome: 'failure',
    receipts: {},
    executions: {
      en: makeExecution('en', {
        classification: 'known-host-infrastructure',
        exitStatus: 65,
        runtimePresent: false,
        signature: 'automation-mode-timeout',
      }),
    },
    extraArguments: ['--head-sha', 'a'.repeat(40), '--attempt', '1'],
  });
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(outputs, { verified: 'false', state: 'infrastructure-advisory' });
});

test('requested lane receipt that is missing fails a passing lane', () => {
  const { result, outputs } = runGate({
    extraArguments: ['--head-sha', 'a'.repeat(40), '--attempt', '1'],
  });
  assert.equal(result.status, 1, result.stdout);
  assert.ok(result.stderr.includes('lane receipt is unreadable'));
  assert.equal(outputs.verified, 'false');
});

test('harness self-test catches an omitted selector', () => {
  const doc = makeReceipt('en');
  doc.selectorCount = 2;
  doc.budgetStatus = 'failed';
  doc.budgetViolations = ['scoped run: result contains 1 cases for 2 selectors'];
  const { result, outputs } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('evidence-contract violations'));
  assert.equal(outputs.verified, 'false');
});

test('gate catches an omitted selector the producer did not report', () => {
  const doc = makeReceipt('en');
  doc.selectorCount = 2;
  const consistent = makeExecution('en');
  consistent.selectorCount = 2;
  const { result, outputs } = runGate({ receipts: { en: doc }, executions: { en: consistent } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('executed 1 of 2 selected cases'));
  assert.equal(outputs.verified, 'false');
});

test('complete run without selectors is not an omission', () => {
  const doc = makeReceipt('en');
  doc.selectorCount = 0;
  const unselected = makeExecution('en');
  unselected.selectorCount = 0;
  const { result } = runGate({ receipts: { en: doc }, executions: { en: unselected } });
  assert.equal(result.status, 0, result.stderr);
});

test('harness self-test catches zero tests', () => {
  const doc = makeReceipt('en');
  doc.caseCount = 0;
  doc.tests = [];
  const { result, outputs } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('case count differs'));
  assert.equal(outputs.verified, 'false');
});

test('harness self-test catches a crashed host', () => {
  const { result, outputs } = runGate({
    englishOutcome: 'failure',
    receipts: { en: makeReceipt('en', { result: 'Failed' }) },
  });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('product-or-test-regression'));
  assert.equal(outputs.verified, 'false');
});

test('harness self-test catches a cancelled lane', () => {
  const { result, outputs } = runGate({ englishOutcome: 'cancelled' });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('step outcome cancelled'));
  assert.equal(outputs.verified, 'false');
});

test('selected locale cannot be skipped', () => {
  const { result } = runGate({ englishOutcome: 'skipped' });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('step outcome skipped'));
});

test('hosted gate selects english only', () => {
  for (const locales of ['es', 'en es', 'es en', 'en en', '']) {
    const { result, outputs } = runGate({
      locales,
      receipts: { en: makeReceipt('en'), es: makeReceipt('es') },
    });
    assert.equal(result.status, 2);
    assert.ok(result.stderr.includes('unsupported selected locales'));
    assert.equal('verified' in outputs, false);
  }
});

test('stray spanish lane evidence fails closed', () => {
  const { result, summary, outputs } = runGate({
    receipts: { en: makeReceipt('en'), es: makeReceipt('es') },
    executions: { en: makeExecution('en'), es: makeExecution('es') },
  });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('es: unsupported locale lane produced hosted evidence'));
  assert.ok(summary.includes('| es | - | - | unsupported locale | - | - |'));
  assert.equal(outputs.verified, 'false');
});

test('nonpassing result violation is functional not malformed evidence', () => {
  const doc = makeReceipt('en', { result: 'Failed', drift: true });
  doc.budgetViolations = ['LibraryUITests/testLibrary(): result=Failed'];
  const { result } = runGate({ englishOutcome: 'failure', receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('product-or-test-regression'));
  assert.ok(!result.stderr.includes('evidence-contract violations'));
});

test('execution and runtime selector counts must match', () => {
  const doc = makeExecution('en');
  doc.selectorCount = 2;
  const { result } = runGate({ executions: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('selector counts disagree'));
});

test('valid activity boundary adjustment is visible and accepted', () => {
  const doc = makeReceipt('en');
  doc.tests[0].durationSeconds = 10.338;
  doc.testDurationSeconds = 10.338;
  doc.p50Seconds = 10.338;
  doc.p95Seconds = 10.338;
  doc.maximumSeconds = 10.338;
  doc.runtimeAdjustments = [{
    identifier: 'LibraryUITests/testLibrary()',
    reportedDurationSeconds: 40.353,
    attributedDurationSeconds: 10.338,
    excludedPreSetupSeconds: 30.013,
    excludedPostTeardownSeconds: 0.002,
    excludedHarnessSeconds: 30.015,
    reason: 'outside-test-activity-boundaries',
  }];

  const { result, summary } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 0, result.stderr);
  assert.ok(summary.includes('advisory passed | 1 |'));
});

test('forged runtime adjustment fails closed', () => {
  const doc = makeReceipt('en');
  doc.runtimeAdjustments = [{
    identifier: 'LibraryUITests/testLibrary()',
    reportedDurationSeconds: 40.353,
    attributedDurationSeconds: 10.338,
    excludedPreSetupSeconds: 0.5,
    excludedPostTeardownSeconds: 0.5,
    excludedHarnessSeconds: 1.0,
    reason: 'outside-test-activity-boundaries',
  }];
  const { result } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('runtime adjustment values differ'));
});

test('split harness durations must sum to the total exclusion', () => {
  const doc = makeReceipt('en');
  doc.tests[0].durationSeconds = 10.338;
  doc.testDurationSeconds = 10.338;
  doc.p50Seconds = 10.338;
  doc.p95Seconds = 10.338;
  doc.maximumSeconds = 10.338;
  doc.runtimeAdjustments = [{
    identifier: 'LibraryUITests/testLibrary()',
    reportedDurationSeconds: 40.353,
    attributedDurationSeconds: 10.338,
    excludedPreSetupSeconds: 29.0,
    excludedPostTeardownSeconds: 0.002,
    excludedHarnessSeconds: 30.015,
    reason: 'outside-test-activity-boundaries',
  }];
  const { result } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('runtime adjustment values differ'));
});

test('unknown receipt keys fail closed', () => {
  const doc = makeReceipt('en');
  doc.unknown = true;
  const { result } = runGate({ receipts: { en: doc } });
  assert.equal(result.status, 1);
  assert.ok(result.stderr.includes('receipt shape differs'));
});

test('execution rejects invalid schema, classification, and signature types', () => {
  const rawDocuments = [
    JSON.stringify({ ...makeExecution('en'), schemaVersion: true }),
    JSON.stringify(makeExecution('en')).replace('"schemaVersion":1', '"schemaVersion":1.0'),
    JSON.stringify({ ...makeExecution('en'), classification: [] }),
    JSON.stringify({ ...makeExecution('en'), classification: {} }),
    ...[([], {}, 1, false)].map(() => null),
  ].filter(Boolean);
  for (const signature of [[], {}, 1, false]) {
    rawDocuments.push(JSON.stringify(makeExecution('en', {
      classification: 'known-host-infrastructure',
      exitStatus: 65,
      runtimePresent: false,
      signature,
    })));
  }
  for (const raw of rawDocuments) {
    const { result, outputs } = runGate({ rawExecutions: { en: raw } });
    assert.equal(result.status, 1, raw);
    assert.ok(result.stderr.includes('execution receipt is invalid'), result.stderr);
    assert.ok(!result.stderr.includes('Traceback'));
    assert.equal(outputs.verified, 'false');
  }
});

function runPipeline({
  locale = 'en',
  exitStatus = 0,
  result = true,
  runtime = 'passed',
  log = 'ordinary xcodebuild output',
  outcome = null,
} = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'ui-exec-pipeline-'));
  try {
    const logPath = join(dir, 'run.log');
    writeFileSync(logPath, log, 'utf8');
    const resultPath = join(dir, 'run.xcresult');
    if (result) mkdirSync(resultPath);
    const runtimePath = join(dir, `${locale}-runtime.json`);
    if (runtime === 'malformed') {
      writeFileSync(runtimePath, '{}', 'utf8');
    } else if (runtime !== null) {
      const doc = makeReceipt(locale, { result: runtime === 'failed' ? 'Failed' : 'Passed' });
      if (runtime === 'empty') {
        doc.caseCount = 0;
        doc.tests = [];
      }
      writeFileSync(runtimePath, JSON.stringify(doc), 'utf8');
    }
    const writer = spawnSync(
      process.execPath,
      [
        EXECUTION_SCRIPT,
        '--locale', locale,
        '--selector-count', '1',
        '--exit-status', String(exitStatus),
        '--log', logPath,
        '--result', resultPath,
        '--runtime-receipt', runtimePath,
        '--output', join(dir, `${locale}-execution.json`),
      ],
      { cwd: ROOT, encoding: 'utf8' },
    );
    const executionDoc = JSON.parse(readFileSync(join(dir, `${locale}-execution.json`), 'utf8'));
    const resolvedOutcome = outcome ?? (writer.status === 0 && exitStatus === 0 ? 'success' : 'failure');
    const summaryPath = join(dir, 'summary.md');
    const outputsPath = join(dir, 'outputs.txt');
    const gate = spawnSync(
      process.execPath,
      [
        SCRIPT,
        '--results', dir,
        '--locales', locale,
        '--english-outcome', resolvedOutcome,
        '--summary', summaryPath,
        '--github-output', outputsPath,
      ],
      { cwd: ROOT, encoding: 'utf8' },
    );
    return { writer, gate, executionDoc, outputs: parseOutputs(outputsPath) };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('interrupted writer receipts round-trip but never qualify', () => {
  for (const locale of ['en', 'es']) {
    for (const exitStatus of [0, 65]) {
      for (const result of [false, true]) {
        for (const runtime of [null, 'malformed', 'empty', 'passed', 'failed']) {
          const { writer, gate, executionDoc, outputs } = runPipeline({
            locale,
            exitStatus,
            result,
            runtime,
            log: 'PORTAVOZ_UI_INTERRUPTION_BLOCKED cleanup=complete reason=interruption\n'
              + 'Test Suite passed. Executed 0 tests, with 0 failures.',
          });
          assert.equal(writer.status, 2, writer.stderr);
          assert.equal(executionDoc.classification, 'evidence-failure');
          if (locale === 'es') {
            assert.equal(gate.status, 2, gate.stderr);
            assert.ok(gate.stderr.includes('unsupported selected locales'));
            assert.deepEqual(outputs, {});
            continue;
          }
          assert.equal(gate.status, 1, gate.stderr);
          assert.ok(gate.stderr.includes('unusable execution evidence'));
          assert.ok(!gate.stderr.includes('contradicts'));
          assert.deepEqual(outputs, {
            verified: 'false',
            state: 'regression-or-evidence-failure',
          });
        }
      }
    }
  }
});

test('interruption cannot be hidden by reported step outcome', () => {
  for (const cleanup of ['failed', 'absent']) {
    for (const outcome of ['success', 'skipped', 'cancelled']) {
      const { writer, gate, outputs } = runPipeline({
        outcome,
        log: `PORTAVOZ_UI_INTERRUPTION_BLOCKED cleanup=${cleanup} reason=modal-context\n`
          + 'Timed out while enabling automation mode',
      });
      assert.equal(writer.status, 2);
      assert.equal(gate.status, 1);
      assert.ok(gate.stderr.includes('unusable execution evidence'));
      assert.ok(!gate.stdout.includes('Hosted UI infrastructure advisory'));
      assert.equal(outputs.verified, 'false');
    }
  }
});

test('incomplete writer evidence is not a contradictory receipt', () => {
  for (const [result, runtime] of [[true, 'malformed'], [true, null], [false, 'passed']]) {
    const { writer, gate, executionDoc, outputs } = runPipeline({ result, runtime });
    assert.equal(writer.status, 0);
    assert.equal(executionDoc.classification, 'evidence-failure');
    assert.equal(gate.status, 1);
    assert.ok(gate.stderr.includes('unusable execution evidence'));
    assert.ok(!gate.stderr.includes('contradicts'));
    assert.equal(outputs.verified, 'false');
  }
});

test('empty or malformed runtime never becomes precase advisory or completion', () => {
  for (const runtime of ['empty', 'malformed']) {
    for (const exitStatus of [0, 65]) {
      const { writer, gate, executionDoc, outputs } = runPipeline({
        runtime,
        exitStatus,
        log: 'Timed out while enabling automation mode',
      });
      assert.equal(writer.status, 0, writer.stderr);
      assert.equal(executionDoc.classification, 'evidence-failure');
      assert.equal(gate.status, 1);
      assert.ok(gate.stderr.includes('unusable execution evidence'));
      assert.ok(!gate.stdout.includes('Hosted UI infrastructure advisory'));
      assert.equal(outputs.verified, 'false');
    }
  }
});

test('actual writer preserves success, failure, and precase advisory', () => {
  const cases = [
    [{}, 'completed', 0, 'true'],
    [{ runtime: 'failed' }, 'completed', 1, 'false'],
    [{ exitStatus: 70, runtime: null }, 'unclassified-failure', 1, 'false'],
    [{ exitStatus: 65, runtime: null, log: 'Timed out while enabling automation mode' }, 'known-host-infrastructure', 0, 'false'],
    [{ exitStatus: 65, log: 'Timed out while enabling automation mode' }, 'test-failure', 1, 'false'],
  ];
  for (const [args, classification, gateStatus, verified] of cases) {
    const { writer, gate, executionDoc, outputs } = runPipeline(args);
    assert.equal(writer.status, 0, writer.stderr);
    assert.equal(executionDoc.classification, classification);
    assert.equal(gate.status, gateStatus, gate.stderr);
    assert.equal(outputs.verified, verified);
  }
});

test('runtime receipt with invalid UTF-8 is unreadable, never repaired', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-ci-gate-utf8-'));
  try {
    const path = join(dir, 'en-runtime.json');
    const [head, tail] = JSON.stringify(makeReceipt('en')).split('LibraryUITests');
    writeFileSync(path, Buffer.concat([Buffer.from(head), Buffer.from([0xff]), Buffer.from(tail)]));
    assert.throws(
      () => loadReceipt(path, 'en'),
      (error) => error instanceof GateError && error.message === 'en: runtime receipt is unreadable',
    );

    const executionPath = join(dir, 'en-execution.json');
    const [before, after] = JSON.stringify(makeExecution('en')).split('"logSHA256":"');
    writeFileSync(executionPath, Buffer.concat([
      Buffer.from(`${before}"logSHA256":"`), Buffer.from([0xff]), Buffer.from(after),
    ]));
    assert.throws(
      () => loadExecution(executionPath, 'en'),
      (error) => error instanceof GateError && error.message === 'en: execution receipt is unreadable',
    );

    // The same broken byte on both sides must not compare as equal evidence.
    const broken = (document) => Buffer.concat(
      JSON.stringify(document).split('LibraryUITests').flatMap(
        (part, index) => (index === 0 ? [Buffer.from(part)] : [Buffer.from([0xff]), Buffer.from(part)]),
      ),
    );
    const receipt = makeReceipt('en');
    writeFileSync(path, broken(receipt));
    writeFileSync(join(dir, 'en-lane.json'), broken({
      sha: 'a'.repeat(40),
      attempt: 1,
      selection: { selected: receipt.tests.map((testCase) => testCase.identifier) },
      executed: receipt.tests.map((testCase) => ({ identifier: testCase.identifier })),
      notExecuted: [],
    }));
    assert.equal(
      laneReceiptProblem(dir, 'en', 'a'.repeat(40), '1'),
      'en: evidence-contract: lane receipt is unreadable',
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
