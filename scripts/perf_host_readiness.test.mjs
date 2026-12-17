import assert from 'node:assert/strict';
import {
  chmodSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join} from 'node:path';
import test from 'node:test';

import * as readiness from './perf_host_readiness.mjs';

const COMMIT = 'a'.repeat(40);
const BINARY = 'b'.repeat(64);

class FakeClock {
  constructor() {
    this.value = 0.0;
  }

  now() {
    return this.value;
  }

  sleep(seconds) {
    this.value += seconds;
  }
}

function defaultPolicy() {
  return new readiness.ReadinessPolicy({
    maximumWaitSeconds: 8.0,
    sampleIntervalSeconds: 1.0,
    requiredConsecutiveSamples: 3,
    maximumCpuCapacityFraction: 0.25,
    maximumLoadPerProcessor: 0.50,
    maximumInterferenceCpuPercent: 2.0,
  });
}

function observation(overrides = {}) {
  const values = {
    processorCount: 14,
    totalCpuPercent: 120.0,
    loadAverageOneMinute: 2.0,
    interferenceCpuPercent: 0.0,
    powerSource: 'ac',
    powerMode: 'automatic',
    thermalState: 'nominal',
    activePortavozAppCount: 0,
    interferenceContributors: [],
    ...overrides,
  };
  if (
    !Object.prototype.hasOwnProperty.call(overrides, 'interferenceContributors')
    && values.interferenceCpuPercent > 0
  ) {
    values.interferenceContributors = [['swift-compiler', values.interferenceCpuPercent]];
  }
  return new readiness.HostObservation(values);
}

function calibration({wall = 160.0, cpu = 159.0} = {}) {
  return new readiness.ThroughputCalibration({
    wallMilliseconds: Array.from({length: 5}, () => wall),
    cpuMilliseconds: Array.from({length: 5}, () => cpu),
  });
}

function runWait(samples, calibrations = null, policy = defaultPolicy()) {
  let sampleIdx = 0;
  const calList = calibrations ?? [calibration()];
  let calIdx = 0;
  const clock = new FakeClock();
  return readiness.waitForReadiness({
    policy,
    sourceCommit: COMMIT,
    binarySha256: BINARY,
    sampler: () => samples[sampleIdx++],
    calibrator: () => calList[calIdx++],
    clock: () => clock.now(),
    sleeper: (s) => clock.sleep(s),
    generatedAt: '2026-08-30T20:00:00Z',
  });
}

test('ready requires three consecutive clean samples', () => {
  const receipt = runWait([
    observation({interferenceCpuPercent: 8.0}),
    observation(),
    observation(),
    observation(),
  ]);
  assert.equal(receipt.outcome, 'ready');
  assert.equal(receipt.observedSampleCount, 4);
  assert.deepEqual(
    receipt.samples.map((item) => item.sequence),
    [2, 3, 4],
  );
  assert.equal(receipt.samples.every((item) => item.reasons.length === 0), true);
  assert.equal(receipt.calibrationAttemptCount, 1);
  assert.deepEqual(receipt.throughputCalibration.reasons, []);
});

test('default dense window rejects periodic symbolication bursts', () => {
  const policy = new readiness.ReadinessPolicy({maximumWaitSeconds: 4.5});
  const clock = new FakeClock();
  const periodic = [];
  for (let i = 0; i < 3; i += 1) {
    periodic.push(
      observation(),
      observation(),
      observation({
        interferenceCpuPercent: 10.0,
        interferenceContributors: [['symbolication', 10.0]],
      }),
    );
  }
  periodic.push(observation());
  let idx = 0;

  const receipt = readiness.waitForReadiness({
    policy,
    sourceCommit: COMMIT,
    binarySha256: BINARY,
    sampler: () => periodic[idx++],
    calibrator: () => {
      assert.fail('periodic host must not calibrate');
    },
    clock: () => clock.now(),
    sleeper: (s) => clock.sleep(s),
    generatedAt: '2026-09-02T17:00:00Z',
  });

  assert.equal(readiness.DEFAULT_SAMPLE_INTERVAL_SECONDS, 0.5);
  assert.equal(readiness.DEFAULT_REQUIRED_CONSECUTIVE_SAMPLES, 10);
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.observedSampleCount, 10);
  assert.equal(receipt.calibrationAttemptCount, 0);
  assert.equal(receipt.samples.some((item) => item.reasons.length > 0), true);
});

test('slow calibration resets passive window before admission', () => {
  const receipt = runWait(
    Array.from({length: 6}, () => observation()),
    [calibration({wall: 240, cpu: 230}), calibration()],
  );
  assert.equal(receipt.outcome, 'ready');
  assert.equal(receipt.observedSampleCount, 6);
  assert.equal(receipt.calibrationAttemptCount, 2);
  assert.deepEqual(
    receipt.samples.map((item) => item.sequence),
    [4, 5, 6],
  );
  assert.deepEqual(receipt.throughputCalibration.reasons, []);
});

test('calibration dispersion blocks at the bounded deadline', () => {
  const receipt = runWait(
    Array.from({length: 9}, () => observation()),
    [calibration({wall: 240, cpu: 230}), calibration({wall: 240, cpu: 230}), calibration({wall: 240, cpu: 230})],
  );
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.calibrationAttemptCount, 2);
  assert.deepEqual(receipt.throughputCalibration.reasons, ['cpu-ceiling', 'wall-ceiling']);
});

test('clean calibration finishing after deadline cannot admit host', () => {
  const clock = new FakeClock();
  const receipt = readiness.waitForReadiness({
    policy: defaultPolicy(),
    sourceCommit: COMMIT,
    binarySha256: BINARY,
    sampler: () => observation(),
    calibrator: () => {
      clock.value += 6.5;
      return calibration();
    },
    clock: () => clock.now(),
    sleeper: (s) => clock.sleep(s),
    generatedAt: '2026-08-30T20:00:00Z',
  });
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.elapsedSeconds, 8.5);
  assert.equal(receipt.calibrationAttemptCount, 1);
  assert.deepEqual(receipt.throughputCalibration.reasons, []);
});

test('passive window at deadline does not start calibration', () => {
  const clock = new FakeClock();
  let calibrationCalls = 0;
  const policy = new readiness.ReadinessPolicy({
    maximumWaitSeconds: 2.0,
    sampleIntervalSeconds: 1.0,
    requiredConsecutiveSamples: 3,
  });
  const receipt = readiness.waitForReadiness({
    policy,
    sourceCommit: COMMIT,
    binarySha256: BINARY,
    sampler: () => observation(),
    calibrator: () => {
      calibrationCalls += 1;
      return calibration();
    },
    clock: () => clock.now(),
    sleeper: (s) => clock.sleep(s),
    generatedAt: '2026-08-30T20:00:00Z',
  });
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.elapsedSeconds, 2.0);
  assert.equal(calibrationCalls, 0);
  assert.equal(receipt.calibrationAttemptCount, 0);
  assert.equal(receipt.throughputCalibration, null);
});

test('calibration summary is recomputed and flags dispersion', () => {
  const policy = defaultPolicy();
  const document = readiness.calibrationDocument(
    new readiness.ThroughputCalibration({
      wallMilliseconds: [150, 150, 151, 152, 180],
      cpuMilliseconds: [149, 150, 150, 151, 151],
    }),
    policy,
  );
  assert.equal(document.wallP50Milliseconds, 151);
  assert.equal(document.wallP95Milliseconds, 180);
  assert.deepEqual(document.reasons, ['dispersion']);
  assert.deepEqual(readiness.validateCalibrationDocument(document, policy), document);
});

test('calibration work and sample count cannot be weakened', () => {
  for (const policy of [
    new readiness.ReadinessPolicy({calibrationSampleCount: 4}),
    new readiness.ReadinessPolicy({calibrationBytesPerSample: 1024}),
  ]) {
    assert.throws(() => policy.validate(), readiness.ReadinessError);
  }
});

test('late interference resets the consecutive window', () => {
  const receipt = runWait([
    observation(),
    observation(),
    observation({loadAverageOneMinute: 9.0}),
    observation(),
    observation(),
    observation(),
  ]);
  assert.equal(receipt.outcome, 'ready');
  assert.deepEqual(
    receipt.samples.map((item) => item.sequence),
    [4, 5, 6],
  );
});

test('timeout is retained as blocked, not retried green', () => {
  const policy = defaultPolicy();
  const receipt = runWait(
    Array.from({length: 9}, () => observation({interferenceCpuPercent: 5.0})),
    null,
    policy,
  );
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.observedSampleCount, 9);
  assert.equal(
    receipt.samples.every((item) => item.reasons.includes('recognized-interference')),
    true,
  );
  assert.equal(
    receipt.samples.every((item) => {
      assert.deepEqual(item.interferenceContributors, [{class: 'swift-compiler', cpuPercent: 5.0}]);
      return true;
    }),
    true,
  );
  assert.throws(
    () =>
      readiness.validateReceipt(receipt, {
        policy,
        expectedCommit: COMMIT,
        expectedBinarySha256: BINARY,
      }),
    /did not become ready/,
  );
});

test('every host dimension is part of the predicate', () => {
  const policy = defaultPolicy();
  const cases = {
    'total-cpu': observation({totalCpuPercent: 351.0}),
    'load-average': observation({loadAverageOneMinute: 7.1}),
    'recognized-interference': observation({interferenceCpuPercent: 2.1}),
    'portavoz-app-active': observation({activePortavozAppCount: 1}),
    'power-source': observation({powerSource: 'battery'}),
    'power-mode': observation({powerMode: 'low-power'}),
    'thermal-state': observation({thermalState: 'pressured'}),
  };
  for (const [reason, sample] of Object.entries(cases)) {
    assert.ok(readiness.reasonsFor(sample, policy).includes(reason), reason);
  }
});

test('process parser is content-free and counts interference', () => {
  const [total, interference, contributors, activePortavozApps] = readiness.parseProcessCpu(
    ' 35.0 /Applications/ChatGPT.app/codex\n'
    + ' 12.5 /usr/libexec/coresymbolicationd\n'
    + ' 50.0 /usr/bin/swift-frontend\n'
    + ' 7.0 /usr/bin/xcodebuild\n'
    + ' 30.0 /usr/local/bin/node\n'
    + ' 20.0 /Applications/Docker.app/Contents/MacOS/com.docker.backend\n'
    + ' 10.0 /opt/homebrew/bin/go\n'
    + ' 40.0 /tmp/chrome-headless-shell\n'
    + ' 10.0 /tmp/ffmpeg-mac\n'
    + ' 0.0 /Applications/Portavoz Dev.app/Contents/MacOS/portavoz-app\n'
    + ' 0.0 /tmp/portavoz-app-helper\n',
  );
  assert.equal(total, 214.5);
  assert.equal(interference, 179.5);
  assert.deepEqual(contributors, [
    ['browser-automation', 40.0],
    ['build-driver', 7.0],
    ['container-virtualization', 20.0],
    ['external-build-runtime', 10.0],
    ['javascript-runtime', 30.0],
    ['media-processing', 10.0],
    ['swift-compiler', 50.0],
    ['symbolication', 12.5],
  ]);
  assert.equal(activePortavozApps, 1);
});

test('parenthesized runtime name is classified without retaining it', () => {
  const [total, interference, contributors, activePortavozApps] =
    readiness.parseProcessCpu(' 91.0 (node)\n');
  assert.equal(total, 91.0);
  assert.equal(interference, 91.0);
  assert.deepEqual(contributors, [['javascript-runtime', 91.0]]);
  assert.equal(activePortavozApps, 0);
});

test('external runtime blocks below aggregate CPU and load limits', () => {
  const clock = new FakeClock();
  const policy = new readiness.ReadinessPolicy({maximumWaitSeconds: 1.0});
  const receipt = readiness.waitForReadiness({
    policy,
    sourceCommit: COMMIT,
    binarySha256: BINARY,
    sampler: () =>
      observation({
        totalCpuPercent: 120.0,
        loadAverageOneMinute: 2.0,
        interferenceCpuPercent: 3.0,
        interferenceContributors: [['javascript-runtime', 3.0]],
      }),
    calibrator: () => {
      assert.fail('external runtime must not calibrate');
    },
    clock: () => clock.now(),
    sleeper: (s) => clock.sleep(s),
    generatedAt: '2026-09-02T23:00:00Z',
  });
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(
    receipt.samples.every((sample) => {
      assert.deepEqual(sample.reasons, ['recognized-interference']);
      return true;
    }),
    true,
  );
  const serialized = JSON.stringify(receipt);
  assert.equal(serialized.includes('node'), false);
  assert.equal(serialized.includes('/'), false);
});

test('active app probe matches only the exact executable basename', () => {
  const runner = (command, options) => {
    assert.deepEqual(command, ['/bin/ps', '-A', '-o', 'comm=']);
    assert.equal(options.timeout, 5);
    return {
      returncode: 0,
      stdout:
        '/Applications/Portavoz.app/Contents/MacOS/portavoz-app\n'
        + '/tmp/portavoz-app-helper\n'
        + '/usr/bin/python3\n',
      stderr: '',
    };
  };
  assert.equal(readiness.probeActivePortavozAppCount({commandRunner: runner}), 1);
});

test('active app probe fails closed when inventory is unavailable', () => {
  const runner = () => ({returncode: 1, stdout: '', stderr: 'denied'});
  assert.throws(
    () => readiness.probeActivePortavozAppCount({commandRunner: runner}),
    /process executable probe unavailable/,
  );
});

test('zero-CPU Portavoz app blocks without starting calibration', () => {
  const clock = new FakeClock();
  const policy = new readiness.ReadinessPolicy({maximumWaitSeconds: 1.0});
  const receipt = readiness.waitForReadiness({
    policy,
    sourceCommit: COMMIT,
    binarySha256: BINARY,
    sampler: () => observation({activePortavozAppCount: 1}),
    calibrator: () => {
      assert.fail('active app must not calibrate');
    },
    clock: () => clock.now(),
    sleeper: (s) => clock.sleep(s),
    generatedAt: '2026-09-02T20:00:00Z',
  });
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.calibrationAttemptCount, 0);
  assert.equal(
    receipt.samples.every((sample) => {
      assert.equal(sample.activePortavozAppCount, 1);
      assert.deepEqual(sample.reasons, ['portavoz-app-active']);
      return true;
    }),
    true,
  );
});

test('host parsers accept current nominal macOS shapes', () => {
  assert.equal(readiness.parseLoadAverage('{ 3.87 4.48 4.89 }\n'), 3.87);
  assert.equal(readiness.parsePowerSource("Now drawing from 'AC Power'\n"), 'ac');
  assert.equal(
    readiness.parsePowerMode('Battery Power:\n powermode 1\nAC Power:\n powermode 0\n', 'ac'),
    'automatic',
  );
  assert.equal(readiness.parseThermalState('nominal\n'), 'nominal');
  for (const state of ['fair', 'serious', 'critical']) {
    assert.equal(readiness.parseThermalState(state), 'pressured');
  }
});

test('thermal parser rejects legacy and ambiguous signals', () => {
  for (const value of [
    'Note: No thermal warning level has been recorded\n',
    'CPU_Speed_Limit = 100\n',
    '',
    'unknown',
    'nominal\nfair',
    'Nominal',
    '{"thermalState": "nominal"}',
  ]) {
    assert.throws(() => readiness.parseThermalState(value), readiness.ReadinessError);
  }
});

test('thermal probe build is bounded and executable', () => {
  const calls = [];
  const compileProbe = (command, options) => {
    calls.push([command, options]);
    const output = command[command.length - 1];
    writeFileSync(output, 'fixture', 'utf8');
    chmodSync(output, 0o700);
    return {returncode: 0, stdout: '', stderr: ''};
  };
  const dir = mkdtempSync(join(tmpdir(), 'thermal-probe-build-'));
  try {
    const binary = readiness.buildThermalProbe(dir, {commandRunner: compileProbe});
    assert.equal(dirname(binary), dir);
    assert.equal(calls.length, 1);
    const [command, options] = calls[0];
    assert.deepEqual(command.slice(0, 5), [
      'xcrun',
      'swiftc',
      '-swift-version',
      '6',
      '-warnings-as-errors',
    ]);
    assert.ok(command.includes(readiness.THERMAL_PROBE_SOURCE));
    assert.equal(options.timeout, 60.0);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('thermal probe build failure never becomes nominal', () => {
  for (const mode of ['failed', 'missing', 'not-executable', 'symlink', 'timeout']) {
    const dir = mkdtempSync(join(tmpdir(), `thermal-probe-${mode}-`));
    try {
      const compileProbe = (command) => {
        if (mode === 'timeout') {
          const error = new Error('timed out');
          error.code = 'ETIMEDOUT';
          throw error;
        }
        const output = command[command.length - 1];
        if (mode === 'not-executable') {
          writeFileSync(output, 'fixture', 'utf8');
          chmodSync(output, 0o600);
        }
        if (mode === 'symlink') {
          const target = join(dirname(output), 'target');
          writeFileSync(target, 'fixture', 'utf8');
          chmodSync(target, 0o700);
          symlinkSync(target, output);
        }
        return {returncode: mode === 'failed' ? 1 : 0, stdout: '', stderr: ''};
      };
      assert.throws(
        () => readiness.buildThermalProbe(dir, {commandRunner: compileProbe}),
        /build unavailable/,
      );
    } finally {
      rmSync(dir, {recursive: true, force: true});
    }
  }
});

test('SystemProbe samples native thermal signal without recompiling', () => {
  const binary = '/fixture/thermal-probe';
  const calls = [];
  const outputs = new Map([
    [JSON.stringify(['/usr/sbin/sysctl', '-n', 'hw.logicalcpu']), '14\n'],
    [JSON.stringify(['/bin/ps', '-A', '-o', 'pcpu=,comm=']), '0.0 /usr/bin/idle\n'],
    [JSON.stringify(['/usr/sbin/sysctl', '-n', 'vm.loadavg']), '{ 1.0 1.0 1.0 }\n'],
    [JSON.stringify(['/usr/bin/pmset', '-g', 'batt']), "Now drawing from 'AC Power'\n"],
    [JSON.stringify(['/usr/bin/pmset', '-g', 'custom']), 'AC Power:\n powermode 0\n'],
    [JSON.stringify([binary]), 'fair\n'],
  ]);
  const run = (command, options) => {
    calls.push(command);
    assert.equal(options.timeout, 5);
    return {returncode: 0, stdout: outputs.get(JSON.stringify(command)), stderr: ''};
  };
  const probe = new readiness.SystemProbe({thermalProbe: binary, commandRunner: run});
  for (let i = 0; i < 3; i += 1) {
    assert.equal(probe.sample().thermalState, 'pressured');
  }
  assert.equal(calls.filter((c) => c.length === 1 && c[0] === binary).length, 3);
  assert.equal(
    calls.some((c) => JSON.stringify(c) === JSON.stringify(['/usr/bin/pmset', '-g', 'therm'])),
    false,
  );
  assert.equal(calls.some((c) => c.includes('swiftc')), false);
});

test('native thermal source fails closed for future states', () => {
  const source = readFileSync(readiness.THERMAL_PROBE_SOURCE, 'utf8');
  assert.ok(source.includes('ProcessInfo.processInfo.thermalState'));
  assert.ok(source.includes('@unknown default: print("unknown")'));
  for (const state of ['nominal', 'fair', 'serious', 'critical']) {
    assert.ok(source.includes(`case .${state}: print("${state}")`));
  }
});

test('receipt rejects tampered identity, policy, and reasons', () => {
  const policy = defaultPolicy();
  const receipt = runWait([observation(), observation(), observation()], null, policy);
  const cases = [];

  const wrongCommit = structuredClone(receipt);
  wrongCommit.sourceCommit = 'c'.repeat(40);
  cases.push([wrongCommit, /source commit changed/]);

  const wrongBinary = structuredClone(receipt);
  wrongBinary.binarySHA256 = 'd'.repeat(64);
  cases.push([wrongBinary, /binary SHA-256 changed/]);

  const wrongPolicy = structuredClone(receipt);
  wrongPolicy.policy.maximumWaitSeconds = 5.0;
  cases.push([wrongPolicy, /policy drifted/]);

  const wrongReasons = structuredClone(receipt);
  wrongReasons.samples[0].reasons = ['total-cpu'];
  cases.push([wrongReasons, /reasons do not match/]);

  const unreportedApp = structuredClone(receipt);
  unreportedApp.samples[0].activePortavozAppCount = 1;
  cases.push([unreportedApp, /reasons do not match/]);

  const invalidAppCount = structuredClone(receipt);
  invalidAppCount.samples[0].activePortavozAppCount = true;
  cases.push([invalidAppCount, /must be an integer/]);

  const unknownContributor = structuredClone(receipt);
  unknownContributor.samples[0].interferenceContributors = [
    {class: 'private-process-name', cpuPercent: 1.0},
  ];
  cases.push([unknownContributor, /interference class is invalid/]);

  const mismatchedContribution = structuredClone(receipt);
  mismatchedContribution.samples[0].interferenceContributors = [
    {class: 'swift-compiler', cpuPercent: 1.0},
  ];
  cases.push([mismatchedContribution, /contributions do not sum/]);

  const inconsistentCalibration = structuredClone(receipt);
  inconsistentCalibration.throughputCalibration.wallP95Milliseconds = 1.0;
  cases.push([inconsistentCalibration, /summary is inconsistent/]);

  const deadlineOverrun = structuredClone(receipt);
  deadlineOverrun.elapsedSeconds = policy.maximumWaitSeconds + 0.1;
  cases.push([deadlineOverrun, /exceeded the admission deadline/]);

  for (const [document, pattern] of cases) {
    assert.throws(
      () =>
        readiness.validateReceipt(document, {
          policy,
          expectedCommit: COMMIT,
          expectedBinarySha256: BINARY,
        }),
      pattern,
    );
  }
});

test('private writer refuses to overwrite evidence', () => {
  const dir = mkdtempSync(join(tmpdir(), 'readiness-write-'));
  try {
    const filePath = join(dir, 'readiness.json');
    readiness.writePrivateJson(filePath, {schemaVersion: 1});
    assert.deepEqual(JSON.parse(readFileSync(filePath, 'utf8')), {schemaVersion: 1});
    assert.equal(statSync(filePath).mode & 0o777, 0o600);
    assert.throws(
      () => readiness.writePrivateJson(filePath, {schemaVersion: 1}),
      /already exists/,
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
