import assert from 'node:assert/strict';
import { chmodSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import * as preflight from './check-ui-test-host.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const SCRIPT = join(ROOT, 'scripts', 'check-ui-test-host.mjs');
const WINDOW_PROBE = join(ROOT, 'scripts', 'ui-test-window-probe.swift');
const UI_TEST_SUPPORT = join(ROOT, 'Tests', 'PortavozUITests', 'UITestSupport.swift');

class FakeProbe {
  constructor(...snapshots) {
    this.snapshots = snapshots;
    this.calls = 0;
  }

  snapshot() {
    this.calls += 1;
    const value = this.snapshots.shift();
    if (value instanceof Error) throw value;
    return value;
  }
}

function proc(pid, command, executableName = null) {
  const resolvedName = executableName ?? basename(command.split(/\s+/, 1)[0]);
  return preflight.createProcessRecord({ pid, executableName: resolvedName, command });
}

function snapshot(
  processes = [],
  { notificationCenter = 0, securityAgent = 0, secureInput = false } = {},
) {
  return preflight.createHostSnapshot({
    processes,
    notificationCenterWindows: notificationCenter,
    securityAgentWindows: securityAgent,
    secureInput,
  });
}

function runFake(...snapshots) {
  const lines = [];
  const sleeps = [];
  const probe = new FakeProbe(...snapshots);
  const result = preflight.runPreflight(probe, {
    writeLine: (line) => lines.push(line),
    sleeper: (seconds) => sleeps.push(seconds),
  });
  return { result, output: `${lines.join('\n')}\n`, calls: probe.calls, sleeps };
}

test('clean host must remain clean across bounded settle', () => {
  const { result, output, calls, sleeps } = runFake(snapshot(), snapshot());

  assert.equal(result, 0);
  assert.equal(calls, 2);
  assert.deepEqual(sleeps, [1.0]);
  assert.ok(output.includes('stayed clear of blocking windows and test runners'));
  assert.ok(!output.includes('Advisory:'));
});

test('security agent window fails without a second probe', () => {
  const { result, output, calls, sleeps } = runFake(snapshot([], { securityAgent: 1 }));

  assert.equal(result, 1);
  assert.equal(calls, 1);
  assert.deepEqual(sleeps, []);
  assert.ok(output.includes('SecurityAgent authentication window'));
  assert.ok(output.includes('no process was terminated'));
});

test('notification alert fails without reading its content', () => {
  const { result, output } = runFake(snapshot([], { notificationCenter: 2 }));

  assert.equal(result, 1);
  assert.ok(output.includes('Notification Center alert'));
  assert.ok(!output.toLowerCase().includes('window title'));
});

test('explicit local override ignores only notification alerts', () => {
  const lines = [];
  const probe = new FakeProbe(
    snapshot([], { notificationCenter: 2 }),
    snapshot([], { notificationCenter: 1 }),
  );
  const result = preflight.runPreflight(probe, {
    writeLine: (line) => lines.push(line),
    sleeper: () => {},
    allowNotificationCenterAlerts: true,
  });
  const output = lines.join('\n');

  assert.equal(result, 0);
  assert.equal(probe.calls, 2);
  assert.ok(output.includes('accepted only Notification Center'));
  assert.ok(output.includes('content-free observations: 2, 1'));

  const blockers = preflight.classify(
    snapshot([], { notificationCenter: 1, securityAgent: 1, secureInput: true }),
    { allowNotificationCenterAlerts: true },
  );
  assert.equal(blockers.notificationCenter, false);
  assert.equal(blockers.securityAgent, true);
  assert.equal(blockers.isEmpty, false);
});

test('notification override reports when no alert was observed', () => {
  const lines = [];
  const probe = new FakeProbe(snapshot(), snapshot());
  const result = preflight.runPreflight(probe, {
    writeLine: (line) => lines.push(line),
    sleeper: () => {},
    allowNotificationCenterAlerts: true,
  });
  const output = lines.join('\n');

  assert.equal(result, 0);
  assert.ok(output.includes('No Notification Center alert was observed'));
  assert.ok(!output.includes('accepted only'));
});

test('notification override is explicit and fail-closed', () => {
  const key = preflight.ALLOW_NOTIFICATION_CENTER_ENV;
  assert.equal(preflight.notificationCenterOverride({}), false);
  assert.equal(preflight.notificationCenterOverride({ [key]: 'false' }), false);
  assert.equal(preflight.notificationCenterOverride({ [key]: 'true' }), true);
  for (const value of ['1', 'TRUE', 'yes', '']) {
    assert.throws(
      () => preflight.notificationCenterOverride({ [key]: value }),
      (error) => error instanceof preflight.ProbeFailure && /must be exactly true or false/.test(error.message),
    );
  }
});

test('secure input alone is advisory in either or both samples', () => {
  for (const [first, second] of [[true, false], [false, true], [true, true]]) {
    const { result, output, calls, sleeps } = runFake(
      snapshot([], { secureInput: first }),
      snapshot([], { secureInput: second }),
    );
    assert.equal(result, 0);
    assert.equal(calls, 2);
    assert.deepEqual(sleeps, [1.0]);
    assert.equal(output.split('Advisory:').length - 1, 1);
    assert.ok(output.includes('Keyboard protection is unchanged'));
    assert.ok(output.includes('real keyboard assertions must still pass'));
    assert.ok(!output.includes('owns'));
    assert.ok(!output.includes('PID'));
  }
});

test('secure input never masks a real blocker in either sample', () => {
  const blockers = [
    snapshot([], { secureInput: true, securityAgent: 1 }),
    snapshot([], { secureInput: true, notificationCenter: 1 }),
    snapshot([proc(30, '/usr/bin/xcodebuild test', 'xcodebuild')], { secureInput: true }),
    snapshot([proc(31, '/tmp/OtherUITests-Runner')], { secureInput: true }),
  ];
  for (const blocker of blockers) {
    for (const blockerSample of [1, 2]) {
      const observations = blockerSample === 2
        ? [snapshot([], { secureInput: true }), blocker]
        : [blocker];
      const { result, output, calls } = runFake(...observations);
      assert.equal(result, 1);
      assert.equal(calls, blockerSample);
      assert.ok(!output.includes('preflight passed'));
    }
  }
});

test('secure input does not hide failed second observation', () => {
  const { result, output, calls, sleeps } = runFake(
    snapshot([], { secureInput: true }),
    new preflight.ProbeFailure('blocking-window inventory unavailable'),
  );
  assert.equal(result, 2);
  assert.equal(calls, 2);
  assert.deepEqual(sleeps, [1.0]);
  assert.ok(output.includes('No UI test was started'));
  assert.ok(!output.includes('preflight passed'));
});

test('xcodebuild test actions are blockers', () => {
  for (const cmd of [
    '/usr/bin/xcodebuild -project Other.xcodeproj test',
    '/Applications/Xcode Beta.app/Contents/Developer/usr/bin/xcodebuild test-without-building -scheme Other',
  ]) {
    const blockers = preflight.classify(snapshot([proc(10, cmd, 'xcodebuild')]));
    assert.equal(blockers.xcodeTestProcessCount, 1);
  }
});

test('xcodebuild build and xcodebuildmcp are not blockers', () => {
  const blockers = preflight.classify(snapshot([
    proc(10, '/usr/bin/xcodebuild build-for-testing -scheme Other', 'xcodebuild'),
    proc(11, 'npm exec xcodebuildmcp@latest mcp', 'node'),
    proc(12, 'node /tmp/xcodebuildmcp mcp', 'node'),
    proc(13, '/bin/zsh -c /usr/bin/xcodebuild test', 'zsh'),
  ]));

  assert.equal(blockers.isEmpty, true);
});

test('ui runner processes are blockers', () => {
  for (const cmd of [
    '/tmp/OtherUITests-Runner.app/Contents/MacOS/OtherUITests-Runner',
    '/usr/bin/XCTRunner /tmp/OtherUITests.xctest',
    '/usr/bin/xctest /tmp/OtherUITests.xctest',
  ]) {
    const executableName = cmd.startsWith('/usr/bin/xctest') ? 'xctest' : null;
    const blockers = preflight.classify(snapshot([proc(20, cmd, executableName)]));
    assert.equal(blockers.uiTestRunnerCount, 1);
  }
});

test('unit xctest and persistent testmanagerd are not blockers', () => {
  const blockers = preflight.classify(snapshot([
    proc(10, '/usr/bin/xctest /tmp/PortavozTests.xctest', 'xctest'),
    proc(11, '/usr/libexec/testmanagerd', 'testmanagerd'),
  ]));

  assert.equal(blockers.isEmpty, true);
});

test('blocker appearing during settle fails before launch', () => {
  const { result, output, calls, sleeps } = runFake(
    snapshot(),
    snapshot([proc(30, '/usr/bin/xcodebuild test', 'xcodebuild')]),
  );

  assert.equal(result, 1);
  assert.equal(calls, 2);
  assert.deepEqual(sleeps, [1.0]);
  assert.ok(output.includes('Another xcodebuild test command'));
});

test('probe failure is fail-closed and content-free', () => {
  const { result, output, calls, sleeps } = runFake(
    new preflight.ProbeFailure('blocking-window inventory unavailable'),
  );

  assert.equal(result, 2);
  assert.equal(calls, 1);
  assert.deepEqual(sleeps, []);
  assert.ok(output.includes('blocking-window inventory unavailable'));
  assert.ok(output.includes('No UI test was started'));
});

test('system probe compiles once then observes twice', () => {
  const calls = [];
  const commandRunner = (args, options) => {
    calls.push([args, options]);
    if (args[0] === '/usr/bin/xcrun' && args[1] === 'swiftc') {
      const binary = args[args.length - 1];
      writeFileSync(binary, 'fixture', 'utf8');
      chmodSync(binary, 0o700);
      return { returncode: 0, stdout: '', stderr: '' };
    }
    return {
      returncode: 0,
      stdout: '{"notificationCenter": 0, "securityAgent": 0, "secureInput": false}\n',
      stderr: '',
    };
  };

  const dir = mkdtempSync(join(tmpdir(), 'ui-host-probe-'));
  try {
    const probe = new preflight.SystemHostProbe({ workspace: dir, commandRunner });
    const first = probe._blockingWindowCounts();
    const second = probe._blockingWindowCounts();

    assert.deepEqual(first, second);
    assert.deepEqual(first, {
      notificationCenterWindows: 0,
      securityAgentWindows: 0,
      secureInput: false,
    });
    assert.equal(calls.length, 3);
    const compiledBinary = calls[1][0][0];
    assert.deepEqual(calls[0][0], [
      '/usr/bin/xcrun',
      'swiftc',
      '-warnings-as-errors',
      WINDOW_PROBE,
      '-o',
      compiledBinary,
    ]);
    assert.deepEqual(calls[1][0], [compiledBinary]);
    assert.deepEqual(calls[2][0], [compiledBinary]);
    assert.deepEqual(calls.map((call) => call[1].timeout), [60.0, 3.0, 3.0]);
    assert.deepEqual(calls[1][0], calls[2][0]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('system probe rejects missing compiled binary', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-host-missing-'));
  try {
    const probe = new preflight.SystemHostProbe({
      workspace: dir,
      commandRunner: () => ({ returncode: 0, stdout: '', stderr: '' }),
    });
    assert.throws(
      () => probe._blockingWindowCounts(),
      (error) => error instanceof preflight.ProbeFailure && /blocking-window probe build unavailable/.test(error.message),
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('system probe build timeout fails closed', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-host-build-timeout-'));
  try {
    const probe = new preflight.SystemHostProbe({
      workspace: dir,
      commandRunner: () => {
        const error = new Error('timed out');
        error.code = 'ETIMEDOUT';
        throw error;
      },
    });
    assert.throws(
      () => probe._blockingWindowCounts(),
      (error) => error instanceof preflight.ProbeFailure && /blocking-window probe build unavailable/.test(error.message),
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('system probe observation timeout fails closed', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-host-obs-timeout-'));
  try {
    const probe = new preflight.SystemHostProbe({
      workspace: dir,
      commandRunner: (args) => {
        if (args[0] === '/usr/bin/xcrun' && args[1] === 'swiftc') {
          const binary = args[args.length - 1];
          writeFileSync(binary, 'fixture', 'utf8');
          chmodSync(binary, 0o700);
          return { returncode: 0, stdout: '', stderr: '' };
        }
        const error = new Error('timed out');
        error.code = 'ETIMEDOUT';
        throw error;
      },
    });
    assert.throws(
      () => probe._blockingWindowCounts(),
      (error) => error instanceof preflight.ProbeFailure && /blocking-window inventory unavailable/.test(error.message),
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('window payload requires exact nonnegative integers', () => {
  assert.equal(preflight.exactNonnegativeInt({ securityAgent: 0 }, 'securityAgent'), 0);
  for (const payload of [
    {},
    { securityAgent: true },
    { securityAgent: -1 },
    { securityAgent: '1' },
    [],
  ]) {
    assert.throws(() => preflight.exactNonnegativeInt(payload, 'securityAgent'));
  }
  assert.throws(
    () => preflight.parseWindowInventory('{"notificationCenter": 1.0, "securityAgent": 0, "secureInput": false}'),
    RangeError,
  );
});

test('window payload rejects missing or additional keys', () => {
  assert.deepEqual(
    preflight.parseWindowInventory('{"notificationCenter": 2, "securityAgent": 1, "secureInput": true}'),
    [2, 1, true],
  );
  for (const payload of [
    '{"notificationCenter": 0, "securityAgent": 0}',
    '{"notificationCenter": 0, "securityAgent": 0, "secureInput": false, "title": "hidden"}',
  ]) {
    assert.throws(() => preflight.parseWindowInventory(payload), TypeError);
  }
});

test('window payload requires an exact secureInput boolean', () => {
  for (const value of [0, 1, 'true', null]) {
    const payload = JSON.stringify({
      notificationCenter: 0,
      securityAgent: 0,
      secureInput: value,
    });
    assert.throws(() => preflight.parseWindowInventory(payload), RangeError);
  }
});

test('process inventory ignores malformed rows', () => {
  const records = preflight.parseProcessInventory(
    ' 12 xcodebuild /usr/bin/xcodebuild test\n'
      + 'not-a-pid xcodebuild /usr/bin/xcodebuild test\n'
      + '42\n'
      + '-1 XCTRunner /usr/bin/XCTRunner\n',
  );

  assert.deepEqual(records, [proc(12, '/usr/bin/xcodebuild test', 'xcodebuild')]);
});

test('swift window probe reads no title or dialog content', () => {
  const source = readFileSync(WINDOW_PROBE, 'utf8');
  const checker = readFileSync(SCRIPT, 'utf8');

  assert.ok(source.includes('kCGWindowOwnerName'));
  assert.ok(source.includes('kCGWindowLayer'));
  assert.ok(source.includes('import Carbon.HIToolbox'));
  assert.ok(source.includes('IsSecureEventInputEnabled()'));
  for (const forbidden of ['DisableSecureEventInput', 'EnableSecureEventInput']) {
    assert.ok(!source.includes(forbidden));
    assert.ok(!checker.includes(forbidden));
  }
  assert.ok(!source.includes('CGSessionCopyCurrentDictionary'));
  assert.ok(!source.includes('kCGSSessionSecureInputPID'));
  assert.ok(source.includes('layer >= 0'));
  assert.ok(!source.includes('kCGWindowName'));
  assert.ok(!source.includes('kCGWindowBounds'));
  assert.ok(!source.includes('System Events'));
  assert.ok(!source.includes('?? []'));
  assert.ok(source.includes('exit(EXIT_FAILURE)'));
  assert.ok(checker.includes("'swiftc'"));
  assert.ok(checker.includes('WINDOW_PROBE_BUILD_TIMEOUT_SECONDS = 60.0'));
  assert.ok(checker.includes('WINDOW_PROBE_OBSERVATION_TIMEOUT_SECONDS = 3.0'));
  assert.ok(checker.includes('this._windowProbeIsReady = true'));
});

test('make preflight uses read-only checker and never kills testmanagerd', () => {
  const makefile = readFileSync(join(ROOT, 'Makefile'), 'utf8');
  const target = makefile.split('test-ui-preflight:')[1].split('\npublic-screenshots:')[0];

  assert.ok(target.includes('scripts/check-ui-test-host.mjs'));
  assert.ok(target.includes('with timeout of 3 seconds'));
  assert.ok(!target.includes('killall testmanagerd'));
  assert.ok(!target.includes('System Events'));
});

test('ui test bundle never answers external prompts', () => {
  const supportDir = dirname(UI_TEST_SUPPORT);
  const source = readFileSync(join(supportDir, 'PortavozUITestCase.swift'), 'utf8');

  assert.ok(source.includes('addUIInterruptionMonitor'));
  assert.ok(source.includes('self.stopForUnexpectedInterruption(reason: "interruption")'));
  assert.ok(source.includes('private func stopForUnexpectedInterruption(reason: String) -> Never'));
  assert.ok(source.includes('? "complete" : "absent"'));
  assert.ok(!source.includes('com.apple.UserNotificationCenter'));
  assert.ok(!source.includes('typeKey(.escape'));
  assert.ok(!source.includes('.click()'));
  assert.ok(!source.includes('return true'));
  assert.ok(!source.includes('return false'));
  const guard = source.split('private func stopForUnexpectedInterruption')[1].split('\n    }\n')[0];
  assert.ok(guard.includes('exit(EXIT_FAILURE)'));
  assert.ok(!guard.includes('record(XCTIssue('));
  assert.ok(!guard.includes('continueAfterFailure'));
  const cleanup = guard.indexOf('UITestStorage.end(ownerID:');
  const stopLine = guard.indexOf('FileHandle.standardError.write');
  assert.ok(cleanup >= 0 && cleanup < stopLine);
  assert.ok(stopLine < guard.indexOf('exit(EXIT_FAILURE)'));
  assert.ok(source.includes('exit(EXIT_FAILURE)'));
  for (const name of readdirSync(supportDir).filter((entry) => entry.endsWith('.swift'))) {
    if (name === 'PortavozUITestCase.swift') continue;
    const journey = readFileSync(join(supportDir, name), 'utf8');
    assert.ok(!journey.includes('addUIInterruptionMonitor'), name);
    assert.ok(!journey.includes(': XCTestCase'), name);
  }
});

test('hygiene owns preflight policy without UI workflow duplication', () => {
  const workflow = readFileSync(join(ROOT, '.github/workflows/ci.yml'), 'utf8');
  const hygiene = readFileSync(join(ROOT, 'scripts/check-repository-hygiene.sh'), 'utf8');

  assert.ok(hygiene.includes('scripts/check_ui_test_host.test.mjs'));
  assert.ok(!workflow.includes('scripts/check_ui_test_host.test.mjs'));
  assert.ok(workflow.includes('make test-ui-run'));
});

test('SystemHostProbe reuses an existing executable probeBinary without recompiling', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-host-probe-reuse-'));
  try {
    const binary = join(dir, 'ui-test-window-probe');
    writeFileSync(binary, '#!/bin/sh\nexit 0\n', 'utf8');
    chmodSync(binary, 0o755);
    const invocations = [];
    const probe = new preflight.SystemHostProbe({
      probeBinary: binary,
      commandRunner: (args) => {
        invocations.push(args);
        return {
          returncode: 0,
          stdout: '{"notificationCenter":0,"securityAgent":0,"secureInput":false}',
          stderr: '',
        };
      },
    });
    assert.deepEqual(probe._blockingWindowCounts(), {
      notificationCenterWindows: 0,
      securityAgentWindows: 0,
      secureInput: false,
    });
    assert.deepEqual(invocations, [[binary]]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('SystemHostProbe compiles probeBinary once when absent and main rejects invalid --probe-binary', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-host-probe-build-'));
  try {
    const binary = join(dir, 'ui-test-window-probe');
    const invocations = [];
    const probe = new preflight.SystemHostProbe({
      probeBinary: binary,
      commandRunner: (args) => {
        invocations.push(args[0]);
        if (args[0] === '/usr/bin/xcrun') {
          writeFileSync(binary, '#!/bin/sh\nexit 0\n', 'utf8');
          chmodSync(binary, 0o755);
          return { returncode: 0, stdout: '', stderr: '' };
        }
        return {
          returncode: 0,
          stdout: '{"notificationCenter":0,"securityAgent":0,"secureInput":false}',
          stderr: '',
        };
      },
    });
    probe._blockingWindowCounts();
    probe._blockingWindowCounts();
    assert.deepEqual(invocations, ['/usr/bin/xcrun', binary, binary]);
    assert.equal(preflight.main(['--probe-binary', '   ']), 2);
    assert.equal(preflight.main(['--unknown-flag']), 2);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
