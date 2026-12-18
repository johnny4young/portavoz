import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {hostedSeconds, main, nearestRankP90} from './ui_test_hosted_seconds.mjs';

test('hosted seconds take the nearest-rank p90 of each case', () => {
  const logs = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 20.0]
    .map(value => `Test Case '-[PortavozUITests.AUITests testOne]' passed (${value} seconds).\n`);
  assert.deepEqual(hostedSeconds(logs), {'AUITests/testOne()': 9.0});
  assert.equal(nearestRankP90([3.0, 1.0, 2.0]), 3.0);
});

test('hosted seconds rounds p90 to one decimal and reads failed cases', () => {
  const logs = [
    "Test case '-[PortavozUITests.BUITests testTwo]' failed on 'My Mac' (12.34 seconds).\n",
    "Test Case '-[PortavozUITests.AUITests testAlpha]' passed (4.56 seconds).\n",
  ];
  assert.deepEqual(hostedSeconds(logs), {
    'AUITests/testAlpha()': 4.6,
    'BUITests/testTwo()': 12.3,
  });
});

test('CLI prints JSON from log files and rejects empty args', () => {
  const dir = mkdtempSync(join(tmpdir(), 'hosted-sec-'));
  try {
    const file = join(dir, 'night.log');
    writeFileSync(file, "Test Case '-[PortavozUITests.AUITests testOne]' passed (7.25 seconds).\n");
    let out = '';
    let err = '';
    assert.equal(main([file], {stdout: {write(c) { out += c; }}, stderr: {write(c) { err += c; }}}), 0);
    assert.deepEqual(JSON.parse(out), {'AUITests/testOne()': 7.3});
    assert.equal(main([], {stdout: {write() {}}, stderr: {write(c) { err += c; }}}), 64);
    assert.match(err, /usage:/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI fails without output when the logs hold no test cases', () => {
  const dir = mkdtempSync(join(tmpdir(), 'hosted-sec-'));
  try {
    const file = join(dir, 'wrong-job.log');
    writeFileSync(file, 'Resolving package graph\nBuild succeeded\n');
    let out = '';
    let err = '';
    assert.equal(main([file], {stdout: {write(c) { out += c; }}, stderr: {write(c) { err += c; }}}), 65);
    assert.equal(out, '');
    assert.match(err, /no XCTest case timings/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
