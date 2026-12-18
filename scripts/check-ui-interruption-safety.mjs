#!/usr/bin/env node
// Run positive and deliberately failing UI controls against the real test base.
//
// This is a harness qualification, not a product UI pass or permission test. All
// apps, effects and data are synthetic; no system prompt is requested or answered.

import { spawn, spawnSync } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import {
  closeSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import { constants, machine } from 'node:os';
import { basename, dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { performance } from 'node:perf_hooks';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

import { INTERRUPTION_SIGNATURE } from './ui_test_execution.mjs';

const THIS_FILE = fileURLToPath(import.meta.url);
export const ROOT = resolve(dirname(THIS_FILE), '..');
export const SHARED = '/private/tmp/portavoz-ui-tests';
export const SOURCE_PATHS = Object.freeze([
  'Tests/PortavozUITests/PortavozUITestCase.swift',
  'Tests/PortavozUITests/UITestStorageSupport.swift',
  'Tests/PortavozUITests/UITestWaitSupport.swift',
  'Tests/PortavozUITests/UITestKeyboardSupport.swift',
  'Tests/Support/UITestScratch.swift',
  'Tests/Support/UITestActionGeometry.swift',
]);
export const CASES = Object.freeze({
  testUninterruptedActionAndTeardown: new Set(['target']),
  testSyntheticChoiceIsObservable: new Set(['choice']),
  testSynchronousInterruption: new Set(),
  testAsynchronousInterruption: new Set(),
  testUninterruptedKeyboardInputAndTeardown: new Set(['typed']),
  testSynchronousTextInterruption: new Set(),
  testAsynchronousTextInterruption: new Set(),
  testSynchronousTraversalInterruption: new Set(),
  testAsynchronousTraversalInterruption: new Set(),
  testSameApplicationModalChoiceIsObservable: new Set(['modal-choice', 'typed']),
  testSynchronousSameApplicationModalInterruption: new Set(),
  testAsynchronousSameApplicationModalInterruption: new Set(),
  testSameApplicationModalRejectsBackgroundAnchor: new Set(),
  testAppModalDialogChoiceIsObservable: new Set(['modal-choice', 'typed']),
  testSynchronousAppModalDialogInterruption: new Set(),
  testAsynchronousAppModalDialogInterruption: new Set(),
  testExpectedNativePickerChoiceIsObservable: new Set(['file-choice']),
  testUnexpectedNativePickerRejectsTraversal: new Set(),
  testNativePickerRejectsBackgroundAnchor: new Set(),
  testNativePickerRejectsAncestorAnchor: new Set(),
});
export const NO_OVERLAY_CASES = new Set([
  'testUninterruptedActionAndTeardown',
  'testUninterruptedKeyboardInputAndTeardown',
  'testSameApplicationModalChoiceIsObservable',
  'testSynchronousSameApplicationModalInterruption',
  'testAsynchronousSameApplicationModalInterruption',
  'testSameApplicationModalRejectsBackgroundAnchor',
  'testAppModalDialogChoiceIsObservable',
  'testSynchronousAppModalDialogInterruption',
  'testAsynchronousAppModalDialogInterruption',
  'testExpectedNativePickerChoiceIsObservable',
  'testUnexpectedNativePickerRejectsTraversal',
  'testNativePickerRejectsBackgroundAnchor',
  'testNativePickerRejectsAncestorAnchor',
]);
// Each negative control must stop through the exact refusal path it targets:
// a pointer interruption enters the monitor, a foreign overlay removes keyboard
// ownership, and an unexpected or mismatched modal fails the modal context.
export const STOP_REASONS = Object.freeze({
  testSynchronousInterruption: 'interruption',
  testAsynchronousInterruption: 'interruption',
  testSynchronousTextInterruption: 'keyboard-owner',
  testAsynchronousTextInterruption: 'keyboard-owner',
  testSynchronousTraversalInterruption: 'keyboard-owner',
  testAsynchronousTraversalInterruption: 'keyboard-owner',
  testSynchronousSameApplicationModalInterruption: 'modal-context',
  testAsynchronousSameApplicationModalInterruption: 'modal-context',
  testSameApplicationModalRejectsBackgroundAnchor: 'modal-context',
  testSynchronousAppModalDialogInterruption: 'modal-context',
  testAsynchronousAppModalDialogInterruption: 'modal-context',
  testUnexpectedNativePickerRejectsTraversal: 'modal-context',
  testNativePickerRejectsBackgroundAnchor: 'modal-context',
  testNativePickerRejectsAncestorAnchor: 'modal-context',
});
export const KEYBOARD_REFUSAL_PREFIX = Buffer.from('PORTAVOZ_UI_KEYBOARD_REFUSAL', 'utf8');
// A missing/ambiguous fixture receiver is not evidence that the foreign overlay
// took ownership. Only these two observations establish the intended control.
export const FOREIGN_KEYBOARD_REFUSAL =
  /(?<=^|\n)PORTAVOZ_UI_KEYBOARD_REFUSAL cause=(?:target-not-foreground|frontmost-mismatch)(?=\n|$)/;
export const OWNED_EXIT_SECONDS = 10;
export const OWNED_STOP_GRACE_SECONDS = 5;

const SLEEP_ARRAY = new Int32Array(new SharedArrayBuffer(4));

function sleepSeconds(seconds) {
  Atomics.wait(SLEEP_ARRAY, 0, 0, Math.max(0, Math.round(seconds * 1000)));
}

function collectSwiftFiles(directory) {
  const results = [];
  function walk(current) {
    for (const entry of readdirSync(current, { withFileTypes: true })) {
      const fullPath = join(current, entry.name);
      if (entry.isDirectory()) {
        walk(fullPath);
      } else if (entry.isFile() && entry.name.endsWith('.swift')) {
        results.push(fullPath);
      }
    }
  }
  walk(directory);
  return results.sort();
}

export function sourceHashes() {
  const paths = SOURCE_PATHS.map((entry) => join(ROOT, entry));
  paths.push(...collectSwiftFiles(join(ROOT, 'Tests/UIInterruptionFixtures')));
  paths.push(join(ROOT, 'Tests/UIInterruptionFixtures/project.yml'));
  // The emitted stop line must match the product classifier's signature.
  paths.push(
    THIS_FILE,
    join(ROOT, 'scripts/ui_test_execution.mjs'),
    join(ROOT, 'packaging/portavoz-uitests.entitlements'),
  );
  const hashes = {};
  for (const filePath of paths) {
    const key = relative(ROOT, filePath).split('\\').join('/');
    hashes[key] = createHash('sha256').update(readFileSync(filePath)).digest('hex');
  }
  return hashes;
}

export function command(args, logPath, { environment, timeout }) {
  const fd = openSync(logPath, 'wx');
  try {
    const result = spawnSync(args[0], args.slice(1), {
      cwd: ROOT,
      env: environment,
      stdio: ['ignore', fd, fd],
      timeout: timeout * 1000,
      killSignal: 'SIGKILL',
    });
    if (result.error) {
      if (result.error.code === 'ETIMEDOUT') {
        const error = new Error(`command timed out: ${args[0]}`);
        error.code = 'ETIMEDOUT';
        throw error;
      }
      throw result.error;
    }
    return result.status ?? 1;
  } finally {
    closeSync(fd);
  }
}

export function requireCondition(condition, message) {
  if (!condition) {
    throw new Error(message);
  }
}

function setsEqual(left, right) {
  if (left.size !== right.size) return false;
  for (const item of left) {
    if (!right.has(item)) return false;
  }
  return true;
}

function escapeRegExp(text) {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function countOccurrences(haystack, needle) {
  let count = 0;
  let offset = 0;
  while (true) {
    const index = haystack.indexOf(needle, offset);
    if (index === -1) return count;
    count += 1;
    offset = index + needle.length;
  }
}

export function validateCase(name, code, log, summary, effects, { pathExists = existsSync } = {}) {
  const logBuffer = Buffer.isBuffer(log) ? log : Buffer.from(log, 'utf8');
  const logText = logBuffer.toString('latin1');
  const effectSet = effects instanceof Set ? effects : new Set(effects);
  const negative = CASES[name].size === 0;
  // A helper can vanish by trapping before its parent-exit callback runs.
  // Require that callback's own acknowledgement, not just process absence,
  // alongside the overlay's on-screen readiness receipt.
  const expected = new Set(CASES[name]);
  if (!NO_OVERLAY_CASES.has(name)) {
    expected.add('overlay-ready');
    expected.add('overlay-owner-exit');
  }
  requireCondition(
    setsEqual(effectSet, expected),
    `${name}: unexpected or missing synthetic action/lifecycle effect`,
  );
  requireCondition(
    summary?.totalTestCount === 1 && summary?.skippedTests === 0,
    `${name}: expected exactly one executed case, not a restarted empty suite`,
  );
  if (negative) {
    requireCondition(
      code !== 0 && summary?.failedTests === 1 && summary?.passedTests === 0,
      `${name}: the interruption must remain a failed invocation`,
    );
    requireCondition(
      logBuffer.includes(Buffer.from('FIXTURE_INTERRUPTION_READY', 'utf8')),
      `${name}: the controlled window was not ready`,
    );
    // Built from the classifier's own signature, so a drift between the
    // guard's line and product classification fails this control.
    const stopLine = `${INTERRUPTION_SIGNATURE.toString('latin1')}complete reason=${STOP_REASONS[name]}`;
    const stoppedMatch = new RegExp(`(?<=^|\\n)${escapeRegExp(stopLine)}(?=\\n|$)`).exec(logText);
    requireCondition(
      stoppedMatch !== null,
      `${name}: the real guard did not stop through its expected path with owned cleanup`,
    );
    if (STOP_REASONS[name] === 'keyboard-owner') {
      const witness = FOREIGN_KEYBOARD_REFUSAL.exec(logText);
      const refusalCount = countOccurrences(logBuffer, KEYBOARD_REFUSAL_PREFIX);
      requireCondition(
        refusalCount === 1
          && witness !== null
          && witness.index + witness[0].length < stoppedMatch.index,
        `${name}: missing, duplicate or unexpected keyboard ownership observation`,
      );
    } else {
      requireCondition(
        !logBuffer.includes(KEYBOARD_REFUSAL_PREFIX),
        `${name}: unexpected keyboard ownership observation on a different stop path`,
      );
    }
  } else {
    requireCondition(
      code === 0 && summary?.passedTests === 1 && summary?.failedTests === 0,
      `${name}: positive control did not pass`,
    );
    requireCondition(
      !logBuffer.includes(Buffer.from('PORTAVOZ_UI_INTERRUPTION_BLOCKED', 'utf8')),
      `${name}: positive control was interrupted`,
    );
    requireCondition(
      !logBuffer.includes(KEYBOARD_REFUSAL_PREFIX),
      `${name}: positive control refused keyboard ownership`,
    );
  }
  for (const forbidden of [
    'FIXTURE_FALLBACK_REACHED',
    'FIXTURE_TARGET_CONTINUED',
    'cleanup=failed',
    'cleanup=absent',
  ]) {
    requireCondition(
      !logBuffer.includes(Buffer.from(forbidden, 'utf8')),
      `${name}: fallback, continuation or incomplete cleanup observed`,
    );
  }
  const scratchMatches = [...logText.matchAll(/(?<=^|\n)FIXTURE_SCRATCH=([^\n]+)(?=\n|$)/g)];
  requireCondition(
    scratchMatches.length === 1,
    `${name}: missing or duplicate owned scratch receipt`,
  );
  const scratchPath = scratchMatches[0][1];
  const scratchParent = dirname(scratchPath);
  const scratchGrandparent = dirname(scratchParent);
  requireCondition(
    scratchGrandparent === SHARED && basename(scratchParent).startsWith('portavoz-ui-'),
    `${name}: unexpected scratch boundary`,
  );
  requireCondition(
    !pathExists(scratchParent),
    `${name}: owned scratch survived cleanup`,
  );
}

function resolveWithExistingPrefix(targetPath) {
  let current = resolve(targetPath);
  const tail = [];
  while (true) {
    try {
      const real = realpathSync(current);
      return tail.length > 0 ? join(real, ...tail.reverse()) : real;
    } catch {
      const parent = dirname(current);
      if (parent === current) {
        return tail.length > 0 ? join(current, ...tail.reverse()) : current;
      }
      tail.push(basename(current));
      current = parent;
    }
  }
}

function isRelativeTo(targetPath, basePath) {
  const rel = relative(basePath, targetPath);
  return rel === '' || (!rel.startsWith('..') && !isAbsolute(rel));
}

export function ownedFixtureProcesses(products, psOutput) {
  const resolvedProducts = resolveWithExistingPrefix(products);
  const owned = [];
  for (const row of psOutput.split(/\r?\n/)) {
    const match = row.trim().match(/^(\d+)\s+([\s\S]+)$/);
    if (!match || !match[2].includes('Interruption')) continue;
    let executable;
    try {
      executable = resolveWithExistingPrefix(match[2].trim());
    } catch {
      continue;
    }
    if (isRelativeTo(executable, resolvedProducts)) {
      owned.push(Number.parseInt(match[1], 10));
    }
  }
  return owned;
}

export function listOwnedFixtureProcesses(products) {
  const result = spawnSync('ps', ['-axo', 'pid=,comm='], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  if (result.error) throw result.error;
  if (result.status !== 0) {
    throw new Error(`ps failed with exit status ${result.status}`);
  }
  return ownedFixtureProcesses(products, result.stdout);
}

export function waitForOwnedAppsToExit(products, {
  listProcesses = listOwnedFixtureProcesses,
  sleep = sleepSeconds,
  now = () => performance.now() / 1000,
} = {}) {
  const deadline = now() + OWNED_EXIT_SECONDS;
  while (listProcesses(products).length > 0) {
    requireCondition(now() < deadline, 'owned fixture process survived teardown');
    sleep(0.1);
  }
}

export function stopOwnedFixtureProcesses(products, {
  listProcesses = listOwnedFixtureProcesses,
  killProcess = (pid, sig) => process.kill(pid, sig),
  sleep = sleepSeconds,
  now = () => performance.now() / 1000,
  graceSeconds = OWNED_STOP_GRACE_SECONDS,
} = {}) {
  const stopped = listProcesses(products);
  for (const sig of ['SIGTERM', 'SIGKILL']) {
    for (const pid of listProcesses(products)) {
      try {
        killProcess(pid, sig);
      } catch (error) {
        if (error?.code !== 'ESRCH') throw error;
      }
    }
    const deadline = now() + graceSeconds;
    while (listProcesses(products).length > 0 && now() < deadline) {
      sleep(0.1);
    }
    if (listProcesses(products).length === 0) break;
  }
  return stopped;
}

export function runCase(
  name,
  common,
  output,
  owned,
  environment,
  products,
  { commandRunner = command } = {},
) {
  requireCondition(
    commandRunner(
      ['node', 'scripts/check-ui-test-host.mjs', '--probe-binary', join(output, 'ui-test-window-probe')],
      join(output, `${name}-preflight.log`),
      {
        environment,
        timeout: 90,
      },
    ) === 0,
    'host preflight failed; no UI control started',
  );
  const effects = join(owned, name);
  mkdirSync(effects, { mode: 0o700 });
  environment.TEST_RUNNER_PROOF_EFFECTS_ROOT = effects;
  const result = join(output, `${name}.xcresult`);
  const log = join(output, `${name}.log`);
  const started = performance.now() / 1000;
  let code;
  try {
    code = commandRunner(
      [
        'xcodebuild',
        'test-without-building',
        ...common,
        '-parallel-testing-enabled',
        'NO',
        `-only-testing:InterruptionProofTests/InterruptionSafetyTests/${name}`,
        '-resultBundlePath',
        result,
      ],
      log,
      { environment, timeout: 180 },
    );
  } catch (error) {
    if (error?.code === 'ETIMEDOUT') {
      throw new Error(`${name}: control exceeded its time limit`);
    }
    throw error;
  }
  writeFileSync(join(output, `${name}.exit`), `${code}\n`, 'utf8');
  const summaryRun = spawnSync(
    'xcrun',
    ['xcresulttool', 'get', 'test-results', 'summary', '--path', result, '--format', 'json'],
    { env: environment, encoding: 'utf8', timeout: 30_000, maxBuffer: 64 * 1024 * 1024 },
  );
  if (summaryRun.error) throw summaryRun.error;
  if (summaryRun.status !== 0) {
    throw new Error(`xcresulttool failed with status ${summaryRun.status}`);
  }
  const summary = JSON.parse(summaryRun.stdout);
  waitForOwnedAppsToExit(products);
  const observed = new Set(readdirSync(effects));
  const sortedObserved = [...observed].sort();
  writeFileSync(join(output, `${name}-effects.json`), `${JSON.stringify(sortedObserved)}\n`, 'utf8');
  validateCase(name, code, readFileSync(log), summary, observed);
  return {
    case: name,
    invocationExitCode: code,
    expectedFailure: CASES[name].size === 0,
    effects: sortedObserved,
    ownedCleanup: 'complete',
    invocationWallSeconds: performance.now() / 1000 - started,
  };
}

function objectsEqual(left, right) {
  const leftKeys = Object.keys(left).sort();
  const rightKeys = Object.keys(right).sort();
  if (leftKeys.length !== rightKeys.length) return false;
  return leftKeys.every((key, index) => key === rightKeys[index] && left[key] === right[key]);
}

export function run(
  output,
  {
    commandRunner = command,
    sharedBase = SHARED,
    caseRunner = runCase,
    stopProcesses = stopOwnedFixtureProcesses,
    effects = null,
    stillSupervised = () => true,
  } = {},
) {
  const resolvedOutput = resolve(output);
  if (existsSync(resolvedOutput)) {
    throw new Error(`output directory already exists: ${resolvedOutput}`);
  }
  mkdirSync(resolvedOutput, { recursive: true, mode: 0o700 });
  const before = sourceHashes();
  const environment = { ...process.env };
  environment.DEVELOPER_DIR ??= '/Applications/Xcode.app/Contents/Developer';
  requireCondition(
    commandRunner(
      ['xcodegen', 'generate', '--spec', join(ROOT, 'Tests/UIInterruptionFixtures/project.yml'), '--project', resolvedOutput],
      join(resolvedOutput, 'generate.log'),
      { environment, timeout: 60 },
    ) === 0,
    'fixture project generation failed',
  );
  const common = [
    '-project',
    join(resolvedOutput, 'InterruptionProof.xcodeproj'),
    '-scheme',
    'InterruptionProof',
    '-destination',
    `platform=macOS,arch=${machine()}`,
    '-derivedDataPath',
    join(resolvedOutput, 'build'),
  ];
  const buildStarted = performance.now() / 1000;
  requireCondition(
    commandRunner(
      [
        'xcodebuild',
        'build-for-testing',
        ...common,
        'SWIFT_TREAT_WARNINGS_AS_ERRORS=YES',
        `PORTAVOZ_UI_FIXTURE_ENTITLEMENTS=${join(ROOT, 'packaging/portavoz-uitests.entitlements')}`,
      ],
      join(resolvedOutput, 'build.log'),
      { environment, timeout: 600 },
    ) === 0,
    'strict fixture build failed',
  );
  const buildSeconds = performance.now() / 1000 - buildStarted;
  mkdirSync(sharedBase, { recursive: true, mode: 0o700 });
  const info = lstatSync(sharedBase);
  requireCondition(
    info.isDirectory() && (info.mode & 0o7777) === 0o700 && info.uid === process.getuid(),
    'unsafe synthetic fixture shared base',
  );
  const products = resolveWithExistingPrefix(join(resolvedOutput, 'build/Build/Products/Debug'));
  environment.TEST_RUNNER_PROOF_OVERLAY_EXECUTABLE = join(
    products,
    'InterruptionOverlay.app/Contents/MacOS/InterruptionOverlay',
  );
  const receipts = [];
  const owned = effects ?? mkdtempSync(join(sharedBase, 'interruption-effects-'));
  if (effects !== null) mkdirSync(owned, { mode: 0o700 });
  try {
    for (const name of Object.keys(CASES)) {
      // An orphaned worker has nobody left to stop it or clean up after it.
      requireCondition(stillSupervised(), 'supervisor is gone; no further control started');
      try {
        receipts.push(caseRunner(name, common, resolvedOutput, owned, environment, products));
      } catch (error) {
        // Fail closed, but never leave this invocation's synthetic
        // windows running over the next UI command.
        if (stopProcesses(products).length > 0) {
          console.log(`${name}: stopped this invocation's own fixture processes after failure`);
        }
        throw error;
      }
      console.log(
        `${name}: ${CASES[name].size === 0 ? 'expected failure retained' : 'positive control passed'}`,
      );
    }
  } finally {
    rmSync(owned, { recursive: true, force: true });
  }
  requireCondition(objectsEqual(sourceHashes(), before), 'sources changed during fixture qualification');
  writeFileSync(
    join(resolvedOutput, 'qualification.json'),
    `${JSON.stringify({
      schemaVersion: 1,
      scope: 'synthetic-interruption-harness-only',
      sourceSHA256: before,
      buildWallSeconds: buildSeconds,
      cases: receipts,
    }, null, 2)}\n`,
    'utf8',
  );
}

// run() is synchronous, so Node cannot act on a signal while it waits on
// xcodebuild, and xcodebuild outlives SIGINT. This process stays free to end
// the worker's own process group and do the cleanup the worker never reached.
export function supervise(
  output,
  {
    workerArguments = (effects) => [
      THIS_FILE, '--worker', String(process.pid), '--output', output, '--effects', effects,
    ],
    sharedBase = SHARED,
    stopProcesses = stopOwnedFixtureProcesses,
    killGroup = (leader) => process.kill(-leader, 'SIGKILL'),
  } = {},
) {
  const effects = join(sharedBase, `interruption-effects-${randomBytes(6).toString('hex')}`);
  const worker = spawn(process.execPath, workerArguments(effects), { detached: true, stdio: 'inherit' });
  return new Promise((done, fail) => {
    const signals = ['SIGINT', 'SIGTERM', 'SIGHUP', 'SIGQUIT'];
    let received = null;
    const endGroup = () => {
      try {
        killGroup(worker.pid);
      } catch (error) {
        // macOS answers EPERM while the group's only members are unreaped.
        if (error?.code !== 'ESRCH' && error?.code !== 'EPERM') throw error;
      }
    };
    const endWorker = (signal) => {
      received ??= signal;
      endGroup();
    };
    const settle = (finish, value) => {
      for (const signal of signals) process.off(signal, endWorker);
      finish(value);
    };
    for (const signal of signals) process.on(signal, endWorker);
    worker.on('error', (error) => settle(fail, error));
    worker.on('exit', (code, signal) => {
      if (received === null && signal === null) {
        settle(done, { status: code, signal: null });
        return;
      }
      try {
        // A worker ended from outside leaves its own children running.
        endGroup();
        stopProcesses(join(output, 'build/Build/Products/Debug'));
        rmSync(effects, { recursive: true, force: true });
      } catch (error) {
        settle(fail, error);
        return;
      }
      console.error(
        `Stopped by ${received ?? signal}: ended this run's own fixture processes and removed their effects.`,
      );
      settle(
        done,
        received === null
          ? { status: 1, signal: null }
          : { status: 128 + constants.signals[received], signal: received },
      );
    });
  });
}

export async function main(argv = process.argv.slice(2), options = {}) {
  const { values } = parseArgs({
    args: argv,
    strict: true,
    allowPositionals: false,
    options: {
      output: { type: 'string' },
      worker: { type: 'string' },
      effects: { type: 'string' },
    },
  });
  if (!values.output) {
    console.error('missing required option --output');
    return 2;
  }
  const output = resolve(values.output);
  if (values.worker === undefined) {
    if (values.effects !== undefined) {
      console.error('--effects is only for --worker');
      return 2;
    }
    const { status, signal } = await supervise(output, options);
    if (signal === null) return status;
    // Ends by the same signal, so a calling shell or make stops as well.
    process.kill(process.pid, signal);
    await new Promise((wait) => setTimeout(wait, 1000));
    return status;
  }
  const supervisor = Number(values.worker);
  if (!Number.isSafeInteger(supervisor) || supervisor <= 1) {
    console.error('--worker takes the supervisor process id');
    return 2;
  }
  run(output, {
    effects: values.effects ?? null,
    stillSupervised: () => process.ppid === supervisor,
    ...options,
  });
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === THIS_FILE) {
  process.exit(await main());
}
