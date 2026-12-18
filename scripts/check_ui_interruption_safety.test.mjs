import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
} from 'node:fs';
import { constants, tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import * as safety from './check-ui-interruption-safety.mjs';

const ROOT = safety.ROOT;

function evidence() {
  const root = `/private/tmp/portavoz-ui-tests/portavoz-ui-${randomUUID()}`;
  return {
    name: 'testAsynchronousInterruption',
    code: 65,
    log: Buffer.from(
      `FIXTURE_SCRATCH=${root}/portavoz-ui-child\n`
        + 'FIXTURE_INTERRUPTION_READY\n'
        + 'PORTAVOZ_UI_INTERRUPTION_BLOCKED cleanup=complete reason=interruption\n',
      'utf8',
    ),
    summary: { totalTestCount: 1, skippedTests: 0, failedTests: 1, passedTests: 0 },
    effects: new Set(['overlay-ready', 'overlay-owner-exit']),
  };
}

function replaceBuffer(source, search, replacement) {
  return Buffer.from(source.toString('latin1').replace(search, replacement), 'latin1');
}

test('expected failure is not a product pass', () => {
  const data = evidence();
  safety.validateCase(data.name, data.code, data.log, data.summary, data.effects);
});

test('a carriage return never splits a receipt line', () => {
  const data = evidence();
  data.log = replaceBuffer(
    data.log,
    'PORTAVOZ_UI_INTERRUPTION_BLOCKED',
    'noise\rPORTAVOZ_UI_INTERRUPTION_BLOCKED',
  );
  assert.throws(
    () => safety.validateCase(data.name, data.code, data.log, data.summary, data.effects),
    /did not stop through its expected path/,
  );
  const crlf = evidence();
  crlf.log = Buffer.from(crlf.log.toString('latin1').replaceAll('\n', '\r\n'), 'latin1');
  assert.throws(
    () => safety.validateCase(crlf.name, crlf.code, crlf.log, crlf.summary, crlf.effects),
    /did not stop through its expected path|missing or duplicate owned scratch receipt/,
  );
});

test('rejects false negative controls', () => {
  const mutations = [
    'exit-zero', 'missing-ready', 'missing-guard', 'fallback', 'continued',
    'cleanup-failed', 'cleanup-absent', 'wrong-reason', 'missing-reason', 'choice',
    'target', 'typed', 'empty-restart', 'skipped', 'extra-case', 'helper-crashed',
    'overlay-never-ready', 'embedded-stop', 'unexpected-keyboard-refusal',
  ];
  for (const mutation of mutations) {
    const data = evidence();
    if (mutation === 'exit-zero') {
      data.code = 0;
    } else if (mutation === 'missing-ready') {
      data.log = replaceBuffer(data.log, 'FIXTURE_INTERRUPTION_READY', '');
    } else if (mutation === 'missing-guard') {
      data.log = replaceBuffer(data.log, 'PORTAVOZ_UI_INTERRUPTION_BLOCKED', '');
    } else if (mutation === 'fallback' || mutation === 'continued') {
      data.log = Buffer.concat([
        data.log,
        Buffer.from(mutation === 'fallback' ? 'FIXTURE_FALLBACK_REACHED' : 'FIXTURE_TARGET_CONTINUED'),
      ]);
    } else if (mutation === 'cleanup-failed') {
      data.log = replaceBuffer(data.log, 'cleanup=complete', 'cleanup=failed');
    } else if (mutation === 'cleanup-absent') {
      data.log = replaceBuffer(data.log, 'cleanup=complete', 'cleanup=absent');
    } else if (mutation === 'wrong-reason') {
      data.log = replaceBuffer(data.log, 'reason=interruption', 'reason=keyboard-owner');
    } else if (mutation === 'missing-reason') {
      data.log = replaceBuffer(data.log, ' reason=interruption', '');
    } else if (mutation === 'embedded-stop') {
      data.log = replaceBuffer(
        data.log,
        'PORTAVOZ_UI_INTERRUPTION_BLOCKED',
        'prefix PORTAVOZ_UI_INTERRUPTION_BLOCKED',
      );
    } else if (mutation === 'unexpected-keyboard-refusal') {
      data.log = Buffer.concat([
        data.log,
        Buffer.from('PORTAVOZ_UI_KEYBOARD_REFUSAL cause=frontmost-mismatch\n'),
      ]);
    } else if (mutation === 'choice' || mutation === 'target' || mutation === 'typed') {
      data.effects.add(mutation);
    } else if (mutation === 'helper-crashed') {
      data.effects.delete('overlay-owner-exit');
    } else if (mutation === 'overlay-never-ready') {
      data.effects.delete('overlay-ready');
    } else if (mutation === 'empty-restart') {
      data.summary.totalTestCount = 0;
    } else if (mutation === 'skipped') {
      data.summary.skippedTests = 1;
    } else {
      data.summary.totalTestCount = 2;
    }
    assert.throws(
      () => safety.validateCase(data.name, data.code, data.log, data.summary, data.effects),
      Error,
      `expected mutation ${mutation} to fail`,
    );
  }
});

test('keyboard negative controls require the same guard and no effect', () => {
  for (const name of [
    'testSynchronousTextInterruption',
    'testAsynchronousTextInterruption',
    'testSynchronousTraversalInterruption',
    'testAsynchronousTraversalInterruption',
  ]) {
    const data = evidence();
    data.name = name;
    assert.throws(
      () => safety.validateCase(data.name, data.code, data.log, data.summary, data.effects),
      /expected path/,
    );
    data.log = replaceBuffer(data.log, 'reason=interruption', 'reason=keyboard-owner');
    data.log = replaceBuffer(
      data.log,
      'PORTAVOZ_UI_INTERRUPTION_BLOCKED',
      'PORTAVOZ_UI_KEYBOARD_REFUSAL cause=frontmost-mismatch\nPORTAVOZ_UI_INTERRUPTION_BLOCKED',
    );
    safety.validateCase(data.name, data.code, data.log, data.summary, data.effects);
    data.effects.add('typed');
    assert.throws(
      () => safety.validateCase(data.name, data.code, data.log, data.summary, data.effects),
      Error,
    );
    data.effects.delete('typed');
    data.log = replaceBuffer(data.log, 'PORTAVOZ_UI_INTERRUPTION_BLOCKED', '');
    assert.throws(
      () => safety.validateCase(data.name, data.code, data.log, data.summary, data.effects),
      Error,
    );
  }
});

test('same-application modal does not expect a foreign owner receipt', () => {
  for (const name of [
    'testSynchronousSameApplicationModalInterruption',
    'testAsynchronousSameApplicationModalInterruption',
    'testSameApplicationModalRejectsBackgroundAnchor',
    'testSynchronousAppModalDialogInterruption',
    'testAsynchronousAppModalDialogInterruption',
    'testUnexpectedNativePickerRejectsTraversal',
    'testNativePickerRejectsBackgroundAnchor',
    'testNativePickerRejectsAncestorAnchor',
  ]) {
    const data = evidence();
    data.name = name;
    data.effects = new Set();
    data.log = replaceBuffer(data.log, 'reason=interruption', 'reason=modal-context');
    safety.validateCase(data.name, data.code, data.log, data.summary, data.effects);
    for (const effect of ['modal-choice', 'typed', 'file-choice', 'unexpected-file-choice']) {
      assert.throws(
        () => safety.validateCase(data.name, data.code, data.log, data.summary, new Set([effect])),
        Error,
      );
    }
    const wrongPath = replaceBuffer(data.log, 'reason=modal-context', 'reason=keyboard-owner');
    assert.throws(
      () => safety.validateCase(data.name, data.code, wrongPath, data.summary, data.effects),
      Error,
    );
    const unrelatedRefusal = Buffer.concat([
      Buffer.from('PORTAVOZ_UI_KEYBOARD_REFUSAL cause=frontmost-mismatch\n'),
      data.log,
    ]);
    assert.throws(
      () => safety.validateCase(data.name, data.code, unrelatedRefusal, data.summary, data.effects),
      /unexpected keyboard ownership observation/,
    );
  }
});

test('foreign keyboard controls require the observed ownership failure', () => {
  for (const name of [
    'testSynchronousTextInterruption',
    'testAsynchronousTextInterruption',
    'testSynchronousTraversalInterruption',
    'testAsynchronousTraversalInterruption',
  ]) {
    for (const failure of ['target-not-foreground', 'frontmost-mismatch']) {
      const data = evidence();
      data.name = name;
      data.log = replaceBuffer(data.log, 'reason=interruption', 'reason=keyboard-owner');
      const receipt = `PORTAVOZ_UI_KEYBOARD_REFUSAL cause=${failure}\n`;
      const guard = 'PORTAVOZ_UI_INTERRUPTION_BLOCKED';
      const qualified = replaceBuffer(data.log, guard, receipt + guard);
      safety.validateCase(data.name, data.code, qualified, data.summary, data.effects);
      const mutations = {
        missing: data.log,
        duplicate: replaceBuffer(qualified, receipt, receipt + receipt),
        'wrong-boundary': replaceBuffer(qualified, receipt, receipt.replace('cause=', 'cause=receiver-')),
        'missing-receiver': replaceBuffer(qualified, receipt, 'PORTAVOZ_UI_KEYBOARD_REFUSAL cause=receiver-missing\n'),
        'ambiguous-receiver': replaceBuffer(qualified, receipt, 'PORTAVOZ_UI_KEYBOARD_REFUSAL cause=receiver-ambiguous\n'),
        'unavailable-frontmost': replaceBuffer(qualified, receipt, 'PORTAVOZ_UI_KEYBOARD_REFUSAL cause=frontmost-unavailable\n'),
        late: Buffer.concat([data.log, Buffer.from(receipt)]),
        embedded: replaceBuffer(qualified, receipt, `prefix ${receipt}`),
        content: replaceBuffer(qualified, receipt, `${receipt.trimEnd()} title=private\n`),
      };
      for (const [label, mutatedLog] of Object.entries(mutations)) {
        assert.throws(
          () => safety.validateCase(data.name, data.code, mutatedLog, data.summary, data.effects),
          /ownership observation/,
          `${name}/${failure}/${label}`,
        );
      }
    }
  }
});

test('every negative control declares one stop path', () => {
  const negative = Object.entries(safety.CASES)
    .filter(([, effects]) => effects.size === 0)
    .map(([name]) => name)
    .sort();
  assert.deepEqual(Object.keys(safety.STOP_REASONS).sort(), negative);
  const allowedReasons = new Set(['interruption', 'keyboard-owner', 'modal-context']);
  for (const reason of Object.values(safety.STOP_REASONS)) {
    assert.ok(allowedReasons.has(reason), `unexpected reason ${reason}`);
  }
  const swift = readFileSync(join(ROOT, 'Tests/PortavozUITests/UITestKeyboardSupport.swift'), 'utf8');
  for (const reason of ['keyboard-owner', 'modal-context']) {
    assert.ok(swift.includes(`"${reason}"`));
  }
  const base = readFileSync(join(ROOT, 'Tests/PortavozUITests/PortavozUITestCase.swift'), 'utf8');
  assert.ok(base.includes('stopForUnexpectedInterruption(reason: "interruption")'));
  const fixture = readFileSync(join(ROOT, 'Tests/UIInterruptionFixtures/Tests/InterruptionSafetyTests.swift'), 'utf8');
  for (const name of Object.keys(safety.CASES)) {
    assert.ok(fixture.includes(`func ${name}()`), `missing fixture method ${name}`);
  }
});

test('surviving scratch is not successful cleanup', () => {
  const data = evidence();
  assert.throws(
    () => safety.validateCase(
      data.name,
      data.code,
      data.log,
      data.summary,
      data.effects,
      { pathExists: () => true },
    ),
    /owned scratch survived cleanup/,
  );
});

test('positive controls calibrate both observable effects', () => {
  for (const [name, effect] of [
    ['testSyntheticChoiceIsObservable', 'choice'],
    ['testUninterruptedActionAndTeardown', 'target'],
    ['testUninterruptedKeyboardInputAndTeardown', 'typed'],
    ['testSameApplicationModalChoiceIsObservable', 'modal-choice'],
    ['testAppModalDialogChoiceIsObservable', 'modal-choice'],
    ['testExpectedNativePickerChoiceIsObservable', 'file-choice'],
  ]) {
    const data = evidence();
    data.name = name;
    data.code = 0;
    data.effects = new Set([effect]);
    if (
      name === 'testSameApplicationModalChoiceIsObservable'
      || name === 'testAppModalDialogChoiceIsObservable'
    ) {
      data.effects.add('typed');
    }
    if (name === 'testSyntheticChoiceIsObservable') {
      data.effects.add('overlay-ready');
      data.effects.add('overlay-owner-exit');
    }
    data.log = Buffer.from(data.log.toString('latin1').split('FIXTURE_INTERRUPTION_READY')[0], 'latin1');
    data.summary.failedTests = 0;
    data.summary.passedTests = 1;
    safety.validateCase(data.name, data.code, data.log, data.summary, data.effects);
    for (const refusal of ['cause=frontmost-mismatch', 'cause=receiver-missing', 'invalid']) {
      assert.throws(
        () => safety.validateCase(
          data.name,
          data.code,
          Buffer.concat([data.log, Buffer.from(`PORTAVOZ_UI_KEYBOARD_REFUSAL ${refusal}`)]),
          data.summary,
          data.effects,
        ),
        /refused keyboard/,
      );
    }
    data.effects.clear();
    assert.throws(
      () => safety.validateCase(data.name, data.code, data.log, data.summary, data.effects),
      Error,
    );
  }
});

test('choice does not prove the helper completed its owner-exit callback', () => {
  const data = evidence();
  data.name = 'testSyntheticChoiceIsObservable';
  data.code = 0;
  data.effects = new Set(['choice', 'overlay-ready']);
  data.summary.failedTests = 0;
  data.summary.passedTests = 1;
  data.log = Buffer.from(data.log.toString('latin1').split('FIXTURE_INTERRUPTION_READY')[0], 'latin1');
  assert.throws(
    () => safety.validateCase(data.name, data.code, data.log, data.summary, data.effects),
    /missing synthetic action\/lifecycle effect/,
  );
});

test('owned process listing is limited to this invocation products', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-procs-'));
  try {
    const base = realpathSync(dir);
    const products = join(base, 'build/Build/Products/Debug');
    const ours = join(products, 'InterruptionOverlay.app/Contents/MacOS/InterruptionOverlay');
    const runner = join(products, 'InterruptionProofTests-Runner.app/Contents/MacOS/InterruptionProofTests-Runner');
    const elsewhere = join(base, 'other/InterruptionOverlay.app/Contents/MacOS/InterruptionOverlay');
    const psOutput = [
      `  101 ${ours}`,
      `  102 ${runner}`,
      `  103 ${elsewhere}`,
      '  104 /Applications/Portavoz.app/Contents/MacOS/portavoz-app',
      'garbage',
      '',
      `  105 ${products}/Unrelated.app/Contents/MacOS/Unrelated`,
    ].join('\n');
    assert.deepEqual(safety.ownedFixtureProcesses(products, psOutput), [101, 102]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('timed out control fails closed', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-timeout-'));
  try {
    const owned = join(dir, 'owned');
    mkdirSync(owned);
    const calls = [];
    const fakeCommand = (args) => {
      calls.push(args);
      if (args[0] === 'xcodebuild') {
        const error = new Error('timed out');
        error.code = 'ETIMEDOUT';
        throw error;
      }
      return 0;
    };
    assert.throws(
      () => safety.runCase(
        'testSynchronousInterruption',
        [],
        dir,
        owned,
        {},
        join(dir, 'products'),
        { commandRunner: fakeCommand },
      ),
      /exceeded its time limit/,
    );
    assert.deepEqual(calls.map((args) => args[0]), ['node', 'xcodebuild']);
    assert.deepEqual(calls[0], [
      'node',
      'scripts/check-ui-test-host.mjs',
      '--probe-binary',
      join(dir, 'ui-test-window-probe'),
    ]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('run stops owned processes when a case fails', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-stop-'));
  try {
    const output = join(dir, 'evidence');
    const shared = join(dir, 'shared');
    let caseCalls = 0;
    let stopCalls = 0;
    assert.throws(
      () => safety.run(output, {
        commandRunner: () => 0,
        sharedBase: shared,
        caseRunner: () => {
          caseCalls += 1;
          throw new Error('control failed');
        },
        stopProcesses: () => {
          stopCalls += 1;
          return [7];
        },
      }),
      /control failed/,
    );
    assert.equal(caseCalls, 1);
    assert.equal(stopCalls, 1);
    assert.equal(existsSync(join(output, 'qualification.json')), false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('run uses the effects folder it is given and removes it afterwards', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-effects-'));
  try {
    const shared = join(dir, 'shared');
    const effects = join(shared, 'interruption-effects-given');
    const seen = [];
    assert.throws(
      () => safety.run(join(dir, 'evidence'), {
        commandRunner: () => 0,
        sharedBase: shared,
        effects,
        caseRunner: (name, common, output, owned) => {
          seen.push(owned, existsSync(owned));
          throw new Error('control failed');
        },
        stopProcesses: () => [],
      }),
      /control failed/,
    );
    assert.deepEqual(seen, [effects, true]);
    assert.equal(existsSync(effects), false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('run refuses an effects folder that already exists and leaves it alone', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-taken-'));
  try {
    const shared = join(dir, 'shared');
    const effects = join(shared, 'interruption-effects-taken');
    mkdirSync(shared, { mode: 0o700 });
    mkdirSync(join(effects, 'kept'), { recursive: true });
    let caseCalls = 0;
    assert.throws(
      () => safety.run(join(dir, 'evidence'), {
        commandRunner: () => 0,
        sharedBase: shared,
        effects,
        caseRunner: () => {
          caseCalls += 1;
          return {};
        },
        stopProcesses: () => [],
      }),
      { code: 'EEXIST' },
    );
    assert.equal(caseCalls, 0);
    assert.deepEqual(readdirSync(effects), ['kept']);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('run starts no further control once its supervisor is gone', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-unsupervised-'));
  try {
    const output = join(dir, 'evidence');
    const shared = join(dir, 'shared');
    const started = [];
    assert.throws(
      () => safety.run(output, {
        commandRunner: () => 0,
        sharedBase: shared,
        caseRunner: (name) => {
          started.push(name);
          return {};
        },
        stopProcesses: () => [],
        stillSupervised: () => started.length === 0,
      }),
      /supervisor is gone/,
    );
    assert.deepEqual(started, Object.keys(safety.CASES).slice(0, 1));
    assert.deepEqual(readdirSync(shared), []);
    assert.equal(existsSync(join(output, 'qualification.json')), false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

const MODULE = new URL('./check-ui-interruption-safety.mjs', import.meta.url).href;
// Keeps a real control run from starting if the stand-ins below are ever dropped.
const NO_TOOLS = { ...process.env, PATH: '/var/empty' };

// A killed orphan stays visible until its new parent reaps it.
async function survivors(pids) {
  const alive = () => pids.filter((pid) => {
    try { return process.kill(pid, 0); } catch { return false; }
  });
  for (let attempt = 0; attempt < 40 && alive().length > 0; attempt += 1) {
    await new Promise((retry) => setTimeout(retry, 50));
  }
  return alive();
}

// Ends only what is still running, so a failed run leaks nothing.
async function endSurvivors(pids) {
  for (const pid of await survivors(pids)) {
    try { process.kill(pid, 'SIGKILL'); } catch {}
  }
}

test('a worker killed from outside still has its children ended and its effects removed', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-killed-'));
  const pids = [];
  try {
    const pidFile = join(dir, 'pid');
    const worker = `
      const { spawn } = require('node:child_process');
      const { mkdirSync, writeFileSync } = require('node:fs');
      mkdirSync(process.argv[1]);
      writeFileSync(${JSON.stringify(pidFile)}, String(spawn('/bin/sleep', ['20'], { stdio: 'ignore' }).pid));
      process.kill(process.pid, 'SIGKILL');
    `;
    let stops = 0;
    const result = await safety.supervise(join(dir, 'evidence'), {
      workerArguments: (effects) => ['-e', worker, effects],
      sharedBase: dir,
      stopProcesses: () => { stops += 1; return []; },
    });
    pids.push(Number(readFileSync(pidFile, 'utf8')));
    assert.deepEqual(result, { status: 1, signal: null });
    assert.equal(stops, 1);
    assert.deepEqual(readdirSync(dir), ['pid']);
    assert.deepEqual(await survivors(pids), []);
  } finally {
    await endSurvivors(pids);
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a group that holds only unreaped members does not stop the cleanup', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-unreaped-'));
  try {
    let stops = 0;
    const result = await safety.supervise(join(dir, 'evidence'), {
      workerArguments: (effects) => [
        '-e', "require('node:fs').mkdirSync(process.argv[1]); process.kill(process.pid, 'SIGKILL')", effects,
      ],
      sharedBase: dir,
      stopProcesses: () => { stops += 1; return []; },
      killGroup: () => { throw Object.assign(new Error('kill EPERM'), { code: 'EPERM' }); },
    });
    assert.deepEqual(result, { status: 1, signal: null });
    assert.equal(stops, 1);
    assert.deepEqual(readdirSync(dir), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the supervisor returns the exit code of a worker that ends on its own', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-code-'));
  try {
    let stops = 0;
    const result = await safety.supervise(join(dir, 'evidence'), {
      workerArguments: () => ['-e', 'process.exit(3)'],
      sharedBase: dir,
      stopProcesses: () => { stops += 1; return []; },
    });
    assert.deepEqual(result, { status: 3, signal: null });
    assert.equal(stops, 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('SIGQUIT is a stop signal too', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-quit-'));
  try {
    const pending = safety.supervise(join(dir, 'evidence'), {
      workerArguments: () => ['-e', 'setTimeout(() => {}, 5000)'],
      sharedBase: dir,
      stopProcesses: () => [],
    });
    // Runs the listener without sending this test process a real signal.
    process.emit('SIGQUIT', 'SIGQUIT');
    assert.deepEqual(await pending, { status: 128 + constants.signals.SIGQUIT, signal: 'SIGQUIT' });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
  test(`${signal} ends the worker group at once, cleans up and ends the run by that signal`, async () => {
    const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-group-'));
    const pids = [];
    try {
      const shared = join(dir, 'shared');
      mkdirSync(shared);
      const stopped = join(dir, 'stopped');
      const pidFile = join(dir, 'pids');
      // The worker blocks on one child and leaves another running, as a control does.
      const worker = `
        const { spawn, spawnSync } = require('node:child_process');
        const { mkdirSync, writeFileSync, writeSync } = require('node:fs');
        mkdirSync(process.argv[1]);
        const left = spawn('/bin/sleep', ['20'], { stdio: 'ignore' });
        writeFileSync(${JSON.stringify(pidFile)}, process.pid + ' ' + left.pid);
        writeSync(1, 'waiting\\n');
        spawnSync('/bin/sleep', ['20']);
      `;
      // The run leads its own process group, as a foreground job does.
      const runner = `
        import { readdirSync, writeFileSync } from 'node:fs';
        const safety = await import(process.argv[1]);
        const [output, shared, stopped, worker] = process.argv.slice(2);
        process.exit(await safety.main(['--output', output], {
          workerArguments: (effects) => ['-e', worker, effects],
          sharedBase: shared,
          stopProcesses: () => {
            writeFileSync(stopped, readdirSync(shared).join(','));
            return [];
          },
        }));
      `;
      const child = spawn(
        process.execPath,
        ['--input-type=module', '-e', runner, MODULE, join(dir, 'evidence'), shared, stopped, worker],
        { detached: true, stdio: ['ignore', 'pipe', 'pipe'], env: NO_TOOLS },
      );
      let stderr = '';
      let sent = 0;
      child.stderr.on('data', (chunk) => { stderr += chunk; });
      child.stdout.once('data', () => {
        pids.push(...readFileSync(pidFile, 'utf8').split(' ').map(Number));
        sent = performance.now();
        process.kill(-child.pid, signal);
      });
      const [code, died] = await new Promise((done) => child.on('close', (...result) => done(result)));
      const seconds = (performance.now() - sent) / 1000;

      assert.deepEqual([code, died], [null, signal], stderr);
      // The worker would otherwise block for 20 s.
      assert.ok(seconds < 10, `ended after ${seconds} s`);
      assert.match(stderr, new RegExp(`Stopped by ${signal}`));
      assert.match(readFileSync(stopped, 'utf8'), /^interruption-effects-[0-9a-f]{12}$/);
      assert.deepEqual(readdirSync(shared), []);
      assert.equal(pids.length, 2);
      assert.deepEqual(await survivors(pids), []);
    } finally {
      await endSurvivors(pids);
      rmSync(dir, { recursive: true, force: true });
    }
  });
}

test('a worker whose supervisor died starts no further control', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-orphan-'));
  try {
    const shared = join(dir, 'shared');
    const started = join(dir, 'started');
    const ended = join(dir, 'ended');
    const worker = `
      import { spawnSync } from 'node:child_process';
      import { appendFileSync, renameSync, writeFileSync } from 'node:fs';
      const safety = await import(process.argv[1]);
      const [supervisor, output, shared, effects, started, ended] = process.argv.slice(2);
      let outcome = 'ran every control';
      try {
        await safety.main(['--worker', supervisor, '--output', output, '--effects', effects], {
          commandRunner: () => 0,
          sharedBase: shared,
          stopProcesses: () => [],
          caseRunner: (name) => {
            appendFileSync(started, name + '\\n');
            spawnSync('/bin/sleep', ['0.5']);
            return {};
          },
        });
      } catch (error) {
        outcome = error.message;
      }
      writeFileSync(ended + '.part', outcome);
      renameSync(ended + '.part', ended);
    `;
    // Stands in for the supervisor and exits while the first control runs.
    const parent = `
      const { spawn } = require('node:child_process');
      const { existsSync } = require('node:fs');
      const [worker, safety, output, shared, effects, started, ended] = process.argv.slice(1);
      spawn(
        process.execPath,
        ['--input-type=module', '-e', worker, safety, String(process.pid), output, shared, effects, started, ended],
        { detached: true, stdio: 'ignore' },
      ).unref();
      setInterval(() => { if (existsSync(started) || existsSync(ended)) process.exit(0); }, 20);
    `;
    const child = spawn(
      process.execPath,
      ['-e', parent, worker, MODULE, join(dir, 'evidence'), shared,
        join(shared, 'interruption-effects-orphan'), started, ended],
      { stdio: 'ignore', env: NO_TOOLS },
    );
    await new Promise((done) => child.on('close', done));
    for (let attempt = 0; attempt < 300 && !existsSync(ended); attempt += 1) {
      await new Promise((retry) => setTimeout(retry, 50));
    }

    assert.equal(readFileSync(ended, 'utf8'), 'supervisor is gone; no further control started');
    assert.deepEqual(readFileSync(started, 'utf8').trim().split('\n'), Object.keys(safety.CASES).slice(0, 1));
    assert.deepEqual(readdirSync(shared), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('main refuses worker options it cannot honor', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-interruption-options-'));
  try {
    const refusals = t.mock.method(console, 'error', () => {});
    const output = join(dir, 'evidence');
    // Any call that gets past the refusal ends here instead of running controls.
    const inert = {
      workerArguments: () => ['-e', 'process.exit(9)'],
      sharedBase: dir,
      stopProcesses: () => [],
      commandRunner: () => 1,
    };
    assert.equal(await safety.main(['--output', output, '--effects', join(dir, 'effects')], inert), 2);
    assert.equal(await safety.main(['--output', output, '--worker', 'soon'], inert), 2);
    assert.equal(await safety.main(['--output', output, '--worker', '1'], inert), 2);
    assert.deepEqual(
      refusals.mock.calls.map((call) => call.arguments[0]),
      ['--effects is only for --worker', '--worker takes the supervisor process id', '--worker takes the supervisor process id'],
    );
    assert.deepEqual(readdirSync(dir), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('stop signals owned processes and escalates only for survivors', () => {
  const alive = new Set([11, 12]);
  const signals = [];
  const killProcess = (pid, sig) => {
    signals.push([pid, sig]);
    if (sig === 'SIGKILL' || pid === 11) alive.delete(pid);
  };
  const stopped = safety.stopOwnedFixtureProcesses('/nonexistent', {
    listProcesses: () => [...alive].sort((a, b) => a - b),
    killProcess,
    sleep: () => {},
    graceSeconds: 0,
  });
  assert.deepEqual(stopped, [11, 12]);
  assert.deepEqual(signals, [
    [11, 'SIGTERM'],
    [12, 'SIGTERM'],
    [12, 'SIGKILL'],
  ]);
  assert.equal(alive.size, 0);

  signals.length = 0;
  alive.add(21);
  safety.stopOwnedFixtureProcesses('/nonexistent', {
    listProcesses: () => [...alive].sort((a, b) => a - b),
    killProcess: (pid, sig) => {
      signals.push([pid, sig]);
      alive.delete(pid);
    },
    sleep: () => {},
  });
  assert.deepEqual(signals, [[21, 'SIGTERM']], 'a cooperative process is never SIGKILLed');
});

test('product keyboard dispatch cannot bypass owned admission', () => {
  const dir = join(ROOT, 'Tests/PortavozUITests');
  for (const name of readdirSync(dir).filter((entry) => entry.endsWith('.swift'))) {
    if (name === 'UITestKeyboardSupport.swift') continue;
    const source = readFileSync(join(dir, name), 'utf8')
      .split(/\r?\n/)
      .filter((line) => !line.trimStart().startsWith('//'))
      .join('\n');
    assert.deepEqual(source.match(/\.\s*type(?:Text|Key)\s*\(/g) ?? [], [], name);
    if (name.startsWith('UITest')) {
      assert.deepEqual(source.match(/(?<![\w.])type(?:Text|Key)\s*\(/g) ?? [], [], name);
    }
  }
});

test('fixture target compiles the real installation and cleanup', () => {
  const project = readFileSync(join(ROOT, 'Tests/UIInterruptionFixtures/project.yml'), 'utf8');
  for (const path of safety.SOURCE_PATHS) {
    assert.ok(project.includes(`../${path.replace(/^Tests\//, '')}`), path);
  }
  const fixture = readFileSync(join(ROOT, 'Tests/UIInterruptionFixtures/Tests/InterruptionSafetyTests.swift'), 'utf8');
  assert.ok(fixture.includes('InterruptionSafetyTests: PortavozUITestCase'));
  assert.ok(fixture.includes('try await super.setUp()'));
  assert.ok(!fixture.includes('stopForUnexpectedInterruption'));
});
