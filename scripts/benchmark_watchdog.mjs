#!/usr/bin/env node
// One directly owned deadline process for a disposable benchmark launcher.
//
// The shell owner cancels and reaps this PID after the launcher finishes. Unlike
// `(sleep N; ...) &`, cancellation cannot strand a timer holding stdout open.
// Only the caller's still-owned launcher may be signalled; app cleanup remains
// with the shell owner. Parent death also ends the waiting timer within one second.

import {spawnSync} from 'node:child_process';
import {closeSync, constants, fchmodSync, openSync, realpathSync, writeSync} from 'node:fs';
import {isAbsolute} from 'node:path';
import {fileURLToPath} from 'node:url';

export const KILL_GRACE_SECONDS = 5.0;

const defaultDeps = {
  getppid: () => process.ppid,
  monotonic: () => Number(process.hrtime.bigint()) / 1e9,
  sleep: seconds => new Promise(done => setTimeout(done, Math.max(0, Math.ceil(seconds * 1000)))),
  runPs: pid =>
    spawnSync('/bin/ps', ['-p', String(pid), '-o', 'ppid='], {
      encoding: 'utf8',
      timeout: 5_000,
    }),
  kill: (pid, signalName) => process.kill(pid, signalName),
};

export async function waitForDeadline(seconds, ownerPid, deps = defaultDeps) {
  const deadline = deps.monotonic() + seconds;
  while (deps.getppid() === ownerPid) {
    const remaining = deadline - deps.monotonic();
    if (remaining <= 0) {
      return true;
    }
    await deps.sleep(Math.min(remaining, 1.0));
  }
  return false;
}

export function isOwnedLauncher(pid, ownerPid, deps = defaultDeps) {
  const result = deps.runPs(pid);
  if (result.error) {
    throw result.error;
  }
  return result.status === 0 && String(result.stdout ?? '').trim() === String(ownerPid);
}

export function signalLauncher(pid, ownerPid, signalName, deps = defaultDeps) {
  if (isOwnedLauncher(pid, ownerPid, deps)) {
    try {
      deps.kill(pid, signalName);
    } catch (error) {
      if (!error || error.code !== 'ESRCH') {
        throw error;
      }
    }
  }
}

export async function run(pid, seconds, marker, deps = defaultDeps) {
  const merged = {...defaultDeps, ...deps};
  const checkOwned = merged.isOwnedLauncher ?? ((p, o) => isOwnedLauncher(p, o, merged));
  const wait = merged.waitForDeadline ?? ((s, o) => waitForDeadline(s, o, merged));
  const sendSignal =
    merged.signalLauncher ??
    ((p, o, sig) => {
      if (checkOwned(p, o)) {
        try {
          merged.kill(p, sig);
        } catch (error) {
          if (!error || error.code !== 'ESRCH') {
            throw error;
          }
        }
      }
    });

  if (typeof pid !== 'number' || !Number.isInteger(pid) || !(pid > 1 && pid < 2 ** 31)) {
    throw new RangeError('launcher PID must identify one process');
  }
  if (typeof seconds !== 'number' || !Number.isFinite(seconds) || !(seconds > 0 && seconds <= 7_230)) {
    throw new RangeError('deadline must be finite and within the benchmark bound');
  }
  if (typeof marker !== 'string' || !isAbsolute(marker)) {
    throw new RangeError('timeout marker must use an absolute scratch path');
  }
  const ownerPid = merged.getppid();
  if (ownerPid <= 1) {
    return;
  }
  if (!(await wait(seconds, ownerPid))) {
    return;
  }
  if (!checkOwned(pid, ownerPid)) {
    return;
  }

  let markerError = null;
  let fd;
  try {
    fd = openSync(marker, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    fchmodSync(fd, 0o600);
    writeSync(fd, 'timed-out\n', null, 'utf8');
  } catch (error) {
    markerError = error;
  } finally {
    if (fd !== undefined) {
      closeSync(fd);
    }
  }

  // A marker I/O failure is also terminal. Never leave the caller waiting
  // forever merely because its diagnostic could not be published.
  sendSignal(pid, ownerPid, 'SIGTERM');
  if (await wait(KILL_GRACE_SECONDS, ownerPid)) {
    sendSignal(pid, ownerPid, 'SIGKILL');
  }
  if (markerError !== null) {
    throw markerError;
  }
}

function parseArgs(argv) {
  const values = {};
  for (let i = 0; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--pid' || token === '--timeout' || token === '--marker') {
      if (i + 1 >= argv.length) {
        throw new RangeError(`missing value for ${token}`);
      }
      values[token.slice(2)] = argv[i + 1];
      i += 1;
    } else if (token.startsWith('--pid=')) {
      values.pid = token.slice('--pid='.length);
    } else if (token.startsWith('--timeout=')) {
      values.timeout = token.slice('--timeout='.length);
    } else if (token.startsWith('--marker=')) {
      values.marker = token.slice('--marker='.length);
    } else {
      throw new RangeError(`unexpected argument: ${token}`);
    }
  }
  if (values.pid === undefined || values.timeout === undefined || values.marker === undefined) {
    throw new RangeError('usage: benchmark_watchdog.mjs --pid PID --timeout SECONDS --marker PATH');
  }
  if (!/^-?\d+$/.test(values.pid)) {
    throw new RangeError('launcher PID must be an integer');
  }
  const pid = Number.parseInt(values.pid, 10);
  const timeout = Number(values.timeout);
  return {pid, timeout, marker: values.marker};
}

export async function main(argv = process.argv.slice(2)) {
  try {
    const {pid, timeout, marker} = parseArgs(argv);
    await run(pid, timeout, marker);
    return 0;
  } catch {
    // No process metadata, paths, or raw errors enter qualification output.
    process.stderr.write('benchmark watchdog failed\n');
    return 64;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(await main());
}
