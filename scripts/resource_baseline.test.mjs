import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';
import * as baseline from './resource_baseline.mjs';
import {loadPlist} from './ui_host.mjs';

const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const VERSION = '0.9.0';
const BUILD = '202607280002';
const COMMIT = 'a'.repeat(40);
const PROFILE_MEMORY = {
  'memory-8gb': 8 * 1024 ** 3,
  'memory-16gb': 16 * 1024 ** 3,
  reference: 36 * 1024 ** 3,
};

function withTempDir(callback) {
  const dir = mkdtempSync(join(tmpdir(), 'resource-baseline-test-'));
  try {
    return callback(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function requiredScenarios() {
  const contract = JSON.parse(readFileSync(baseline.DEFAULT_CONTRACT, 'utf8'));
  return contract.scenarios.map((scenario) => [scenario.id, scenario.requiredWorkloads]);
}

function sample(run, required) {
  const workloadSummaries = required.map((descriptor) => ({
    ...descriptor,
    outcome: 'completed',
    count: 2,
    durationMilliseconds: {
      p50: 10.0,
      p95: 20.0,
      maximum: 25.0,
    },
  }));
  return {
    run,
    wallDurationMilliseconds: 1000.0 + run * 10,
    cpuTimeMilliseconds: 500.0 + run,
    peakPhysicalFootprintBytes: 512 * 1024 ** 2 + run,
    energyNanojoules: 1_000_000 + run,
    diskReadBytes: 2_000 + run,
    diskWrittenBytes: 3_000 + run,
    minimumAvailableDiskBytes: 40 * 1024 ** 3 - run,
    maximumThermalState: 'nominal',
    powerSource: 'ac',
    lowPowerModeEnabled: false,
    workloads: workloadSummaries,
  };
}

function askPipelineSample(run) {
  const trace = {
    schemaVersion: 2,
    run,
    operation: 'answer',
    outcome: 'completed',
    total: {
      wallDurationMilliseconds: 1000.0 + run * 10,
      cpuTimeMilliseconds: 500.0 + run * 5,
    },
    firstEvidence: {
      wallDurationMilliseconds: 600.0 + run * 5,
      cpuTimeMilliseconds: 300.0 + run * 3,
    },
    firstToken: {
      wallDurationMilliseconds: 950.0 + run * 8,
      cpuTimeMilliseconds: 475.0 + run * 4,
    },
    stages: [...baseline.ASK_PIPELINE_STAGES].sort().map((stage) => ({
      stage,
      outcome: 'completed',
      wallDurationMilliseconds: 100.0 + run,
      cpuTimeMilliseconds: 50.0 + run,
    })),
    corpus: {
      generation: 'ask-resource-v2',
      checksum: 'c'.repeat(64),
      fixtureSegmentCount: 10,
      pendingAtSeed: 10,
      pendingBefore: 0,
      pendingAfter: 0,
      readyBefore: true,
      readyAfter: true,
      warmup: 'preindexed',
    },
    citations: {
      count: 3,
      digest: 'd'.repeat(64),
      valid: true,
    },
  };
  return {
    schemaVersion: 3,
    preparation: structuredClone(trace),
    measurement: trace,
  };
}

function makeScenario(identifier, required) {
  return {
    id: identifier,
    state: 'pass',
    samples: [1, 2, 3].map((run) => sample(run, required)),
  };
}

function writeReceipt(root, profile, suffix = null) {
  const filePath = join(root, `${profile}${suffix ? `-${suffix}` : ''}.json`);
  const payload = {
    schemaVersion: 4,
    kind: 'resource-baseline',
    collectedAt: '2026-07-28T18:00:00Z',
    build: {
      version: VERSION,
      build: BUILD,
      commit: COMMIT,
      configuration: 'release',
    },
    host: {
      profile,
      osVersion: '26.0',
      osBuild: '25A5316i',
      architecture: 'arm64',
      physicalMemoryBytes: PROFILE_MEMORY[profile],
      hardwareModel: 'Mac16,5',
    },
    toolchain: {
      xcodeVersion: '26.0',
      xcodeBuild: '17A123',
      swiftVersion: '6.2',
    },
    recordingInput: {
      generation: 'public-synthetic-dual-channel-v2',
      sampleRate: 16_000,
      chunkFrames: 1_600,
    },
    preparations: [
      {
        id: 'refine-runtime',
        generation: 'refine-runtime-preparation-v2',
        state: 'completed',
      },
      {
        id: 'summary-runtime',
        generation: 'summary-runtime-preparation-v1',
        state: 'completed',
      },
    ],
    scenarios: requiredScenarios().map(([identifier, required]) => makeScenario(identifier, required)),
    askPipeline: {
      state: 'pass',
      samples: [1, 2, 3].map((run) => askPipelineSample(run)),
    },
  };
  writeFileSync(filePath, JSON.stringify(payload), 'utf8');
  return filePath;
}

function writePreparationMarker(root) {
  const summary = join(root, 'summary-marker');
  writeFileSync(summary, baseline.REQUIRED_PREPARATIONS['summary-runtime'].marker, 'utf8');
  chmodSync(summary, 0o600);
  const refinePath = join(root, 'refine-runtime-prepared');
  writeFileSync(refinePath, baseline.REQUIRED_PREPARATIONS['refine-runtime'].marker, 'utf8');
  chmodSync(refinePath, 0o600);
  return refinePath;
}

function evaluateArgs(receipts, output) {
  const args = [
    'evaluate',
    '--version',
    VERSION,
    '--build',
    BUILD,
    '--commit',
    COMMIT,
    '--output',
    output,
  ];
  for (const receipt of receipts) {
    args.push('--receipt', receipt);
  }
  return args;
}

function readScorecard(output) {
  return JSON.parse(readFileSync(join(output, 'resource-baseline.json'), 'utf8'));
}

function machineMetadata(profile) {
  return [
    {
      profile,
      osVersion: '26.0',
      osBuild: '25A5316i',
      architecture: 'arm64',
      physicalMemoryBytes: PROFILE_MEMORY[profile],
      hardwareModel: 'Mac16,5',
    },
    {
      xcodeVersion: '26.0',
      xcodeBuild: '17A123',
      swiftVersion: '6.2',
    },
  ];
}

function loadPlistJson(filePath) {
  return loadPlist(readFileSync(filePath));
}

test('complete matrix passes and uses nearest-rank aggregates', () => {
  withTempDir((root) => {
    const receipts = Object.keys(PROFILE_MEMORY).map((profile) => writeReceipt(root, profile));
    const output = join(root, 'scorecard');

    const result = baseline.mainFromArgs(evaluateArgs(receipts, output));

    assert.equal(result, 0);
    const scorecard = readScorecard(output);
    assert.equal(scorecard.outcome, 'pass');
    assert.equal(scorecard.schemaVersion, 4);
    assert.equal(scorecard.minimumBlockingTimingDeltaMilliseconds, 100);
    assert.deepEqual(scorecard.recordingInput, {
      generation: 'public-synthetic-dual-channel-v2',
      sampleRate: 16_000,
      chunkFrames: 1_600,
    });
    assert.deepEqual(scorecard.preparations, [
      {
        id: 'refine-runtime',
        generation: 'refine-runtime-preparation-v2',
      },
      {
        id: 'summary-runtime',
        generation: 'summary-runtime-preparation-v1',
      },
    ]);
    assert.equal(scorecard.measurements.length, 27);
    const recording = scorecard.measurements.find(
      (row) => row.profile === 'memory-8gb' && row.scenario === 'recording',
    );
    assert.equal(recording.sampleCount, 3);
    assert.deepEqual(recording.metrics.wallDurationMilliseconds, {
      maximum: 1030.0,
      p50: 1020.0,
      p95: 1030.0,
    });
    const ask = scorecard.askPipelineMeasurements.find((row) => row.profile === 'memory-8gb');
    assert.equal(ask.state, 'pass');
    assert.deepEqual(ask.metrics.firstEvidence.wallDurationMilliseconds, {
      maximum: 615.0,
      p50: 610.0,
      p95: 615.0,
    });
    assert.equal(ask.corpus.checksum, 'c'.repeat(64));
    assert.equal(statSync(join(output, 'resource-baseline.json')).mode & 0o777, 0o600);
  });
});

test('no receipts produces complete blocked matrix', () => {
  withTempDir((root) => {
    const output = join(root, 'scorecard');

    const result = baseline.mainFromArgs(evaluateArgs([], output));

    assert.equal(result, 1);
    const scorecard = readScorecard(output);
    assert.equal(scorecard.outcome, 'blocked');
    assert.equal(scorecard.measurements.length, 27);
    assert.ok(scorecard.measurements.every((row) => row.state === 'missing'));
    assert.ok(scorecard.askPipelineMeasurements.every((row) => row.state === 'missing'));
  });
});

test('pass with too few samples is incomplete not malformed', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.scenarios[0].samples = document.scenarios[0].samples.slice(0, 2);
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    const output = join(root, 'scorecard');
    const result = baseline.mainFromArgs(evaluateArgs([receipt], output));

    assert.equal(result, 1);
    const scorecard = readScorecard(output);
    const idle = scorecard.measurements.find((row) => row.profile === 'memory-8gb' && row.scenario === 'idle');
    assert.equal(idle.state, 'incomplete');
    assert.equal(idle.sampleCount, 2);
  });
});

test('inconsistent timing samples are unstable', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.scenarios[0].samples[2].wallDurationMilliseconds = 10_000;
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    const output = join(root, 'scorecard');
    const result = baseline.mainFromArgs(evaluateArgs([receipt], output));

    assert.equal(result, 1);
    const idle = readScorecard(output).measurements.find(
      (row) => row.profile === 'memory-8gb' && row.scenario === 'idle',
    );
    assert.equal(idle.state, 'unstable');
  });
});

test('dual timing stability ignores noise but blocks regressions', () => {
  const metrics = (wallP50, wallP95, cpuP50, cpuP95) => ({
    wallDurationMilliseconds: {p50: wallP50, p95: wallP95},
    cpuTimeMilliseconds: {p50: cpuP50, p95: cpuP95},
  });

  // Candidate Stop evidence: CPU ratio 1.282589, 47.0938 ms delta below blocking floor.
  assert.equal(
    baseline.timingIsStable(
      metrics(126.939333, 128.05175, 166.65133333333335, 213.74516666666665),
      1.25,
      100,
    ),
    true,
  );
  // Ask fusion timer noise: large ratio over 0.021791 ms delta.
  assert.equal(
    baseline.timingIsStable(metrics(0.068667, 0.090458, 0.06870833333333333, 0.0905), 1.25, 100),
    true,
  );
  // First-use Refine regression exceeds both ratio and blocking floor.
  assert.equal(
    baseline.timingIsStable(
      metrics(4_751.910334, 137_808.281667, 2_780.8050416666665, 46_452.165791666666),
      1.25,
      100,
    ),
    false,
  );
  // Blocking floor is inclusive when relative ratio also exceeds 1.25.
  assert.equal(baseline.timingIsStable(metrics(300, 400, 300, 400), 1.25, 100), false);
  assert.equal(baseline.timingIsStable(metrics(0, 99.999, 0, 99.999), 1.25, 100), true);
  assert.equal(baseline.timingIsStable(metrics(0, 100, 0, 100), 1.25, 100), false);
});

test('failed and not-observed scenarios remain blocking', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.scenarios[0].state = 'fail';
    document.scenarios[1].state = 'not-observed';
    document.scenarios[1].samples = [];
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    const output = join(root, 'scorecard');
    const result = baseline.mainFromArgs(evaluateArgs([receipt], output));

    assert.equal(result, 1);
    const states = Object.fromEntries(
      readScorecard(output)
        .measurements.filter((row) => row.profile === 'memory-8gb')
        .map((row) => [row.scenario, row.state]),
    );
    assert.equal(states.idle, 'fail');
    assert.equal(states.recording, 'not-observed');
  });
});

test('duplicate profile receipts are rejected', () => {
  withTempDir((root) => {
    const first = writeReceipt(root, 'memory-8gb', 'first');
    const second = writeReceipt(root, 'memory-8gb', 'second');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([first, second], join(root, 'scorecard')))),
      (error) => error instanceof baseline.ResourceBaselineError && /repeats profile: memory-8gb/.test(error.message),
    );
  });
});

test('build mismatch is rejected', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.build.commit = 'b'.repeat(40);
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) => error instanceof baseline.ResourceBaselineError && /does not match requested build/.test(error.message),
    );
  });
});

test('memory profile mismatch is rejected', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.host.physicalMemoryBytes = 16 * 1024 ** 3;
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) =>
        error instanceof baseline.ResourceBaselineError && /does not match profile memory-8gb/.test(error.message),
    );
  });
});

test('content-bearing addition is rejected', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.meetingTitle = 'private';
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) => error instanceof baseline.ResourceBaselineError && /forbidden keys: meetingTitle/.test(error.message),
    );
  });
});

test('nonfinite metric is rejected', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const contract = baseline.validateContract(baseline.loadJson(baseline.DEFAULT_CONTRACT, 'resource contract'));
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.scenarios[0].samples[0].wallDurationMilliseconds = Number.NaN;

    assert.throws(
      () => baseline.validateReceipt(document, contract, 'resource receipt 1'),
      (error) =>
        error instanceof baseline.ResourceBaselineError && /wallDurationMilliseconds must be finite/.test(error.message),
    );

    const rawWithNaN = readFileSync(receipt, 'utf8').replace(/"wallDurationMilliseconds":1010/, '"wallDurationMilliseconds":NaN');
    writeFileSync(receipt, rawWithNaN, 'utf8');
    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) => error instanceof baseline.ResourceBaselineError && /is not valid UTF-8 JSON/.test(error.message),
    );
  });
});

test('invalid ask citation evidence is rejected', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.askPipeline.samples[0].measurement.citations.valid = false;
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) => error instanceof baseline.ResourceBaselineError && /citations\.valid must be true/.test(error.message),
    );
  });
});

test('nondeterministic ask citations are rejected', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    for (const phase of ['preparation', 'measurement']) {
      document.askPipeline.samples[1][phase].citations.digest = 'e'.repeat(64);
    }
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) =>
        error instanceof baseline.ResourceBaselineError && /citations are nondeterministic/.test(error.message),
    );
  });
});

test('ask pipeline rejects content-bearing addition', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.askPipeline.samples[0].question = 'private';
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) => error instanceof baseline.ResourceBaselineError && /forbidden keys: question/.test(error.message),
    );
  });
});

test('ask pipeline rejects request-time corpus backfill', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    const {corpus} = document.askPipeline.samples[0].measurement;
    corpus.pendingBefore = 1;
    corpus.readyBefore = false;
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) =>
        error instanceof baseline.ResourceBaselineError
        && /setup-only indexing and query-time readiness/.test(error.message),
    );
  });
});

test('ask requires complete matching preparation', () => {
  const cases = [
    ['run', 2],
    ['outcome', 'failed'],
    ['citations', {count: 1, digest: 'e'.repeat(64), valid: true}],
  ];
  for (const [field, value] of cases) {
    const pair = askPipelineSample(1);
    pair.preparation[field] = value;
    assert.throws(() => baseline.validateAskPipelineSample(pair, 'sample'), baseline.ResourceBaselineError);
  }
  const missingPreparation = askPipelineSample(1);
  delete missingPreparation.preparation;
  assert.throws(() => baseline.validateAskPipelineSample(missingPreparation, 'sample'), baseline.ResourceBaselineError);
  assert.throws(
    () => baseline.validateAskPipelineSample(askPipelineSample(1).measurement, 'sample'),
    baseline.ResourceBaselineError,
  );
});

test('ask preparation retains first-use without replacing steady metrics', () => {
  const runs = {};
  for (const run of [1, 2, 3]) {
    const pair = askPipelineSample(run);
    pair.preparation.total.wallDurationMilliseconds = 10_000 * run;
    const [key, value] = baseline.validateAskPipelineSample(pair, 'sample');
    runs[key] = value;
  }
  let row = baseline.askPipelineRow('reference', {runs, state: 'pass'}, 3, 1.25, 100);
  assert.equal(row.state, 'pass');
  assert.equal(row.metrics.preparation.wallDurationMilliseconds.p95, 30_000);
  assert.equal(row.metrics.total.wallDurationMilliseconds.p95, 1030);
  runs[3].total.wallDurationMilliseconds = 5000;
  row = baseline.askPipelineRow('reference', {runs, state: 'pass'}, 3, 1.25, 100);
  assert.equal(row.state, 'unstable');
});

test('ask preparation rejects private content', () => {
  const pair = askPipelineSample(1);
  pair.preparation.answer = 'private content';
  assert.throws(() => baseline.validateAskPipelineSample(pair, 'sample'), baseline.ResourceBaselineError);
});

test('duplicate run is rejected', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.scenarios[0].samples[1].run = 1;
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) => error instanceof baseline.ResourceBaselineError && /repeats run: 1/.test(error.message),
    );
  });
});

test('pass sample missing required workload is rejected', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.scenarios[1].samples[0].workloads = [];
    writeFileSync(receipt, JSON.stringify(document), 'utf8');

    assert.throws(
      () => baseline.evaluateNamespace(baseline.parseArgs(evaluateArgs([receipt], join(root, 'scorecard')))),
      (error) =>
        error instanceof baseline.ResourceBaselineError
        && /missing workloads: .*recordingCritical\/audioCapture\/execute/.test(error.message),
    );
  });
});

test('contract rejects unknown workload enum', () => {
  withTempDir((root) => {
    const contract = JSON.parse(readFileSync(baseline.DEFAULT_CONTRACT, 'utf8'));
    contract.scenarios[1].requiredWorkloads[0].workloadClass = 'urgent';
    const contractPath = join(root, 'contract.json');
    writeFileSync(contractPath, JSON.stringify(contract), 'utf8');

    assert.throws(
      () => baseline.validateContract(baseline.loadJson(contractPath, 'resource contract')),
      (error) => error instanceof baseline.ResourceBaselineError && /workloadClass must be one of/.test(error.message),
    );
  });
});

test('contract cannot weaken stability rules', () => {
  withTempDir((root) => {
    const mutations = [
      ['minimumStableSamples', 1, /minimumStableSamples must be an integer >= 3/],
      ['maximumTimingP95ToP50Ratio', 2.0, /maximumTimingP95ToP50Ratio must be <= 1\.25/],
      ['minimumBlockingTimingDeltaMilliseconds', 101, /minimumBlockingTimingDeltaMilliseconds must be <= 100/],
    ];
    for (const [key, value, pattern] of mutations) {
      const contract = JSON.parse(readFileSync(baseline.DEFAULT_CONTRACT, 'utf8'));
      contract[key] = value;
      const contractPath = join(root, `${key}.json`);
      writeFileSync(contractPath, JSON.stringify(contract), 'utf8');

      assert.throws(
        () => baseline.validateContract(baseline.loadJson(contractPath, 'resource contract')),
        (error) => error instanceof baseline.ResourceBaselineError && pattern.test(error.message),
      );
    }
  });
});

test('contract requires every hardware profile', () => {
  withTempDir((root) => {
    const contract = JSON.parse(readFileSync(baseline.DEFAULT_CONTRACT, 'utf8'));
    contract.profiles = contract.profiles.slice(0, -1);
    const contractPath = join(root, 'contract.json');
    writeFileSync(contractPath, JSON.stringify(contract), 'utf8');

    assert.throws(
      () => baseline.validateContract(baseline.loadJson(contractPath, 'resource contract')),
      (error) => error instanceof baseline.ResourceBaselineError && /profiles must be exactly/.test(error.message),
    );
  });
});

test('tracked contract pins the required matrix', () => {
  const contract = baseline.validateContract(baseline.loadJson(baseline.DEFAULT_CONTRACT, 'resource contract'));
  assert.equal(contract.minimumSamples, 3);
  assert.equal(contract.minimumBlockingTimingDelta, 100);
  assert.equal(contract.maximumTimingRatio, 1.25);
  assert.deepEqual(contract.preparations, baseline.REQUIRED_PREPARATIONS);
  assert.deepEqual(contract.profiles, {
    'memory-8gb': {
      minimum: 7 * 1024 ** 3,
      maximum: 10 * 1024 ** 3,
    },
    'memory-16gb': {
      minimum: 14 * 1024 ** 3,
      maximum: 18 * 1024 ** 3,
    },
    reference: {
      minimum: 32 * 1024 ** 3,
      maximum: null,
    },
  });
  assert.deepEqual(contract.scenarios, {
    idle: [],
    recording: [
      ['recordingCritical', 'audioCapture', 'execute'],
      ['liveInteractive', 'liveTranscription', 'execute'],
    ],
    stop: [['recordingCritical', 'audioCapture', 'execute']],
    refine: [
      ['userInitiated', 'qualityTranscription', 'execute'],
      ['userInitiated', 'speakerDiarization', 'execute'],
    ],
    summary: [
      ['userInitiated', 'languageInference', 'queueWait'],
      ['userInitiated', 'languageInference', 'execute'],
    ],
    ask: [
      ['userInitiated', 'languageInference', 'queueWait'],
      ['userInitiated', 'languageInference', 'execute'],
    ],
    indexing: [['maintenance', 'searchIndex', 'execute']],
    'recording-indexing': [
      ['recordingCritical', 'audioCapture', 'execute'],
      ['liveInteractive', 'liveTranscription', 'execute'],
      ['maintenance', 'searchIndex', 'execute'],
    ],
    'recording-batch': [
      ['recordingCritical', 'audioCapture', 'execute'],
      ['liveInteractive', 'liveTranscription', 'execute'],
      ['postCapture', 'qualityTranscription', 'execute'],
    ],
  });
});

test('duplicate JSON keys are rejected', () => {
  withTempDir((root) => {
    const receipt = join(root, 'duplicate.json');
    writeFileSync(receipt, '{"schemaVersion": 1, "schemaVersion": 1}', 'utf8');

    assert.throws(
      () => baseline.loadJson(receipt, 'resource receipt'),
      (error) => error instanceof baseline.ResourceBaselineError && /duplicate key: schemaVersion/.test(error.message),
    );
  });
});

test('scorecard never contains source paths or payload fields', () => {
  withTempDir((root) => {
    const receipt = writeReceipt(root, 'memory-8gb');
    const output = join(root, 'private-scorecard');

    baseline.mainFromArgs(evaluateArgs([receipt], output));

    const rendered = readFileSync(join(output, 'resource-baseline.md'), 'utf8');
    const encoded = readFileSync(join(output, 'resource-baseline.json'), 'utf8');
    assert.ok(rendered.includes('## Ask pipeline'));
    assert.ok(rendered.includes('| Profile | Stage |'));
    assert.ok(rendered.includes('`ask-resource-v2`'));
    assert.ok(!rendered.includes(receipt));
    assert.ok(!encoded.includes(receipt));
    assert.ok(!encoded.toLowerCase().includes('meeting'));
    assert.ok(!encoded.toLowerCase().includes('transcript'));
  });
});

test('assemble builds an exact owner-only host receipt', () => {
  withTempDir((root) => {
    const scenarios = Object.fromEntries(requiredScenarios());
    const files = {};
    for (const name of [
      'idle',
      'recording',
      'refine',
      'summary',
      'ask',
      'indexing',
      'recording-indexing',
      'recording-batch',
      'stop',
    ]) {
      files[name] = join(root, `${name}-1.json`);
      writeFileSync(files[name], JSON.stringify(sample(1, scenarios[name])), 'utf8');
    }
    const askPipelineFile = join(root, 'ask-pipeline-1.json');
    writeFileSync(askPipelineFile, JSON.stringify(askPipelineSample(1)), 'utf8');
    const preparation = writePreparationMarker(root);
    const output = join(root, 'receipt.json');

    const result = baseline.mainFromArgs(
      [
        'assemble',
        '--version',
        VERSION,
        '--build',
        BUILD,
        '--commit',
        COMMIT,
        '--profile',
        'memory-8gb',
        '--preparation',
        `refine-runtime=${preparation}`,
        '--preparation',
        `summary-runtime=${join(root, 'summary-marker')}`,
        '--sample',
        `idle=${files.idle}`,
        '--sample',
        `recording=${files.recording}`,
        '--sample',
        `refine=${files.refine}`,
        '--sample',
        `summary=${files.summary}`,
        '--sample',
        `ask=${files.ask}`,
        '--ask-pipeline-sample',
        askPipelineFile,
        '--sample',
        `indexing=${files.indexing}`,
        '--sample',
        `recording-indexing=${files['recording-indexing']}`,
        '--sample',
        `recording-batch=${files['recording-batch']}`,
        '--sample',
        `stop=${files.stop}`,
        '--output',
        output,
      ],
      {detectMachineMetadata: () => machineMetadata('memory-8gb')},
    );

    assert.equal(result, 0);
    const receipt = JSON.parse(readFileSync(output, 'utf8'));
    assert.equal(receipt.kind, 'resource-baseline');
    assert.equal(receipt.schemaVersion, 4);
    assert.equal(receipt.recordingInput.generation, 'public-synthetic-dual-channel-v2');
    assert.equal(receipt.askPipeline.samples[0].measurement.run, 1);
    assert.deepEqual(receipt.preparations, [
      {
        id: 'refine-runtime',
        generation: 'refine-runtime-preparation-v2',
        state: 'completed',
      },
      {
        id: 'summary-runtime',
        generation: 'summary-runtime-preparation-v1',
        state: 'completed',
      },
    ]);
    assert.equal(receipt.host.profile, 'memory-8gb');
    assert.deepEqual(
      receipt.scenarios.map((item) => item.id),
      [
        'ask',
        'idle',
        'indexing',
        'recording',
        'recording-batch',
        'recording-indexing',
        'refine',
        'stop',
        'summary',
      ],
    );
    assert.equal(statSync(output).mode & 0o777, 0o600);
    baseline.validateReceipt(
      receipt,
      baseline.validateContract(baseline.loadJson(baseline.DEFAULT_CONTRACT, 'resource contract')),
      'assembled receipt',
    );
  });
});

test('assemble rejects duplicate scenario run', () => {
  withTempDir((root) => {
    const scenarios = Object.fromEntries(requiredScenarios());
    const first = join(root, 'recording-first.json');
    const second = join(root, 'recording-second.json');
    const recordingSample = sample(1, scenarios.recording);
    writeFileSync(first, JSON.stringify(recordingSample), 'utf8');
    writeFileSync(second, JSON.stringify(recordingSample), 'utf8');
    const preparation = writePreparationMarker(root);

    assert.throws(
      () =>
        baseline.assembleNamespace(
          baseline.parseArgs([
            'assemble',
            '--version',
            VERSION,
            '--build',
            BUILD,
            '--commit',
            COMMIT,
            '--profile',
            'memory-8gb',
            '--preparation',
            `refine-runtime=${preparation}`,
            '--preparation',
            `summary-runtime=${join(root, 'summary-marker')}`,
            '--sample',
            `recording=${first}`,
            '--sample',
            `recording=${second}`,
            '--output',
            join(root, 'receipt.json'),
          ]),
        ),
      (error) => error instanceof baseline.ResourceBaselineError && /repeat recording run: 1/.test(error.message),
    );
  });
});

test('assemble requires exact owner-only runtime preparation', () => {
  withTempDir((root) => {
    writePreparationMarker(root);
    const idle = join(root, 'idle.json');
    writeFileSync(idle, JSON.stringify(sample(1, [])), 'utf8');
    const base = [
      'assemble',
      '--preparation',
      `summary-runtime=${join(root, 'summary-marker')}`,
      '--version',
      VERSION,
      '--build',
      BUILD,
      '--commit',
      COMMIT,
      '--profile',
      'memory-8gb',
      '--sample',
      `idle=${idle}`,
      '--output',
      join(root, 'receipt.json'),
    ];
    assert.throws(
      () => baseline.assembleNamespace(baseline.parseArgs(base)),
      (error) => error instanceof baseline.ResourceBaselineError && /must cover every contracted id/.test(error.message),
    );

    const marker = join(root, 'bad-marker');
    writeFileSync(marker, 'portavoz-resource-refine-runtime-prepared-v1\n', 'utf8');
    chmodSync(marker, 0o600);
    assert.throws(
      () =>
        baseline.assembleNamespace(
          baseline.parseArgs([...base.slice(0, -2), '--preparation', `refine-runtime=${marker}`, ...base.slice(-2)]),
        ),
      (error) => error instanceof baseline.ResourceBaselineError && /marker is invalid/.test(error.message),
    );

    writeFileSync(marker, baseline.REQUIRED_PREPARATIONS['refine-runtime'].marker, 'utf8');
    chmodSync(marker, 0o644);
    assert.throws(
      () =>
        baseline.assembleNamespace(
          baseline.parseArgs([...base.slice(0, -2), '--preparation', `refine-runtime=${marker}`, ...base.slice(-2)]),
        ),
      (error) => error instanceof baseline.ResourceBaselineError && /mode 0600/.test(error.message),
    );
  });
});

test('assemble rejects sample without required workload', () => {
  withTempDir((root) => {
    const recordingSample = join(root, 'recording.json');
    writeFileSync(recordingSample, JSON.stringify(sample(1, [])), 'utf8');
    const preparation = writePreparationMarker(root);

    assert.throws(
      () =>
        baseline.assembleNamespace(
          baseline.parseArgs([
            'assemble',
            '--version',
            VERSION,
            '--build',
            BUILD,
            '--commit',
            COMMIT,
            '--profile',
            'memory-8gb',
            '--preparation',
            `refine-runtime=${preparation}`,
            '--preparation',
            `summary-runtime=${join(root, 'summary-marker')}`,
            '--sample',
            `recording=${recordingSample}`,
            '--output',
            join(root, 'receipt.json'),
          ]),
          {detectMachineMetadata: () => machineMetadata('memory-8gb')},
        ),
      (error) =>
        error instanceof baseline.ResourceBaselineError
        && /missing workloads: .*liveTranscription.*audioCapture/.test(error.message),
    );
  });
});

test('machine metadata uses native version and hardware surfaces', () => {
  const outputs = new Map([
    ['sw_vers\0-productVersion', '26.0'],
    ['sw_vers\0-buildVersion', '25A5316i'],
    ['sysctl\0-n\0hw.memsize', String(8 * 1024 ** 3)],
    ['sysctl\0-n\0hw.model', 'Mac16,5'],
    ['xcodebuild\0-version', 'Xcode 26.0\nBuild version 17A123'],
    ['swift\0--version', 'Apple Swift version 6.2 (swiftlang-6.2.0.1 clang-1700.0.1)'],
  ]);

  const contract = baseline.validateContract(baseline.loadJson(baseline.DEFAULT_CONTRACT, 'resource contract'));
  const [host, toolchain] = baseline.detectMachineMetadata('memory-8gb', contract, {
    system: 'Darwin',
    machine: 'arm64',
    commandOutput: (command) => outputs.get(command.join('\0')),
  });

  assert.equal(host.physicalMemoryBytes, 8 * 1024 ** 3);
  assert.equal(host.hardwareModel, 'Mac16,5');
  assert.equal(toolchain.xcodeVersion, '26.0');
  assert.equal(toolchain.swiftVersion, '6.2');
});

test('resource runner is release-bound isolated and builds once', () => {
  const runner = readFileSync(join(REPOSITORY, 'scripts', 'run-resource-baseline.sh'), 'utf8');
  const localEntitlements = loadPlistJson(join(REPOSITORY, 'packaging', 'portavoz-local.entitlements'));
  const benchEntitlements = loadPlistJson(join(REPOSITORY, 'packaging', 'portavoz-resource-bench.entitlements'));

  assert.ok(runner.includes('git status --porcelain --untracked-files=all'));
  assert.ok(runner.includes('scripts/make-app.sh --release'));
  assert.ok(runner.includes('app.portavoz.mac.resource-bench'));
  assert.deepEqual(benchEntitlements, {
    ...localEntitlements,
    'com.apple.security.cs.disable-library-validation': true,
  });
  assert.equal(
    Object.prototype.hasOwnProperty.call(localEntitlements, 'com.apple.security.cs.disable-library-validation'),
    false,
  );
  assert.ok(runner.includes('if [[ "$SIGN_ID" == "-" ]]; then'));
  assert.ok(runner.includes('packaging/portavoz-resource-bench.entitlements'));
  assert.ok(runner.includes('Developer-ID resource evidence must retain library validation'));
  assert.ok(runner.includes('python3 - "$SIGNED_ENTITLEMENTS"'));
  assert.ok(runner.includes('entitlements = plistlib.load(handle)'));
  assert.ok(runner.includes('if key not in entitlements:'));
  assert.ok(runner.includes('print("absent")'));
  assert.ok(runner.includes('entitlements[key] is True'));
  assert.ok(runner.includes('entitlements[key] is False'));
  assert.ok(runner.includes('could not inspect the signed library-validation entitlement'));
  assert.ok(!runner.includes('plutil -extract com.apple.security.cs.disable-library-validation'));
  assert.ok(runner.includes('--bench-resource-launch-probe'));
  assert.ok(runner.includes('portavoz-resource-benchmark-ready-v1'));
  assert.ok(runner.includes('stat -f %Lp "$launch_probe"'));
  assert.ok(runner.includes('--bench-resource-prepare-refine'));
  assert.ok(runner.includes('portavoz-resource-refine-runtime-prepared-v2'));
  assert.ok(runner.includes('--preparation "refine-runtime=$refine_runtime_marker"'));
  assert.ok(
    runner.indexOf('Collecting recording plus batch resource sample')
      < runner.indexOf('Preparing Refine runtime before repeated measurement'),
  );
  assert.ok(
    runner.indexOf('Preparing Refine runtime before repeated measurement')
      < runner.indexOf('Collecting Refine resource sample'),
  );
  assert.ok(runner.includes('--bench-resource-preparation-audio "$fixture_audio"'));
  assert.ok(runner.includes('--preparation "summary-runtime=$summary_runtime_marker"'));
  assert.ok(runner.includes('summary_preparation="$COLLECTION/summary-preparation"'));
  assert.ok(
    runner.indexOf('Collecting Refine resource sample')
      < runner.indexOf('Preparing Summary inference before repeated measurement'),
  );
  assert.ok(
    runner.indexOf('Preparing Summary inference before repeated measurement')
      < runner.indexOf('Collecting Summary resource sample'),
  );

  const loopMarker = 'for ((run = 1; run <= RUNS; run++)); do';
  const scenarioLoops = runner.split(loopMarker).slice(1);
  const expectedGroupedSamples = [
    ['Collecting idle/recording/Stop resource sample', ['idle=$idle_sample', 'recording=$recording_sample', 'stop=$stop_sample']],
    ['Collecting recording plus indexing resource sample', ['recording-indexing=$recording_indexing_sample']],
    ['Collecting recording plus batch resource sample', ['recording-batch=$recording_batch_sample']],
    ['Collecting Refine resource sample', ['refine=$refine_sample']],
    ['Collecting Summary resource sample', ['summary=$summary_sample']],
    ['Collecting Ask resource sample', ['ask=$ask_sample', '--ask-pipeline-sample']],
    ['Collecting semantic indexing resource sample', ['indexing=$indexing_sample']],
  ];
  assert.equal(scenarioLoops.length, expectedGroupedSamples.length);
  for (let index = 0; index < scenarioLoops.length; index += 1) {
    const [message, expectedSamples] = expectedGroupedSamples[index];
    const body = scenarioLoops[index].split('\ndone')[0];
    assert.ok(body.includes(message));
    assert.ok(body.includes('export PORTAVOZ_AUDIO_ROOT='));
    for (const expectedSample of expectedSamples) {
      assert.ok(body.includes(expectedSample));
    }
  }

  assert.ok(runner.includes('-use-temp-store'));
  assert.ok(runner.includes('--bench-resource-output'));
  assert.ok(runner.includes('--bench-resource-run'));
  assert.ok(runner.includes('--bench-resource-idle-duration'));
  assert.ok(runner.includes('--bench-resource-refine'));
  assert.ok(runner.includes('--bench-resource-summary'));
  assert.ok(runner.includes('--bench-resource-ask'));
  assert.ok(runner.includes('--bench-resource-indexing'));
  assert.ok(runner.includes('--bench-resource-recording-indexing'));
  assert.ok(runner.includes('--bench-resource-recording-batch'));
  assert.equal(runner.split('--bench-resource-synthetic-capture').length - 1, 3);
  assert.ok(runner.includes('PROCESS_TIMEOUT=1800'));
  assert.ok(runner.includes('--bench-resource-process-timeout'));
  assert.ok(runner.includes('MAX_BENCHMARK_PHASE_TIMEOUT'));
  assert.ok(runner.includes('PROCESS_TIMEOUT >= MAX_BENCHMARK_PHASE_TIMEOUT + 420'));
  assert.ok(runner.includes('guard_timeout=$((PROCESS_TIMEOUT + 30))'));
  assert.ok(runner.includes('ACTIVE_LAUNCH_PID="$launch_pid"'));
  assert.ok(runner.includes('ACTIVE_GUARD_PID="$guard_pid"'));
  assert.ok(runner.includes('terminate_benchmark_processes'));
  assert.ok(runner.includes('"$ROOT/scripts/benchmark_watchdog.mjs"'));
  assert.ok(runner.includes('--pid "$launch_pid" --timeout "$guard_timeout"'));
  assert.ok(runner.includes('if [[ -f "$timed_out_marker" ]]; then'));
  assert.ok(runner.includes('launch_status=124'));
  assert.ok(runner.includes('if (( launch_status != 0 )); then'));
  assert.ok(runner.includes('pgrep -f -- "$APP/Contents/MacOS/portavoz-app"'));
  assert.ok(runner.includes('--bench-resource-timeout'));
  assert.ok(runner.includes('idle_sample="$fragments/idle-$run.json"'));
  assert.ok(runner.includes('sample_arguments+=(--sample "idle=$idle_sample")'));
  assert.ok(runner.includes('refine_sample="$fragments/refine-$run.json"'));
  assert.ok(runner.includes('sample_arguments+=(--sample "refine=$refine_sample")'));
  assert.ok(runner.includes('summary_sample="$fragments/summary-$run.json"'));
  assert.ok(runner.includes('sample_arguments+=(--sample "summary=$summary_sample")'));
  assert.ok(runner.includes('ask_sample="$fragments/ask-$run.json"'));
  assert.ok(runner.includes('ask_pipeline_sample="$fragments/ask-pipeline-$run.json"'));
  assert.ok(runner.includes('sample_arguments+=(--sample "ask=$ask_sample")'));
  assert.ok(runner.includes('--ask-pipeline-sample "$ask_pipeline_sample"'));
  assert.ok(runner.includes('indexing_sample="$fragments/indexing-$run.json"'));
  assert.ok(runner.includes('sample_arguments+=(--sample "indexing=$indexing_sample")'));
  assert.ok(runner.includes('recording_indexing_sample="$fragments/recording-indexing-$run.json"'));
  assert.ok(runner.includes('"recording-indexing=$recording_indexing_sample"'));
  assert.ok(runner.includes('recording_batch_sample="$fragments/recording-batch-$run.json"'));
  assert.ok(runner.includes('"recording-batch=$recording_batch_sample"'));
  assert.ok(runner.includes('say -v Samantha -r 170'));
  assert.ok(runner.includes('fixture_audio_bytes'));
  assert.ok(runner.includes('(( fixture_audio_bytes > 0 ))'));
  assert.ok(!runner.includes('$RUNS…'));
  assert.equal(runner.split('${RUNS}…').length - 1, 7);
  assert.ok(runner.includes('RUNS=3'));
  assert.ok(runner.includes('(( RUNS >= 3 ))'));
  assert.ok(runner.includes('MODEL_TIMEOUT=900'));
  assert.ok(runner.includes('(( MODEL_TIMEOUT >= 60 ))'));
  assert.ok(runner.includes('(( MODEL_TIMEOUT <= 3600 ))'));
  assert.ok(runner.includes('if [[ "$OUTPUT" != /* ]]; then'));
  assert.ok(runner.includes('OUTPUT="$ROOT/$OUTPUT"'));
  // One launch preflight, Refine and Summary preparations, and one
  // measured app invocation declaration per grouped scenario family.
  assert.equal(runner.split('run_benchmark_app').length - 1, 11);
  assert.ok(!runner.includes('open -W -n "$APP/Contents/MacOS/portavoz-app"'));
  assert.ok(runner.includes('resource_baseline.mjs assemble'));
  assert.ok(!runner.includes('/Applications/Portavoz.app'));
  assert.ok(
    runner.indexOf('scripts/make-app.sh --release') < runner.indexOf('for ((run = 1; run <= RUNS; run++))'),
  );
});

test('failed collection preserves only incomplete content-free evidence', () => {
  const runner = readFileSync(join(REPOSITORY, 'scripts', 'run-resource-baseline.sh'), 'utf8');
  const cleanup = runner.slice(runner.indexOf('cleanup() {'), runner.indexOf('\ntrap cleanup EXIT'));
  const traps = runner.slice(runner.indexOf('trap cleanup EXIT'), runner.indexOf('\n\nPORTAVOZ_SIGN_IDENTITY'));
  const cases = [
    [0, ''],
    [64, ''],
    [130, ''],
    [129, 'HUP'],
    [130, 'INT'],
    [143, 'TERM'],
  ];
  for (const [exitStatus, signal] of cases) {
    withTempDir((root) => {
      const collection = join(root, 'evidence.partial.fixture');
      const fragments = join(collection, 'fragments');
      mkdirSync(fragments, {recursive: true, mode: 0o700});
      chmodSync(collection, 0o700);
      const sampleFile = join(fragments, 'idle-1.json');
      writeFileSync(sampleFile, '{"run":1}\n', 'utf8');
      chmodSync(sampleFile, 0o600);
      const scratch = join(root, 'scratch');
      mkdirSync(scratch);
      writeFileSync(join(scratch, 'raw-fixture.txt'), 'never retain raw fixtures', 'utf8');
      const script = [
        'set -euo pipefail',
        cleanup,
        traps,
        'if [[ -n "$TEST_SIGNAL" ]]; then kill -s "$TEST_SIGNAL" "$$"; exit 77; fi',
        'exit "$TEST_EXIT_STATUS"',
      ].join('\n');
      const result = spawnSync('bash', ['-c', script], {
        env: {
          ...process.env,
          COLLECTION: collection,
          RUN_ROOT: scratch,
          ACTIVE_GUARD_PID: '',
          ACTIVE_LAUNCH_PID: '',
          PORTAVOZ_KEEP_RESOURCE_BENCH: '0',
          TEST_EXIT_STATUS: String(exitStatus),
          TEST_SIGNAL: signal,
        },
        encoding: 'utf8',
      });
      assert.equal(result.status, exitStatus);
      assert.equal(existsSync(scratch), false);
      assert.equal(existsSync(collection), exitStatus !== 0);
      assert.equal(existsSync(join(root, 'evidence')), false);
      if (exitStatus !== 0) {
        assert.ok(result.stderr.includes('not qualification'));
        assert.equal(readFileSync(sampleFile, 'utf8'), '{"run":1}\n');
        assert.equal(statSync(collection).mode & 0o777, 0o700);
        assert.equal(statSync(sampleFile).mode & 0o777, 0o600);
      }
    });
  }
});

test('recording runner delegates to canonical resource runner', () => {
  const wrapper = readFileSync(join(REPOSITORY, 'scripts', 'run-resource-recording-baseline.sh'), 'utf8');
  assert.ok(wrapper.includes('exec "$ROOT/scripts/run-resource-baseline.sh" "$@"'));
  assert.ok(!wrapper.includes('scripts/make-app.sh'));
});

test('cli returns exit code 2 and reports ResourceBaselineError on stderr', () => {
  let captured = '';
  const status = baseline.main(['unknown-command'], {
    stderr: {
      write(chunk) {
        captured += chunk;
      },
    },
  });
  assert.equal(status, 2);
  assert.match(captured, /resource baseline error: unsupported command: unknown-command/);
});

test('strict UTF-8 decoding and timestamp UTC offsets are enforced', () => {
  withTempDir((root) => {
    const invalidUtf8 = join(root, 'invalid.json');
    writeFileSync(invalidUtf8, Buffer.from([0x7b, 0xff, 0x7d]));
    assert.throws(
      () => baseline.loadJson(invalidUtf8, 'resource receipt'),
      (error) => error instanceof baseline.ResourceBaselineError && /is not valid UTF-8 JSON/.test(error.message),
    );
  });

  assert.equal(baseline.timestamp('2026-07-28T18:00:00Z', 'collectedAt'), '2026-07-28T18:00:00Z');
  assert.equal(baseline.timestamp('2026-07-28T18:00:00.123456+00:00', 'collectedAt'), '2026-07-28T18:00:00.123456+00:00');
  assert.throws(
    () => baseline.timestamp('2026-07-28T18:00:00', 'collectedAt'),
    (error) => error instanceof baseline.ResourceBaselineError && /must include a UTC offset/.test(error.message),
  );
  assert.throws(
    () => baseline.timestamp('2026-02-30T18:00:00Z', 'collectedAt'),
    (error) => error instanceof baseline.ResourceBaselineError && /must be an ISO-8601 timestamp/.test(error.message),
  );
});

test('loadJson rejects a UTF-8 byte order mark like the Python harness', () => {
  withTempDir((root) => {
    const path = join(root, 'receipt.json');
    writeFileSync(path, '\ufeff{"schemaVersion": 4}');
    assert.throws(
      () => baseline.loadJson(path, 'resource receipt'),
      (error) => error instanceof baseline.ResourceBaselineError && /not valid UTF-8 JSON/.test(error.message),
    );
  });
});
