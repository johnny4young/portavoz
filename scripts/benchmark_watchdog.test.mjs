import test from 'node:test';
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import fs, {
  chmodSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import {syncBuiltinESMExports} from 'node:module';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  run,
  signalLauncher,
  waitForDeadline,
} from './benchmark_watchdog.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));

function sleepMs(ms) {
  return new Promise(done => setTimeout(done, ms));
}

async function assertOwnerClosesPipe(
  filename,
  fnName,
  {expires = false, cancelled = false, guardFails = false} = {},
) {
  const source = readFileSync(join(ROOT, 'scripts', filename), 'utf8');
  const bodyMatch = new RegExp(`^${fnName}\\(\\) \\{\\n[\\s\\S]*?^\\}`, 'm').exec(source);
  assert.ok(bodyMatch, `missing ${fnName} in ${filename}`);
  const cleanupMatch = /^cleanup\(\) \{\n[\s\S]*?^\}/m.exec(source);
  assert.ok(cleanupMatch, `missing cleanup in ${filename}`);
  const traps = [...source.slice(0, bodyMatch.index).matchAll(/^trap .+$/gm)].map(m => m[0]);

  const directory = mkdtempSync(join(tmpdir(), 'portavoz-watchdog-test-'));
  try {
    const ready = join(directory, 'timer-ready');
    for (const [name, executable] of [
      ['sleep', '/bin/sleep'],
      ['node', process.execPath],
    ]) {
      const wrapper = join(directory, name);
      writeFileSync(
        wrapper,
        '#!/bin/bash\nprintf ready > "$WATCHDOG_READY"\n' +
          (guardFails && name === 'node' ? 'exit 78\n' : `exec "${executable}" "$@"\n`),
        'utf8',
      );
      chmodSync(wrapper, 0o700);
    }

    const targetReady = join(directory, 'target-ready');
    const targetTerminated = join(directory, 'target-terminated');
    const waiter = join(directory, 'wait.mjs');
    writeFileSync(
      waiter,
      [
        "import {existsSync, writeFileSync} from 'node:fs';",
        "process.on('SIGTERM', () => {",
        "  writeFileSync(process.env.TARGET_TERMINATED, 'exit-zero', 'utf8');",
        '  process.exit(0);',
        '});',
        "writeFileSync(process.env.TARGET_READY, '', 'utf8');",
        'const ready = process.env.WATCHDOG_READY;',
        'const deadline = Date.now() + 3000;',
        'while (!existsSync(ready)) {',
        '  if (Date.now() >= deadline) process.exit(77);',
        '  await new Promise(done => setTimeout(done, 10));',
        '}',
        ...(expires || cancelled ? ['setInterval(() => {}, 1000);'] : []),
      ].join('\n') + '\n',
      'utf8',
    );

    const command = [
      'set -euo pipefail',
      'ROOT="$REPOSITORY_ROOT"; RUN_ROOT="$WATCHDOG_DIRECTORY"',
      'APP="$RUN_ROOT/Disposable.app"; APP_EXECUTABLE="$APP/Contents/MacOS/probe"',
      expires ? 'PROCESS_TIMEOUT=-29; TIMEOUT_SECONDS=-4' : 'PROCESS_TIMEOUT=-10; TIMEOUT_SECONDS=15',
      'ACTIVE_PID=""; GUARD_PID=""; ACTIVE_GUARD_PID=""; ACTIVE_LAUNCH_PID=""',
      'terminate_benchmark_processes() { :; }',
      'terminate_probe_processes() { :; }',
      'fail() { echo "$*" >&2; exit 64; }',
      'open() { exec "$REAL_NODE" "$WATCHDOG_DIRECTORY/wait.mjs"; }',
      'xcrun() { exec "$REAL_NODE" "$WATCHDOG_DIRECTORY/wait.mjs"; }',
      cleanupMatch[0],
      ...traps,
      bodyMatch[0],
      `${fnName} example`,
      'printf "owner completed\\n"',
    ].join('\n');

    const env = {
      ...process.env,
      PATH: `${directory}:${process.env.PATH}`,
      WATCHDOG_READY: ready,
      WATCHDOG_DIRECTORY: directory,
      REPOSITORY_ROOT: ROOT,
      REAL_NODE: process.execPath,
      TARGET_READY: targetReady,
      TARGET_TERMINATED: targetTerminated,
      PORTAVOZ_KEEP_RESOURCE_BENCH: '1',
      PORTAVOZ_KEEP_LEAK_BENCH: '1',
    };

    const child = spawn('/bin/bash', ['-c', command], {
      env,
      detached: true,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let stdout = '';
    let stderr = '';
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', chunk => {
      stdout += chunk;
    });
    child.stderr.on('data', chunk => {
      stderr += chunk;
    });

    const closed = new Promise(done => {
      child.on('close', (code, signal) => done({code, signal}));
    });

    try {
      if (cancelled) {
        const deadline = Date.now() + 3000;
        while (!(existsSync(ready) && existsSync(targetReady))) {
          assert.ok(Date.now() < deadline, 'target and deadline must be armed before cancellation');
          await sleepMs(10);
        }
        process.kill(child.pid, 'SIGTERM');
      }

      const outcome = await Promise.race([
        closed,
        sleepMs(5000).then(() => {
          throw new Error('finished benchmark retained its output pipe until watchdog deadline');
        }),
      ]);
      const exitStatus = outcome.code !== null ? outcome.code : outcome.signal === 'SIGTERM' ? 143 : -1;

      if (cancelled) {
        assert.equal(exitStatus, 143, stderr);
        assert.equal(stdout.includes('owner completed'), false);
      } else if (guardFails) {
        assert.equal(exitStatus, 64, stderr);
        assert.match(stderr, /deadline owner failed/);
        assert.equal(stdout.includes('owner completed'), false);
      } else if (expires) {
        assert.equal(readFileSync(targetTerminated, 'utf8'), 'exit-zero');
        assert.equal(exitStatus, fnName === 'run_benchmark_app' ? 124 : 64, stderr);
        assert.equal(stdout.includes('owner completed'), false);
        assert.match(stderr, fnName === 'run_benchmark_app' ? /watchdog grace/ : /timed out/);
      } else {
        assert.equal(exitStatus, 0, stderr);
        assert.match(stdout, /owner completed/);
      }
      assert.equal(existsSync(ready), true, 'test must actually arm the timer');
    } finally {
      try {
        process.kill(-child.pid, 'SIGKILL');
      } catch {}
      await Promise.race([closed, sleepMs(2000)]);
    }
  } finally {
    rmSync(directory, {recursive: true, force: true});
  }
}

test('resource completion closes inherited output without waiting for deadline', () =>
  assertOwnerClosesPipe('run-resource-baseline.sh', 'run_benchmark_app'));

test('leak completion closes inherited output without waiting for deadline', () =>
  assertOwnerClosesPipe('run-apuntador-leak-baseline.sh', 'run_under_leaks'));

test('resource timeout cannot accept a zero exit launcher', () =>
  assertOwnerClosesPipe('run-resource-baseline.sh', 'run_benchmark_app', {expires: true}));

test('leak timeout cannot accept a zero exit launcher', () =>
  assertOwnerClosesPipe('run-apuntador-leak-baseline.sh', 'run_under_leaks', {expires: true}));

test('resource parent cancellation reaps owned processes', () =>
  assertOwnerClosesPipe('run-resource-baseline.sh', 'run_benchmark_app', {cancelled: true}));

test('leak parent cancellation reaps owned processes', () =>
  assertOwnerClosesPipe('run-apuntador-leak-baseline.sh', 'run_under_leaks', {cancelled: true}));

test('resource watchdog failure cannot publish a successful launcher', () =>
  assertOwnerClosesPipe('run-resource-baseline.sh', 'run_benchmark_app', {guardFails: true}));

test('leak watchdog failure cannot publish a successful launcher', () =>
  assertOwnerClosesPipe('run-apuntador-leak-baseline.sh', 'run_under_leaks', {guardFails: true}));

test('invalid arguments fail before wait or signal', async () => {
  let waited = false;
  const deps = {
    waitForDeadline: async () => {
      waited = true;
      return true;
    },
  };
  for (const [pid, duration, marker] of [
    [0, 1, '/tmp/unused'],
    [1, 1, '/tmp/unused'],
    [-1, 1, '/tmp/unused'],
    [true, 1, '/tmp/unused'],
    [2 ** 31, 1, '/tmp/unused'],
    [42, 0, '/tmp/unused'],
    [42, Number.POSITIVE_INFINITY, '/tmp/unused'],
    [42, Number.NaN, '/tmp/unused'],
    [42, 7231, '/tmp/unused'],
    [42, 1, 'relative'],
  ]) {
    await assert.rejects(() => run(pid, duration, marker, deps), RangeError);
  }
  assert.equal(waited, false);
});

test('parent death ends timer without waiting for original deadline', async () => {
  const ppids = [10, 11];
  const times = [100, 100];
  const slept = [];
  const result = await waitForDeadline(60, 10, {
    getppid: () => ppids.shift(),
    monotonic: () => times.shift(),
    sleep: async s => {
      slept.push(s);
    },
  });
  assert.equal(result, false);
  assert.deepEqual(slept, [1]);
});

test('already orphaned start never arms a timer', async () => {
  let waited = false;
  let signalled = false;
  await run(42, 60, '/tmp/unused', {
    getppid: () => 1,
    waitForDeadline: async () => {
      waited = true;
      return true;
    },
    signalLauncher: () => {
      signalled = true;
    },
  });
  assert.equal(waited, false);
  assert.equal(signalled, false);
});

test('deadline uses remaining monotonic duration', async () => {
  const times = [100, 100.5, 101];
  const slept = [];
  const result = await waitForDeadline(1, 10, {
    getppid: () => 10,
    monotonic: () => times.shift(),
    sleep: async s => {
      slept.push(s);
    },
  });
  assert.equal(result, true);
  assert.deepEqual(slept, [0.5]);
});

test('disappeared or foreign launcher is never signalled', () => {
  for (const [status, stdout] of [
    [1, ''],
    [0, '99'],
    [0, ''],
  ]) {
    let killed = false;
    signalLauncher(42, 10, 'SIGTERM', {
      runPs: () => ({status, stdout}),
      kill: () => {
        killed = true;
      },
    });
    assert.equal(killed, false);
  }
});

test('signal tolerates launcher exit after identity check', () => {
  signalLauncher(42, 10, 'SIGTERM', {
    runPs: () => ({status: 0, stdout: '10\n'}),
    kill: () => {
      const error = new Error('no such process');
      error.code = 'ESRCH';
      throw error;
    },
  });
});

test('timeout marks before termination and preserves five second grace', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'watchdog-unit-'));
  try {
    const marker = join(dir, 'timed-out');
    const waits = [];
    const delivered = [];
    await run(42, 12, marker, {
      getppid: () => 10,
      waitForDeadline: async (seconds, owner) => {
        waits.push([seconds, owner]);
        return true;
      },
      isOwnedLauncher: () => true,
      kill: (pid, sig) => {
        assert.equal(readFileSync(marker, 'utf8'), 'timed-out\n');
        assert.equal(statSync(marker).mode & 0o777, 0o600);
        delivered.push([pid, sig]);
      },
    });
    assert.deepEqual(delivered, [
      [42, 'SIGTERM'],
      [42, 'SIGKILL'],
    ]);
    assert.deepEqual(waits, [
      [12, 10],
      [5, 10],
    ]);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('foreign pid after grace cannot receive kill', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'watchdog-foreign-'));
  try {
    const checks = [true, true, false];
    const delivered = [];
    await run(42, 12, join(dir, 'timed-out'), {
      getppid: () => 10,
      waitForDeadline: async () => true,
      isOwnedLauncher: () => checks.shift(),
      kill: (pid, sig) => delivered.push([pid, sig]),
    });
    assert.deepEqual(delivered, [[42, 'SIGTERM']]);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('cancelled timer never creates marker or signals launcher', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'watchdog-cancel-'));
  try {
    const marker = join(dir, 'timed-out');
    let signalled = false;
    await run(42, 12, marker, {
      getppid: () => 10,
      waitForDeadline: async () => false,
      signalLauncher: () => {
        signalled = true;
      },
    });
    assert.equal(existsSync(marker), false);
    assert.equal(signalled, false);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('marker failure does not overwrite evidence or abandon launcher', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'watchdog-eexist-'));
  try {
    const marker = join(dir, 'timed-out');
    writeFileSync(marker, 'existing evidence', 'utf8');
    const delivered = [];
    await assert.rejects(
      () =>
        run(42, 12, marker, {
          getppid: () => 10,
          waitForDeadline: async () => true,
          isOwnedLauncher: () => true,
          kill: (pid, sig) => delivered.push([pid, sig]),
        }),
      error => error.code === 'EEXIST',
    );
    assert.equal(readFileSync(marker, 'utf8'), 'existing evidence');
    assert.deepEqual(delivered, [
      [42, 'SIGTERM'],
      [42, 'SIGKILL'],
    ]);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('a marker that fails to close still terminates the launcher', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'watchdog-close-'));
  const realClose = fs.closeSync;
  fs.closeSync = fd => {
    realClose(fd);
    throw Object.assign(new Error('close failed'), {code: 'EIO'});
  };
  syncBuiltinESMExports();
  const delivered = [];
  try {
    await assert.rejects(
      () =>
        run(42, 12, join(dir, 'timed-out'), {
          getppid: () => 10,
          waitForDeadline: async () => true,
          isOwnedLauncher: () => true,
          kill: (pid, sig) => delivered.push([pid, sig]),
        }),
      error => error.code === 'EIO',
    );
  } finally {
    fs.closeSync = realClose;
    syncBuiltinESMExports();
    rmSync(dir, {recursive: true, force: true});
  }
  assert.deepEqual(delivered, [
    [42, 'SIGTERM'],
    [42, 'SIGKILL'],
  ]);
});

test('every benchmark runner refuses to start without node', () => {
  const dir = mkdtempSync(join(tmpdir(), 'runner-without-node-'));
  try {
    for (const tool of ['cat', 'date', 'dirname', 'mkdir']) {
      symlinkSync(['/bin', '/usr/bin'].map(bin => join(bin, tool)).find(existsSync), join(dir, tool));
    }
    const output = join(dir, 'output');
    for (const [script, args, status] of [
      ['run-resource-baseline.sh', ['--output', output], 64],
      ['run-apuntador-leak-baseline.sh', ['--output', output], 64],
      ['run-perf-ledger.sh', [output], 1],
    ]) {
      const result = spawnSync('/bin/bash', [join(ROOT, 'scripts', script), ...args], {
        encoding: 'utf8',
        env: {PATH: dir},
      });
      assert.match(result.stderr, /node is required/, script);
      assert.equal(result.status, status, script);
      assert.equal(existsSync(output), false, script);
    }
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
