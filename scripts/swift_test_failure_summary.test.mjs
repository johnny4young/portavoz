import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync, rmSync, truncateSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {
  FailureSummaryError,
  MAXIMUM_LOG_BYTES,
  failedTestIdentifiers,
  loadPrivateLog,
  main,
} from './swift_test_failure_summary.mjs';

function captureStderr() {
  let err = '';
  return {
    stderr: {write(chunk) { err += chunk; }},
    get err() { return err; },
  };
}

test('assertion and case lines collapse to one identifier', () => {
  const log = `
/repo/Tests/ExampleTests.swift:42: error: -[PortavozTests.ExampleTests testFails] : XCTAssertEqual failed: ("private payload")
Test Case '-[PortavozTests.ExampleTests testFails]' failed (0.100 seconds).
`;
  assert.deepEqual(failedTestIdentifiers(log), ['PortavozTests.ExampleTests/testFails']);
});

test('multiple failures keep first observed order', () => {
  const log = `
Test Case '-[PortavozTests.SecondTests testB]' failed (0.100 seconds).
/repo/Tests.swift:2: error: -[PortavozTests.FirstTests testA] : failure
Test Case '-[PortavozTests.FirstTests testA]' failed (0.100 seconds).
`;
  assert.deepEqual(failedTestIdentifiers(log), [
    'PortavozTests.SecondTests/testB',
    'PortavozTests.FirstTests/testA',
  ]);
});

test('malformed failure text is not reflected', () => {
  const payload = 'private transcript must never be printed';
  const log = `Fatal error: ${payload}\n`;
  assert.deepEqual(failedTestIdentifiers(log), []);
  const dir = mkdtempSync(join(tmpdir(), 'swift-fail-sum-'));
  try {
    const file = join(dir, 'swift.log');
    writeFileSync(file, log);
    const io = captureStderr();
    assert.equal(main([file], io), 0);
    assert.match(io.err, /failed_test=unavailable/);
    assert.equal(io.err.includes(payload), false);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('log loader rejects missing, empty, and oversized inputs', () => {
  const dir = mkdtempSync(join(tmpdir(), 'swift-fail-bound-'));
  try {
    assert.throws(() => loadPrivateLog(join(dir, 'missing.log')), FailureSummaryError);
    const empty = join(dir, 'empty.log');
    writeFileSync(empty, Buffer.alloc(0));
    assert.throws(() => loadPrivateLog(empty), FailureSummaryError);
    const oversized = join(dir, 'oversized.log');
    writeFileSync(oversized, Buffer.alloc(0));
    truncateSync(oversized, MAXIMUM_LOG_BYTES + 1);
    assert.throws(() => loadPrivateLog(oversized), FailureSummaryError);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI emits only content-free identifier and rejects wrong arg count', () => {
  const payload = 'private transcript must never be printed';
  const dir = mkdtempSync(join(tmpdir(), 'swift-fail-cli-'));
  try {
    const file = join(dir, 'swift.log');
    writeFileSync(
      file,
      `/repo/Test.swift:1: error: -[PortavozTests.ExampleTests testFails] : XCTAssertEqual failed: ${payload}\n`,
    );
    const io = captureStderr();
    assert.equal(main([file], io), 0);
    assert.match(io.err, /failed_test=PortavozTests\.ExampleTests\/testFails/);
    assert.equal(io.err.includes(payload), false);

    const bad = captureStderr();
    assert.equal(main([], bad), 64);
    assert.match(bad.err, /usage:/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
