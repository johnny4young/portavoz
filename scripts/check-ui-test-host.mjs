#!/usr/bin/env node
// Refuse to start macOS XCUITest while the shared host is contaminated.
//
// The check is deliberately read-only. It samples process identity,
// CoreGraphics owner/layer metadata, and a content-free Secure Input bit twice.
// Secure Input alone is advisory: it does not establish an input failure in
// XCUITest, whose real keyboard assertions remain authoritative. The check
// never reads window titles or dialog content, and never dismisses a prompt or
// terminates another process.

import { spawnSync } from 'node:child_process';
import { accessSync, constants as fsConstants, mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

const THIS_FILE = fileURLToPath(import.meta.url);

export const SETTLE_SECONDS = 1.0;
export const ALLOW_NOTIFICATION_CENTER_ENV = 'PORTAVOZ_UI_TEST_ALLOW_NOTIFICATION_CENTER_ALERTS';
export const PROCESS_PROBE_TIMEOUT_SECONDS = 3.0;
export const WINDOW_PROBE_BUILD_TIMEOUT_SECONDS = 60.0;
export const WINDOW_PROBE_OBSERVATION_TIMEOUT_SECONDS = 3.0;
export const WINDOW_INVENTORY_KEYS = new Set([
  'notificationCenter',
  'securityAgent',
  'secureInput',
]);
export const WINDOW_PROBE = join(dirname(THIS_FILE), 'ui-test-window-probe.swift');

const SLEEP_ARRAY = new Int32Array(new SharedArrayBuffer(4));

function defaultSleep(seconds) {
  Atomics.wait(SLEEP_ARRAY, 0, 0, Math.max(0, Math.round(seconds * 1000)));
}

// A busy Mac's process list passes spawnSync's 1 MiB default.
const COMMAND_OUTPUT_LIMIT = 64 * 1024 * 1024;

function defaultCommandRunner(args, { timeout }) {
  const result = spawnSync(args[0], args.slice(1), {
    encoding: 'utf8',
    timeout: timeout * 1000,
    killSignal: 'SIGKILL',
    maxBuffer: COMMAND_OUTPUT_LIMIT,
  });
  if (result.error) throw result.error;
  return {
    returncode: result.status ?? 1,
    stdout: result.stdout ?? '',
    stderr: result.stderr ?? '',
  };
}

export class ProbeFailure extends Error {
  constructor(message) {
    super(message);
    this.name = 'ProbeFailure';
  }
}

export function createProcessRecord({ pid, executableName, command }) {
  return Object.freeze({ pid, executableName, command });
}

export function createHostSnapshot({
  processes = [],
  notificationCenterWindows = 0,
  securityAgentWindows = 0,
  secureInput = false,
} = {}) {
  return Object.freeze({
    processes: Object.freeze([...processes]),
    notificationCenterWindows,
    securityAgentWindows,
    secureInput,
  });
}

export class HostBlockers {
  constructor({
    notificationCenter,
    securityAgent,
    xcodeTestProcessCount,
    uiTestRunnerCount,
  }) {
    this.notificationCenter = notificationCenter;
    this.securityAgent = securityAgent;
    this.xcodeTestProcessCount = xcodeTestProcessCount;
    this.uiTestRunnerCount = uiTestRunnerCount;
    Object.freeze(this);
  }

  get isEmpty() {
    return !(
      this.notificationCenter
      || this.securityAgent
      || this.xcodeTestProcessCount
      || this.uiTestRunnerCount
    );
  }
}

export class SystemHostProbe {
  constructor({ workspace, probeBinary, commandRunner = defaultCommandRunner }) {
    this._windowProbeBinary = probeBinary ?? join(workspace, 'ui-test-window-probe');
    this._reuseExistingProbeBinary = probeBinary !== undefined;
    this._commandRunner = commandRunner;
    this._windowProbeIsReady = false;
  }

  snapshot() {
    return createHostSnapshot({
      processes: SystemHostProbe._processes(),
      ...this._blockingWindowCounts(),
    });
  }

  static _processes() {
    let result;
    try {
      result = defaultCommandRunner(['/bin/ps', '-axo', 'pid=,ucomm=,command='], {
        timeout: PROCESS_PROBE_TIMEOUT_SECONDS,
      });
    } catch {
      throw new ProbeFailure('process inventory unavailable');
    }
    if (result.returncode !== 0) {
      throw new ProbeFailure('process inventory unavailable');
    }
    return parseProcessInventory(result.stdout);
  }

  static _isExecutableFile(filePath) {
    try {
      if (statSync(filePath).isFile()) {
        accessSync(filePath, fsConstants.X_OK);
        return true;
      }
    } catch {
      return false;
    }
    return false;
  }

  _compileWindowProbeIfNeeded() {
    if (this._windowProbeIsReady) return;
    if (this._reuseExistingProbeBinary && SystemHostProbe._isExecutableFile(this._windowProbeBinary)) {
      this._windowProbeIsReady = true;
      return;
    }
    let result;
    try {
      result = this._commandRunner(
        [
          '/usr/bin/xcrun',
          'swiftc',
          '-warnings-as-errors',
          WINDOW_PROBE,
          '-o',
          this._windowProbeBinary,
        ],
        { timeout: WINDOW_PROBE_BUILD_TIMEOUT_SECONDS },
      );
    } catch {
      throw new ProbeFailure('blocking-window probe build unavailable');
    }
    if (result.returncode !== 0 || !SystemHostProbe._isExecutableFile(this._windowProbeBinary)) {
      throw new ProbeFailure('blocking-window probe build unavailable');
    }
    this._windowProbeIsReady = true;
  }

  _blockingWindowCounts() {
    this._compileWindowProbeIfNeeded();
    let result;
    try {
      result = this._commandRunner([this._windowProbeBinary], {
        timeout: WINDOW_PROBE_OBSERVATION_TIMEOUT_SECONDS,
      });
    } catch {
      throw new ProbeFailure('blocking-window inventory unavailable');
    }
    if (result.returncode !== 0) {
      throw new ProbeFailure('blocking-window inventory unavailable');
    }
    let notificationCenter;
    let securityAgent;
    let secureInput;
    try {
      [notificationCenter, securityAgent, secureInput] = parseWindowInventory(result.stdout);
    } catch {
      throw new ProbeFailure('blocking-window inventory malformed');
    }
    return {
      notificationCenterWindows: notificationCenter,
      securityAgentWindows: securityAgent,
      secureInput,
    };
  }
}

export function parseWindowInventory(output) {
  const nonIntegerKeys = new Set();
  const payload = JSON.parse(output, (key, value, context) => {
    if (
      (key === 'notificationCenter' || key === 'securityAgent')
      && typeof value === 'number'
      && !/^-?\d+$/.test(context.source)
    ) {
      nonIntegerKeys.add(key);
    }
    return value;
  });
  if (
    !payload
    || typeof payload !== 'object'
    || Array.isArray(payload)
    || Object.keys(payload).length !== WINDOW_INVENTORY_KEYS.size
    || !Object.keys(payload).every((key) => WINDOW_INVENTORY_KEYS.has(key))
  ) {
    throw new TypeError('window inventory has an unexpected shape');
  }
  for (const key of ['notificationCenter', 'securityAgent']) {
    if (nonIntegerKeys.has(key)) {
      throw new RangeError(`${key} must be a nonnegative integer`);
    }
  }
  return [
    exactNonnegativeInt(payload, 'notificationCenter'),
    exactNonnegativeInt(payload, 'securityAgent'),
    exactBool(payload, 'secureInput'),
  ];
}

export function exactNonnegativeInt(payload, key) {
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
    throw new TypeError('window inventory must be an object');
  }
  const value = payload[key];
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
    throw new RangeError(`${key} must be a nonnegative integer`);
  }
  return value;
}

export function exactBool(payload, key) {
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
    throw new TypeError('window inventory must be an object');
  }
  const value = payload[key];
  if (typeof value !== 'boolean') {
    throw new RangeError(`${key} must be a boolean`);
  }
  return value;
}

export function parseProcessInventory(output) {
  const records = [];
  for (const line of output.split(/\r?\n/)) {
    const match = line.trim().match(/^(\S+)\s+(\S+)\s+([\s\S]+)$/);
    if (!match) continue;
    if (!/^[+-]?\d+$/.test(match[1])) continue;
    const pid = Number.parseInt(match[1], 10);
    if (pid > 0 && match[2] && match[3]) {
      records.push(
        createProcessRecord({
          pid,
          executableName: match[2],
          command: match[3],
        }),
      );
    }
  }
  return Object.freeze(records);
}

const XCODE_TEST_ACTION = /(?:^|\s)(?:test|test-without-building)(?:\s|$)/i;
const UI_TEST_RUNNER = /(?:^|[/\s])(?:[^/\s]*UITests-Runner|XCTRunner)(?:[/\s]|$)/i;
const XCTEST_UI_BUNDLE = /(?:^|[/\s])xctest(?:\s|$).*?(?:^|[/\s])[^/\s]*UITests\.xctest(?:[/\s]|$)/i;

export function processKind(processRecord) {
  const executableName = processRecord.executableName.toLowerCase();
  const cmd = processRecord.command;
  if (executableName === 'xcodebuild' && XCODE_TEST_ACTION.test(cmd)) {
    return 'xcode-test';
  }
  if (
    executableName === 'xctrunner'
    || executableName.includes('uitests')
    || UI_TEST_RUNNER.test(cmd)
    || (executableName === 'xctest' && XCTEST_UI_BUNDLE.test(cmd))
  ) {
    return 'ui-test-runner';
  }
  return null;
}

export function classify(snapshot, { allowNotificationCenterAlerts = false } = {}) {
  const kinds = [];
  for (const proc of snapshot.processes) {
    const kind = processKind(proc);
    if (kind !== null) kinds.push(kind);
  }
  return new HostBlockers({
    notificationCenter: snapshot.notificationCenterWindows > 0 && !allowNotificationCenterAlerts,
    securityAgent: snapshot.securityAgentWindows > 0,
    xcodeTestProcessCount: kinds.filter((k) => k === 'xcode-test').length,
    uiTestRunnerCount: kinds.filter((k) => k === 'ui-test-runner').length,
  });
}

export function explain(blockers, writeLine) {
  writeLine('⛔️ XCUITest host is not idle.');
  if (blockers.securityAgent) {
    writeLine('   A SecurityAgent authentication window is visible; resolve it manually.');
  }
  if (blockers.notificationCenter) {
    writeLine('   A Notification Center alert is visible; answer or dismiss it manually.');
  }
  if (blockers.xcodeTestProcessCount) {
    writeLine('   Another xcodebuild test command is active; let it finish first.');
  }
  if (blockers.uiTestRunnerCount) {
    writeLine('   Another XCUITest runner is active; let it finish first.');
  }
  writeLine('   No prompt was read or dismissed and no process was terminated.');
}

export function runPreflight(
  probe,
  {
    writeLine = (line) => console.log(line),
    sleeper = defaultSleep,
    allowNotificationCenterAlerts = false,
  } = {},
) {
  let firstSnapshot;
  let secondSnapshot;
  let second;
  try {
    firstSnapshot = probe.snapshot();
    const first = classify(firstSnapshot, { allowNotificationCenterAlerts });
    if (!first.isEmpty) {
      explain(first, writeLine);
      return 1;
    }
    sleeper(SETTLE_SECONDS);
    secondSnapshot = probe.snapshot();
    second = classify(secondSnapshot, { allowNotificationCenterAlerts });
  } catch (error) {
    if (error instanceof ProbeFailure) {
      writeLine(`⛔️ XCUITest host preflight failed: ${error.message}.`);
      writeLine('   No UI test was started; no prompt or process was changed.');
      return 2;
    }
    throw error;
  }
  if (!second.isEmpty) {
    explain(second, writeLine);
    return 1;
  }
  writeLine(
    'UI-test host preflight passed: the host stayed clear of blocking '
      + 'windows and test runners for one second.',
  );
  if (firstSnapshot.secureInput || secondSnapshot.secureInput) {
    writeLine(
      '   Advisory: macOS reports Secure Input enabled. This flag alone '
        + 'does not establish an XCUITest input failure. Keyboard protection '
        + 'is unchanged; real keyboard assertions must still pass.',
    );
  }
  if (allowNotificationCenterAlerts) {
    const observations = [
      firstSnapshot.notificationCenterWindows,
      secondSnapshot.notificationCenterWindows,
    ];
    if (observations.some(Boolean)) {
      writeLine(
        '   Explicit local override accepted only Notification Center '
          + `alerts (content-free observations: ${observations[0]}, `
          + `${observations[1]}); all other blockers remained enforced.`,
      );
    } else {
      writeLine(
        '   No Notification Center alert was observed; the explicit '
          + 'local override relaxed no present blocker.',
      );
    }
  }
  return 0;
}

export function notificationCenterOverride(environment = process.env) {
  const value = Object.prototype.hasOwnProperty.call(environment, ALLOW_NOTIFICATION_CENTER_ENV)
    ? environment[ALLOW_NOTIFICATION_CENTER_ENV]
    : 'false';
  if (value === 'true') return true;
  if (value === 'false') return false;
  throw new ProbeFailure(`${ALLOW_NOTIFICATION_CENTER_ENV} must be exactly true or false`);
}

export function main(argv = process.argv.slice(2)) {
  let directory = null;
  try {
    let values;
    try {
      ({ values } = parseArgs({
        args: argv,
        strict: true,
        allowPositionals: false,
        options: {
          'probe-binary': { type: 'string' },
        },
      }));
    } catch {
      throw new ProbeFailure('invalid host preflight arguments');
    }
    const probeBinaryArg = values['probe-binary'];
    if (probeBinaryArg !== undefined && !probeBinaryArg.trim()) {
      throw new ProbeFailure('--probe-binary must be a non-empty path');
    }
    const allowNotificationCenterAlerts = notificationCenterOverride(process.env);
    let probe;
    if (probeBinaryArg !== undefined) {
      probe = new SystemHostProbe({ probeBinary: resolve(probeBinaryArg) });
    } else {
      directory = mkdtempSync(join(tmpdir(), 'portavoz-ui-host-preflight-'));
      probe = new SystemHostProbe({ workspace: directory });
    }
    return runPreflight(probe, {
      writeLine: (line) => console.log(line),
      allowNotificationCenterAlerts,
    });
  } catch (error) {
    const reason = error instanceof ProbeFailure
      ? error.message
      : 'blocking-window probe workspace unavailable';
    console.log(`⛔️ XCUITest host preflight failed: ${reason}.`);
    console.log('   No UI test was started; no prompt or process was changed.');
    return 2;
  } finally {
    if (directory !== null) {
      rmSync(directory, { recursive: true, force: true });
    }
  }
}

if (process.argv[1] && resolve(process.argv[1]) === THIS_FILE) {
  process.exit(main());
}
