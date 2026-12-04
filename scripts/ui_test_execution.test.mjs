import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import { runtimeCaseCount } from './ui_test_execution.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const SCRIPT = join(ROOT, 'scripts', 'ui_test_execution.mjs');

function runWriter({
  exitStatus,
  log = 'ordinary xcodebuild output',
  result = false,
  runtimeCases = null,
  precreateOutput = false,
}) {
  const dir = mkdtempSync(join(tmpdir(), 'ui-test-exec-'));
  try {
    const logPath = join(dir, 'run.log');
    writeFileSync(logPath, log, 'utf8');
    const resultPath = join(dir, 'run.xcresult');
    if (result) mkdirSync(resultPath);
    const runtimePath = join(dir, 'runtime.json');
    if (runtimeCases !== null) {
      writeFileSync(
        runtimePath,
        JSON.stringify({
          caseCount: runtimeCases,
          tests: Array.from({ length: runtimeCases }, (_, index) => ({
            identifier: `test-${index}`,
          })),
        }),
        'utf8',
      );
    }
    const output = join(dir, 'execution.json');
    if (precreateOutput) {
      writeFileSync(output, 'existing', 'utf8');
    }
    const completed = spawnSync(
      process.execPath,
      [
        SCRIPT,
        '--locale', 'en',
        '--selector-count', '1',
        '--exit-status', String(exitStatus),
        '--log', logPath,
        '--result', resultPath,
        '--runtime-receipt', runtimePath,
        '--output', output,
      ],
      { cwd: ROOT, encoding: 'utf8' },
    );
    const document = !precreateOutput && existsSync(output)
      ? JSON.parse(readFileSync(output, 'utf8'))
      : null;
    return { completed, document };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('complete invocation requires result and runtime receipts', () => {
  const { completed, document } = runWriter({
    exitStatus: 0,
    result: true,
    runtimeCases: 1,
  });

  assert.equal(completed.status, 0, completed.stderr);
  assert.equal(document.classification, 'completed');
  assert.equal(document.failureSignature, null);
  assert.equal(document.logSHA256.length, 64);
});

test('interruption stop cannot be hidden by worker restart or success', () => {
  for (const exitStatus of [0, 65]) {
    for (const cleanup of ['complete', 'failed', 'absent']) {
      for (const runtimeCases of [null, 0, 1]) {
        const { completed, document } = runWriter({
          exitStatus,
          log: `PORTAVOZ_UI_INTERRUPTION_BLOCKED cleanup=${cleanup} reason=keyboard-owner\n`
            + 'Test Suite passed. Executed 0 tests, with 0 failures.',
          result: true,
          runtimeCases,
        });
        assert.equal(completed.status, 2, completed.stderr);
        assert.equal(document.classification, 'evidence-failure');
        assert.equal(document.failureSignature, null);
      }
    }
  }
});

test('exact automation mode timeout is host infrastructure', () => {
  const { completed, document } = runWriter({
    exitStatus: 65,
    log: 'error: Timed out while enabling automation mode',
    result: true,
  });

  assert.equal(completed.status, 0, completed.stderr);
  assert.equal(document.classification, 'known-host-infrastructure');
  assert.equal(document.failureSignature, 'automation-mode-timeout');
});

test('zero-case receipt beside a bundle is unusable evidence', () => {
  const { completed, document } = runWriter({
    exitStatus: 65,
    log: 'error: Timed out while enabling automation mode',
    result: true,
    runtimeCases: 0,
  });

  assert.equal(completed.status, 0, completed.stderr);
  assert.equal(document.classification, 'evidence-failure');
  assert.equal(document.failureSignature, null);
});

test('any executed case keeps failure in the test lane', () => {
  const { completed, document } = runWriter({
    exitStatus: 65,
    log: 'Timed out while enabling automation mode',
    result: true,
    runtimeCases: 1,
  });

  assert.equal(completed.status, 0, completed.stderr);
  assert.equal(document.classification, 'test-failure');
  assert.equal(document.failureSignature, null);
});

test('unknown nonzero exit never becomes an advisory', () => {
  const { completed, document } = runWriter({ exitStatus: 70 });

  assert.equal(completed.status, 0, completed.stderr);
  assert.equal(document.classification, 'unclassified-failure');
});

test('success without complete evidence is not completed', () => {
  const { completed, document } = runWriter({ exitStatus: 0, result: true });

  assert.equal(completed.status, 0, completed.stderr);
  assert.equal(document.classification, 'evidence-failure');
});

test('existing receipt is never replaced', () => {
  const { completed } = runWriter({
    exitStatus: 0,
    result: true,
    runtimeCases: 1,
    precreateOutput: true,
  });

  assert.equal(completed.status, 2);
  assert.match(completed.stderr, /already exists/);
});

test('runtime receipt count types only its own field and rejects invalid UTF-8', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-test-exec-count-'));
  try {
    const nested = join(dir, 'nested.json');
    writeFileSync(nested, '{"caseCount":1,"tests":[{"detail":{"caseCount":1.5}}]}', 'utf8');
    assert.equal(runtimeCaseCount(nested), 1);

    const fractional = join(dir, 'fractional.json');
    writeFileSync(fractional, '{"caseCount":1.0,"tests":[{}]}', 'utf8');
    assert.equal(runtimeCaseCount(fractional), null);

    const invalid = join(dir, 'invalid.json');
    writeFileSync(invalid, Buffer.concat([
      Buffer.from('{"caseCount":1,"tests":[{"identifier":"'),
      Buffer.from([0xff]),
      Buffer.from('"}]}'),
    ]));
    assert.equal(runtimeCaseCount(invalid), null);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
