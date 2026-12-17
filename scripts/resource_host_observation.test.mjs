/** Content-free, bounded observational evidence is never resource authority. */

import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {
  existsSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';

import * as observation from './resource_host_observation.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');

class FakeClock {
  constructor() {
    this.instant = 0.0;
    this.stopped = false;
  }

  now() {
    return this.instant;
  }

  wait(seconds) {
    this.instant += seconds;
  }

  isSet() {
    return this.stopped;
  }
}

test('snapshot retains only closed classes and numeric counts', () => {
  const raw = '30.0 /private/user/secret/node\n10.0 /secret/portavoz-app\n0.5 private-document\n';
  let capturedCommand = null;
  let capturedOptions = null;
  const result = observation.snapshot({
    runCommand: (command, options) => {
      capturedCommand = command;
      capturedOptions = options;
      return {stdout: raw};
    },
  });
  assert.deepEqual(result.contributors, {'javascript-runtime': 30.0});
  assert.equal(result.activePortavozAppCount, 1);
  assert.equal(result.totalCPUPercent, 40.5);
  const encoded = JSON.stringify(result);
  for (const content of ['secret', 'private', 'node', 'document']) {
    assert.equal(encoded.includes(content), false);
  }
  assert.equal(capturedOptions.timeout, 2);
  assert.equal(capturedCommand.join(' ').includes('args='), false);
});

test('finite window has bounded samples and no qualification authority', async () => {
  const clock = new FakeClock();
  const receipt = await observation.observe(6, clock, {
    read: () => ({totalCPUPercent: 1}),
    now: () => clock.now(),
  });
  assert.equal(receipt.samples.length, 3);
  assert.equal(receipt.elapsedMilliseconds, 6_000);
  assert.equal(receipt.outcome, 'window-ended');
  assert.equal(receipt.qualificationAuthority, false);
  assert.equal(receipt.phaseAttributionAvailable, false);
  assert.equal(receipt.sampleErrors, 0);
});

test('missing ps and cancellation or parent loss remain adverse', async () => {
  const clock = new FakeClock();
  const receipt = await observation.observe(4, clock, {
    read: () => {
      const error = new Error('private');
      error.code = 'ENOENT';
      throw error;
    },
    now: () => clock.now(),
  });
  assert.equal(receipt.sampleErrors, 2);
  assert.deepEqual(receipt.samples, []);
  assert.equal(JSON.stringify(receipt).includes('private'), false);

  clock.stopped = true;
  const interrupted = await observation.observe(4, clock, {
    read: () => ({}),
    now: () => clock.now(),
  });
  assert.equal(interrupted.outcome, 'interrupted');

  clock.stopped = false;
  const orphaned = await observation.observe(4, clock, {
    read: () => ({}),
    now: () => clock.now(),
    parentAlive: () => false,
  });
  assert.equal(orphaned.outcome, 'parent-lost');
});

test('duration and stalled clock cannot create unbounded sampling', async () => {
  for (const value of [true, 1, 901, Number.POSITIVE_INFINITY, 4.5]) {
    await assert.rejects(() => observation.observe(value, new FakeClock()), RangeError);
  }
  const clock = new FakeClock();
  clock.wait = () => {};
  const receipt = await observation.observe(4, clock, {
    read: () => ({}),
    now: () => clock.now(),
  });
  assert.equal(receipt.samples.length, 2);
  assert.equal(receipt.outcome, 'incomplete-window');
});

test('atomic write never overwrites existing evidence', () => {
  const temp = mkdtempSync(join(tmpdir(), 'resource-host-obs-'));
  try {
    const filePath = join(temp, 'host.json');
    observation.writeObservation({valid: true}, filePath);
    const original = readFileSync(filePath);
    assert.throws(
      () => observation.writeObservation({valid: false}, filePath),
      (error) => error && error.code === 'EEXIST',
    );
    assert.deepEqual(readFileSync(filePath), original);
    assert.equal(statSync(filePath).mode & 0o777, 0o600);
    assert.deepEqual(readdirSync(temp), ['host.json']);
    assert.throws(() => observation.writeObservation({}, 'relative.json'), RangeError);
  } finally {
    rmSync(temp, {recursive: true, force: true});
  }
});

test('CLI refuses invalid duration without creating output', () => {
  const temp = mkdtempSync(join(tmpdir(), 'resource-host-cli-'));
  try {
    const filePath = join(temp, 'host.json');
    const result = spawnSync(
      process.execPath,
      [join(ROOT, 'scripts', 'resource_host_observation.mjs'), '--duration', '901', '--output', filePath],
      {encoding: 'utf8', timeout: 5000},
    );
    assert.equal(result.status, 64);
    assert.equal(existsSync(filePath), false);
    assert.equal(result.stderr.includes(temp), false);
  } finally {
    rmSync(temp, {recursive: true, force: true});
  }
});

test('resource collection requires sidecars for each recording family', () => {
  const source = readFileSync(join(ROOT, 'scripts', 'run-resource-baseline.sh'), 'utf8');
  assert.equal(source.split('--bench-resource-live-work').length - 1, 3);
  for (const name of ['recording', 'recording-plus-indexing', 'recording-plus-batch']) {
    assert.ok(source.includes(`$fragments/${name}-live-work-$run.json`));
  }
  assert.equal(source.includes('--host-observation'), false);
});
