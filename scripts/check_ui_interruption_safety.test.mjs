import assert from 'node:assert/strict';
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
import { tmpdir } from 'node:os';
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
      calls.push(args[0]);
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
    assert.deepEqual(calls, ['node', 'xcodebuild']);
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
