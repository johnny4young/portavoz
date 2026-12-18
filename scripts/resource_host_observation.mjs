#!/usr/bin/env node
/**
 * Observe a finite host window without storing executable names, PIDs or arguments.
 *
 * This is diagnostic context, NOT readiness, phase-level attribution or a gate.
 * Run in a separately owned terminal alongside a bounded resource experiment.
 * It samples closed CPU contributor classes every two seconds, never stops other
 * processes, ends on parent death, and retains interruption as adverse evidence.
 */

import {randomBytes} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {
  closeSync,
  constants,
  fsyncSync,
  linkSync,
  lstatSync,
  mkdirSync,
  openSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import {dirname, isAbsolute, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {parseProcessCpu} from './perf_host_readiness.mjs';
import {compareCodePoints} from './strict_json.mjs';

export const INTERVAL_SECONDS = 2.0;
export const MAXIMUM_DURATION_SECONDS = 900;

function roundTo(value, decimals) {
  const factor = 10 ** decimals;
  return Math.round((value + Number.EPSILON) * factor) / factor;
}

function sortKeysDeep(value) {
  if (value === null || typeof value === 'boolean' || typeof value === 'string') {
    return value;
  }
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) {
      throw new Error('non-finite number');
    }
    return value;
  }
  if (Array.isArray(value)) {
    return value.map((item) => sortKeysDeep(item));
  }
  if (typeof value === 'object') {
    const sorted = {};
    for (const key of Object.keys(value).sort(compareCodePoints)) {
      sorted[key] = sortKeysDeep(value[key]);
    }
    return sorted;
  }
  throw new Error('unsupported JSON value');
}

function defaultRunPs(command, options) {
  const result = spawnSync(command[0], command.slice(1), {
    encoding: 'utf8',
    timeout: (options?.timeout ?? 2) * 1000,
    maxBuffer: 16 * 1024 * 1024,
  });
  if (result.error) {
    throw result.error;
  }
  if (result.status !== 0) {
    const error = new Error(`ps exited with status ${result.status}`);
    error.code = 'EPSFAIL';
    throw error;
  }
  return {stdout: result.stdout ?? ''};
}

export function snapshot({runCommand = defaultRunPs} = {}) {
  const result = runCommand(['/bin/ps', '-A', '-o', 'pcpu=,comm='], {timeout: 2});
  const [total, interference, contributors, active] = parseProcessCpu(result.stdout);
  if (!Number.isFinite(total) || !Number.isFinite(interference)) {
    throw new Error('invalid CPU inventory');
  }
  return {
    totalCPUPercent: total,
    recognizedInterferenceCPUPercent: interference,
    contributors: Object.fromEntries(contributors),
    activePortavozAppCount: active,
  };
}

function defaultMonotonic() {
  return Number(process.hrtime.bigint()) / 1_000_000_000;
}

export function createStopEvent() {
  let set = false;
  let waiter = null;
  return {
    isSet() {
      return set;
    },
    set() {
      set = true;
      if (waiter !== null) {
        const wake = waiter;
        waiter = null;
        wake();
      }
    },
    wait(seconds) {
      if (set) {
        return Promise.resolve();
      }
      const ms = Math.max(0, Math.round(seconds * 1000));
      return new Promise((resolvePromise) => {
        const timer = setTimeout(() => {
          if (waiter === wake) {
            waiter = null;
          }
          resolvePromise();
        }, ms);
        const wake = () => {
          clearTimeout(timer);
          resolvePromise();
        };
        waiter = wake;
      });
    },
  };
}

export async function observe(
  duration,
  stopped,
  {
    read = snapshot,
    now = defaultMonotonic,
    parentAlive = () => true,
  } = {},
) {
  if (
    typeof duration !== 'number'
    || !Number.isInteger(duration)
    || duration < 2
    || duration > MAXIMUM_DURATION_SECONDS
  ) {
    throw new RangeError('duration must be an integer between 2 and 900 seconds');
  }
  const started = now();
  const samples = [];
  let errors = 0;
  let outcome = 'window-ended';
  // The sample bound is independent of scheduler delay or injected clocks.
  const iterations = Math.ceil(duration / INTERVAL_SECONDS);
  for (let index = 0; index < iterations; index += 1) {
    if (!parentAlive()) {
      outcome = 'parent-lost';
      break;
    }
    if (stopped.isSet()) {
      outcome = 'interrupted';
      break;
    }
    if (now() - started >= duration) {
      break;
    }
    try {
      const row = read();
      row.elapsedMilliseconds = roundTo((now() - started) * 1_000, 3);
      samples.push(row);
    } catch {
      errors += 1;
    }
    const remaining = duration - (now() - started);
    if (remaining > 0) {
      await stopped.wait(Math.min(INTERVAL_SECONDS, remaining));
    }
  }
  if (stopped.isSet()) {
    outcome = 'interrupted';
  } else if (!parentAlive()) {
    outcome = 'parent-lost';
  }
  const elapsed = now() - started;
  if (!Number.isFinite(elapsed) || elapsed < 0) {
    throw new RangeError('invalid monotonic observation clock');
  }
  if (outcome === 'window-ended' && elapsed < duration) {
    outcome = 'incomplete-window';
  }
  return {
    schemaVersion: 1,
    kind: 'resource-host-window',
    qualificationAuthority: false,
    phaseAttributionAvailable: false,
    requestedDurationSeconds: duration,
    elapsedMilliseconds: roundTo(elapsed * 1_000, 3),
    sampleIntervalSeconds: INTERVAL_SECONDS,
    sampleErrors: errors,
    outcome,
    samples,
  };
}

export function writeObservation(document, output) {
  const target = String(output);
  if (!isAbsolute(target)) {
    throw new RangeError('output must use an absolute scratch path');
  }
  const data = `${JSON.stringify(sortKeysDeep(document), null, 2)}\n`;
  const parent = dirname(target);
  mkdirSync(parent, {mode: 0o700, recursive: true});
  let temporary = null;
  let fd = null;
  for (let attempt = 0; attempt < 16; attempt += 1) {
    const candidate = join(parent, `.host-observation-${randomBytes(6).toString('hex')}`);
    try {
      fd = openSync(candidate, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
      temporary = candidate;
      break;
    } catch (error) {
      if (error && error.code === 'EEXIST') {
        continue;
      }
      throw error;
    }
  }
  if (fd === null || temporary === null) {
    throw new Error('unable to create temporary host observation file');
  }
  try {
    writeFileSync(fd, data, 'utf8');
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    // Atomic no-replace publication, including a pre-existing symlink.
    linkSync(temporary, target);
  } finally {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore close errors during cleanup.
      }
    }
    rmSync(temporary, {force: true});
  }
}

function pathExistsOrSymlink(target) {
  try {
    lstatSync(target);
    return true;
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      return false;
    }
    throw error;
  }
}

export async function main(
  argv = process.argv.slice(2),
  {stderr = process.stderr} = {},
) {
  let rawDuration = null;
  let outputPath = null;
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (token === '--duration' && index + 1 < argv.length) {
      index += 1;
      rawDuration = argv[index];
    } else if (token.startsWith('--duration=')) {
      rawDuration = token.slice('--duration='.length);
    } else if (token === '--output' && index + 1 < argv.length) {
      index += 1;
      outputPath = argv[index];
    } else if (token.startsWith('--output=')) {
      outputPath = token.slice('--output='.length);
    } else {
      stderr.write('resource host observation failed\n');
      return 64;
    }
  }
  if (rawDuration === null || outputPath === null || !/^[+-]?\d+$/.test(rawDuration.trim())) {
    stderr.write('resource host observation failed\n');
    return 64;
  }
  const duration = Number.parseInt(rawDuration, 10);
  const stopped = createStopEvent();
  const owner = process.ppid;
  const onSignal = () => stopped.set();
  for (const sig of ['SIGTERM', 'SIGINT', 'SIGHUP']) {
    process.on(sig, onSignal);
  }
  try {
    if (owner <= 1 || !isAbsolute(outputPath) || pathExistsOrSymlink(outputPath)) {
      throw new RangeError('invalid observation owner or output');
    }
    const document = await observe(duration, stopped, {
      parentAlive: () => process.ppid === owner,
    });
    writeObservation(document, outputPath);
    return document.outcome === 'window-ended'
      && document.sampleErrors === 0
      && document.samples.length > 0
      ? 0
      : 1;
  } catch {
    // Never serialize raw subprocess errors, paths or process inventory.
    stderr.write('resource host observation failed\n');
    return 64;
  } finally {
    for (const sig of ['SIGTERM', 'SIGINT', 'SIGHUP']) {
      process.off(sig, onSignal);
    }
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = await main();
}
