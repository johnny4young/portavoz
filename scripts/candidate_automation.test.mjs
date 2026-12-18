import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {basename, dirname, join} from 'node:path';
import test from 'node:test';

import * as apuntadorLeakBaseline from './apuntador_leak_baseline.mjs';
import * as candidate from './candidate_automation.mjs';
import * as perfHostReadiness from './perf_host_readiness.mjs';
import * as releaseReliability from './release_reliability.mjs';
import * as resourceBaseline from './resource_baseline.mjs';

const ROOT = candidate.ROOT;
const VERSION = '1.0.0';
const BUILD = '1000';
const COMMIT = 'a'.repeat(40);
const PERFORMANCE_BINARY_SHA256 = 'b'.repeat(64);

function withTempDir(callback) {
  const dir = mkdtempSync(join(tmpdir(), 'candidate-automation-test-'));
  try {
    return callback(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function loadFixtures() {
  const contractDocument = JSON.parse(readFileSync(candidate.DEFAULT_CONTRACT, 'utf8'));
  const contract = candidate.loadContract();
  return {contractDocument, contract};
}

function performanceGateOptions() {
  return {
    binaryPath: join(ROOT, '.build', 'release', 'portavoz-cli'),
    binarySha256: PERFORMANCE_BINARY_SHA256,
    buildWallMilliseconds: 1_000.0,
  };
}

function performanceBuild() {
  return {
    path: join(ROOT, '.build', 'release', 'portavoz-cli'),
    sha256: PERFORMANCE_BINARY_SHA256,
    wallMilliseconds: 1_000.0,
  };
}

function makeSilentStdout() {
  let output = '';
  return {
    write(chunk) {
      output += String(chunk);
    },
    get text() {
      return output;
    },
  };
}

function buildMono16kWave(framesPerTurn) {
  const dataBytes = framesPerTurn * 2;
  const buffer = Buffer.alloc(44 + dataBytes);
  buffer.write('RIFF', 0, 4, 'ascii');
  buffer.writeUInt32LE(36 + dataBytes, 4);
  buffer.write('WAVE', 8, 4, 'ascii');
  buffer.write('fmt ', 12, 4, 'ascii');
  buffer.writeUInt32LE(16, 16);
  buffer.writeUInt16LE(1, 20);
  buffer.writeUInt16LE(1, 22);
  buffer.writeUInt32LE(16_000, 24);
  buffer.writeUInt32LE(32_000, 28);
  buffer.writeUInt16LE(2, 32);
  buffer.writeUInt16LE(16, 34);
  buffer.write('data', 36, 4, 'ascii');
  buffer.writeUInt32LE(dataBytes, 40);
  for (let i = 0; i < framesPerTurn; i += 1) {
    buffer[44 + i * 2] = 0;
    buffer[44 + i * 2 + 1] = 1;
  }
  return buffer;
}

function parseWaveHeader(buffer) {
  assert.equal(buffer.toString('ascii', 0, 4), 'RIFF');
  assert.equal(buffer.toString('ascii', 8, 12), 'WAVE');
  assert.equal(buffer.toString('ascii', 12, 16), 'fmt ');
  const channels = buffer.readUInt16LE(22);
  const sampleRate = buffer.readUInt32LE(24);
  const sampleWidth = buffer.readUInt16LE(34) / 8;
  assert.equal(buffer.toString('ascii', 36, 40), 'data');
  const dataBytes = buffer.readUInt32LE(40);
  assert.equal(buffer.length, 44 + dataBytes);
  return {channels, sampleWidth, sampleRate, frameCount: dataBytes / (channels * sampleWidth)};
}

function performanceHostReadinessReceipt(contract) {
  const policy = candidate.candidatePerformanceReadinessPolicy(contract);
  const samples = Array.from({length: policy.requiredConsecutiveSamples}, (_, idx) => {
    const sequence = idx + 1;
    return {
      sequence,
      offsetSeconds: (sequence - 1) * policy.sampleIntervalSeconds,
      processorCount: 14,
      totalCPUPercent: 100.0,
      loadAverageOneMinute: 2.0,
      interferenceCPUPercent: 0.0,
      interferenceContributors: [],
      activePortavozAppCount: 0,
      powerSource: 'ac',
      powerMode: 'automatic',
      thermalState: 'nominal',
      reasons: [],
    };
  });
  return {
    schemaVersion: perfHostReadiness.SCHEMA_VERSION,
    kind: 'performance-host-readiness',
    generatedAt: '2026-08-30T18:00:00Z',
    sourceCommit: COMMIT,
    binarySHA256: PERFORMANCE_BINARY_SHA256,
    policy: policy.document(),
    outcome: 'ready',
    elapsedSeconds: (policy.requiredConsecutiveSamples - 1) * policy.sampleIntervalSeconds,
    observedSampleCount: policy.requiredConsecutiveSamples,
    samples,
    calibrationAttemptCount: 1,
    throughputCalibration: perfHostReadiness.calibrationDocument(
      new perfHostReadiness.ThroughputCalibration({
        wallMilliseconds: [160.0, 160.0, 160.0, 160.0, 160.0],
        cpuMilliseconds: [159.0, 159.0, 159.0, 159.0, 159.0],
      }),
      policy,
    ),
  };
}

function performanceLedger(contract) {
  const required = contract.performance.requiredMeasuredMetricIDs;
  const allowed = contract.performance.allowedNotMeasuredMetricIDs;
  const metrics = [
    ...required.map((identifier) => ({id: identifier, status: 'pass', measured: 1.0})),
    ...allowed.map((identifier) => ({id: identifier, status: 'not-measured'})),
  ];
  return {
    schemaVersion: 1,
    authority: 'authoritative',
    generatedAt: '2026-08-24T18:00:00Z',
    host: {architecture: 'arm64'},
    toolchain: {swift: '6.2'},
    metrics,
    summary: {
      failures: 0,
      regressionCandidates: 0,
      notMeasured: allowed.length,
      unresolved: 0,
      unstable: 0,
      dispersed: 0,
    },
  };
}

function performanceRunSideEffect(
  contract,
  candidatesByRun,
  {exitCodes = {}, identities = {}} = {},
) {
  const calls = [];
  const fn = (root, commit, label, command, options = {}) => {
    calls.push({root, commit, label, command, options});
    const runRoot = command[command.length - 1];
    const runNumber = Number.parseInt(basename(runRoot).replace(/^run-/, ''), 10);
    mkdirSync(runRoot, {recursive: true});
    const ledger = performanceLedger(contract);
    const identity = identities[runNumber] ?? {};
    if ('host' in identity) {
      ledger.host = identity.host;
    }
    if ('toolchain' in identity) {
      ledger.toolchain = identity.toolchain;
    }
    const candidateIds = candidatesByRun[runNumber] ?? [];
    for (const metric of ledger.metrics) {
      if ('measured' in metric) {
        metric.measured = Number(runNumber);
      }
      if (candidateIds.includes(metric.id)) {
        metric.status = 'regression-candidate';
      }
    }
    ledger.summary.regressionCandidates = candidateIds.length;
    writeFileSync(join(runRoot, 'ledger.json'), JSON.stringify(ledger));
    writeFileSync(join(runRoot, 'ledger.md'), '# Performance\n');
    for (const name of ['scale.json', 'semantic.json', 'spotlight.json']) {
      writeFileSync(join(runRoot, name), '{}\n');
    }
    for (const name of [
      'host-readiness.json',
      'host-readiness-semantic.json',
      'host-readiness-spotlight.json',
    ]) {
      writeFileSync(
        join(runRoot, name),
        JSON.stringify(performanceHostReadinessReceipt(contract)),
      );
    }
    return exitCodes[runNumber] ?? (candidateIds.length > 0 ? 2 : 0);
  };
  return {fn, calls};
}

function validatedResourceReceipt() {
  const makeRuns = () => {
    const runs = {};
    for (let run = 1; run <= 3; run += 1) {
      runs[run] = {
        metrics: {
          wallDurationMilliseconds: 1000.0 + run,
          cpuTimeMilliseconds: 500.0 + run,
          peakPhysicalFootprintBytes: 512 * 1024 ** 2 + run,
          energyNanojoules: 1_000_000 + run,
          diskReadBytes: 2_000 + run,
          diskWrittenBytes: 3_000 + run,
          minimumAvailableDiskBytes: 40 * 1024 ** 3 - run,
          maximumThermalState: 'nominal',
          powerSource: 'ac',
          lowPowerModeEnabled: false,
        },
        workloads: {},
      };
    }
    return runs;
  };
  const askRuns = {};
  for (let run = 1; run <= 3; run += 1) {
    const stages = {};
    for (const stage of resourceBaseline.ASK_PIPELINE_STAGES) {
      stages[stage] = {
        wallDurationMilliseconds: 100.0 + run,
        cpuTimeMilliseconds: 50.0 + run,
      };
    }
    const sample = {
      total: {
        wallDurationMilliseconds: 1000.0 + run,
        cpuTimeMilliseconds: 500.0 + run,
      },
      firstEvidence: {
        wallDurationMilliseconds: 600.0 + run,
        cpuTimeMilliseconds: 300.0 + run,
      },
      firstToken: {
        wallDurationMilliseconds: 900.0 + run,
        cpuTimeMilliseconds: 450.0 + run,
      },
      stages,
      corpus: {
        generation: 'ask-resource-v2',
        checksum: 'c'.repeat(64),
        fixtureSegmentCount: 10,
        warmup: 'preindexed',
      },
      citations: {count: 3, digest: 'd'.repeat(64)},
    };
    sample.preparation = structuredClone(sample);
    askRuns[run] = sample;
  }
  const scenarios = {};
  for (const identifier of candidate.EXPECTED_RESOURCE_SCENARIOS) {
    scenarios[identifier] = {state: 'pass', runs: makeRuns()};
  }
  return {
    build: {
      version: VERSION,
      build: BUILD,
      commit: COMMIT,
      configuration: 'release',
    },
    host: {profile: 'reference'},
    toolchain: {},
    scenarios,
    askPipeline: {state: 'pass', runs: askRuns},
  };
}

function memoryLeakReceipt(contract) {
  const leakContract = contract.memoryLeaks.contract;
  return {
    schemaVersion: apuntadorLeakBaseline.SCHEMA_VERSION,
    kind: 'apuntador-leak-baseline',
    collectedAt: '2026-08-30T18:00:00Z',
    release: {
      version: VERSION,
      build: BUILD,
      commit: COMMIT,
    },
    host: {
      platform: 'macOS',
      version: '26.5.2',
      build: '25F84',
      architecture: 'arm64',
    },
    toolchain: {
      xcode: '26.6',
      build: '17F113',
      leaksMode: 'at-exit-no-content-no-stacks',
    },
    policies: leakContract.policies,
    scenarios: leakContract.orderedScenarioIDs.map((identifier) => ({
      id: identifier,
      state: 'pass',
      iterations: leakContract.scenarios[identifier].iterations,
      leakCount: 0,
      leakedBytes: 0,
      evidenceSHA256: Object.fromEntries(
        leakContract.scenarios[identifier].evidence.map((key) => [key, 'b'.repeat(64)]),
      ),
    })),
    summary: {
      scenarioCount: 4,
      passed: 4,
      leakCount: 0,
      leakedBytes: 0,
    },
  };
}

function longCaptureReport() {
  const expectedFrames = 10_800 * 16_000;
  const channel = {
    id: 'microphone',
    expectedFrames,
    acceptedFrames: expectedFrames,
    publishedFrames: expectedFrames,
    durationSeconds: 10_800,
    byteCount: expectedFrames * 2 + 4_096,
    healthStatus: 'healthy',
  };
  const system = {...channel, id: 'system'};
  return {
    schemaVersion: 1,
    generatedAt: '2026-08-24T18:00:00Z',
    buildConfiguration: 'release',
    sourceCommit: COMMIT,
    contentSource: 'synthetic-only',
    host: {
      operatingSystem: 'macOS 26.0',
      architecture: 'arm64',
      physicalMemoryBytes: 36 * 1024 ** 3,
    },
    configuration: {
      requestedDurationSeconds: 10_800,
      sampleRate: 16_000,
      chunkFrames: 4_800,
      expectedFramesPerChannel: expectedFrames,
      logicalChunksPerChannel: 36_000,
      canonicalThreeHourRun: true,
    },
    channels: [channel, system],
    result: {
      passed: true,
      driftFrames: 0,
      captureWallDurationMilliseconds: 20_000.0,
      stopWallDurationMilliseconds: 3_000.0,
      baselineHeapBytesInUse: 100_000_000,
      peakHeapBytesInUse: 110_000_000,
      incrementalPeakHeapBytesInUse: 10_000_000,
      maximumIncrementalHeapBytesInUse: 16 * 1024 ** 2,
      endingHeapBytesInUse: 105_000_000,
    },
  };
}

function writeUiReceipts(root, contract) {
  const budget = JSON.parse(readFileSync(contract.ui.budgetPath, 'utf8'));
  const identifiers = Object.keys(budget.testBudgetsSeconds).sort();
  for (const locale of candidate.EXPECTED_UI_LOCALES) {
    const tests = identifiers.map((identifier) => ({
      identifier,
      durationSeconds: 1.0,
      result: 'Passed',
    }));
    const receipt = {
      schemaVersion: 3,
      measurementPolicy: 'xcresult-duration-with-activity-boundary-exclusions-v2',
      locale,
      selectorCount: 0,
      caseCount: tests.length,
      buildDurationSeconds: 12.0,
      testWallDurationSeconds: 120.0,
      testDurationSeconds: tests.length,
      p50Seconds: 1.0,
      p95Seconds: 1.0,
      maximumSeconds: 1.0,
      budgetStatus: 'passed',
      budgetViolations: [],
      runtimeAdjustments: [],
      tests,
    };
    writeFileSync(join(root, `${locale}-runtime.json`), JSON.stringify(receipt));
  }
}

test('tracked contract is exact and complete', () => {
  const {contractDocument, contract} = loadFixtures();
  assert.equal(contractDocument.schemaVersion, 9);
  assert.deepEqual(contract.proofs, [
    'finite-scope',
    'autonomous-validation',
    'model-gated',
    'performance-ledger',
    'resource-baseline',
    'long-capture',
    'upgrade-recovery',
    'complete-bilingual-ui',
  ]);
  assert.deepEqual(contract.modelClasses, [...candidate.EXPECTED_MODEL_CLASSES]);
  assert.equal(
    contract.modelFixture.textPath,
    join(ROOT, 'Fixtures', 'CandidateAutomation', 'public-model-lane-en-v1.txt'),
  );
  assert.equal(
    contract.modelFixture.conversationTextPath,
    join(ROOT, 'Fixtures', 'CandidateAutomation', 'public-diarization-en-es-v1.txt'),
  );
  assert.deepEqual(
    contract.modelFixture.conversationVoices,
    [...candidate.EXPECTED_CONVERSATION_VOICES],
  );
  const readiness = contractDocument.performance.hostReadiness;
  assert.equal(readiness.version, 'prebuilt-release-host-readiness-v5');
  assert.equal(readiness.sampleIntervalSeconds, 0.5);
  assert.equal(readiness.requiredConsecutiveSamples, 10);
  assert.equal(readiness.requiresNoPortavozApp, true);
  assert.deepEqual(
    readiness.recognizedInterferenceClasses,
    [...perfHostReadiness.INTERFERENCE_CLASSES],
  );
  assert.deepEqual(readiness.throughputCalibration, {
    bytesPerSample: 536_870_912,
    maximumCPUMilliseconds: 200.0,
    maximumDispersionRatio: 1.15,
    maximumWallMilliseconds: 200.0,
    sampleCount: 5,
    version: 'sha256-zero-block-512mib-v1',
  });

  const performanceRunner = readFileSync(join(ROOT, 'scripts', 'run-perf-ledger.sh'), 'utf8');
  const scaleReadiness = performanceRunner.indexOf('run_host_readiness "Scale"');
  const scaleHarness = performanceRunner.indexOf('run_stage "Library and detail scale matrix"');
  const semanticReadiness = performanceRunner.indexOf(
    '"Semantic" "$OUTPUT_DIR/host-readiness-semantic.json"',
  );
  const semanticHarness = performanceRunner.indexOf('run_stage "Semantic retrieval matrix"');
  const spotlightReadiness = performanceRunner.indexOf(
    '"Spotlight" "$OUTPUT_DIR/host-readiness-spotlight.json"',
  );
  const spotlightHarness = performanceRunner.indexOf('run_stage "Spotlight projection matrix"');
  assert.ok(scaleReadiness >= 0 && scaleReadiness < scaleHarness);
  assert.ok(scaleHarness < semanticReadiness);
  assert.ok(semanticReadiness < semanticHarness);
  assert.ok(semanticHarness < spotlightReadiness);
  assert.ok(spotlightReadiness < spotlightHarness);

  assert.deepEqual(
    contract.modelFixture.conversationTurns.map(([voice]) => voice),
    [...candidate.EXPECTED_CONVERSATION_SEQUENCE],
  );
  assert.deepEqual(
    contract.upgradeRecoveryClasses,
    [...candidate.EXPECTED_UPGRADE_RECOVERY_CLASSES],
  );
  assert.deepEqual(
    contract.resource.requiredScenarios,
    [...candidate.EXPECTED_RESOURCE_SCENARIOS],
  );
  assert.equal(contract.resource.samplesPerScenario, 3);
  assert.equal(
    contract.memoryLeaks.contractPath,
    join(ROOT, 'docs', 'evidence', 'apuntador-leak-baseline.json'),
  );
  assert.deepEqual(
    contract.memoryLeaks.scenarioIterations,
    {...apuntadorLeakBaseline.EXPECTED_ITERATIONS},
  );
  assert.deepEqual(
    contract.memoryLeaks.requiredScenarios,
    [...candidate.EXPECTED_LEAK_SCENARIOS],
  );

  const measured = new Set(contract.performance.requiredMeasuredMetricIDs);
  const unmeasured = new Set(contract.performance.allowedNotMeasuredMetricIDs);
  const thresholds = JSON.parse(readFileSync(contract.performance.thresholdContract, 'utf8'));
  const thresholdIds = new Set(thresholds.metrics.map((metric) => metric.id));
  assert.deepEqual(new Set([...measured, ...unmeasured]), thresholdIds);
  for (const id of measured) {
    assert.equal(unmeasured.has(id), false);
  }
  assert.equal(contract.performance.confirmationRuns, 3);
  assert.equal(contract.performance.binaryPolicy, 'single-exact-release-build-sha256-v1');
  assert.equal(contract.performance.hostReadiness.version, perfHostReadiness.POLICY_VERSION);
  assert.equal(contract.performance.hostReadiness.requiredConsecutiveSamples, 10);
  assert.equal(thresholds.regression.confirmationRuns, 3);
});

test('contract rejects proof order drift and extra content', () => {
  const {contractDocument} = loadFixtures();
  const drifted = structuredClone(contractDocument);
  drifted.proofs.reverse();
  assert.throws(
    () => candidate.validateContract(drifted),
    {name: 'CandidateAutomationError', message: /release-admission scope exactly/},
  );

  const contentBearing = structuredClone(contractDocument);
  contentBearing.meetingNotes = 'private';
  assert.throws(
    () => candidate.validateContract(contentBearing),
    {name: 'CandidateAutomationError', message: /forbidden keys: meetingNotes/},
  );
});

test('contract rejects incomplete performance partition and weakened host readiness', () => {
  const {contractDocument} = loadFixtures();

  const drifted = structuredClone(contractDocument);
  drifted.performance.requiredMeasuredMetricIDs.pop();
  assert.throws(
    () => candidate.validateContract(drifted),
    {name: 'CandidateAutomationError', message: /partition every threshold metric/},
  );

  const weakened = structuredClone(contractDocument);
  weakened.performance.confirmationRuns = 2;
  assert.throws(
    () => candidate.validateContract(weakened),
    {name: 'CandidateAutomationError', message: /three-run PERF-008 contract/},
  );

  const rebuilt = structuredClone(contractDocument);
  rebuilt.performance.binaryPolicy = 'build-before-each-harness';
  assert.throws(
    () => candidate.validateContract(rebuilt),
    {name: 'CandidateAutomationError', message: /one exact Release build/},
  );

  const unbounded = structuredClone(contractDocument);
  unbounded.performance.hostReadiness.maximumWaitSeconds = 901;
  assert.throws(
    () => candidate.validateContract(unbounded),
    {name: 'CandidateAutomationError', message: /maximumWaitSeconds is outside its bounds/},
  );

  const sparse = structuredClone(contractDocument);
  sparse.performance.hostReadiness.sampleIntervalSeconds = 2.0;
  sparse.performance.hostReadiness.requiredConsecutiveSamples = 3;
  assert.throws(
    () => candidate.validateContract(sparse),
    {name: 'CandidateAutomationError', message: /dense passive window/},
  );

  const admitsProductRuntime = structuredClone(contractDocument);
  admitsProductRuntime.performance.hostReadiness.requiresNoPortavozApp = false;
  assert.throws(
    () => candidate.validateContract(admitsProductRuntime),
    {name: 'CandidateAutomationError', message: /exclude Portavoz app runtimes/},
  );

  const incompleteInterference = structuredClone(contractDocument);
  incompleteInterference.performance.hostReadiness.recognizedInterferenceClasses =
    incompleteInterference.performance.hostReadiness.recognizedInterferenceClasses.filter(
      (item) => item !== 'javascript-runtime',
    );
  assert.throws(
    () => candidate.validateContract(incompleteInterference),
    {name: 'CandidateAutomationError', message: /interference classes drifted/},
  );

  const weakenedCeiling = structuredClone(contractDocument);
  weakenedCeiling.performance.hostReadiness.maximumInterferenceCPUPercent = 25.0;
  assert.throws(
    () => candidate.validateContract(weakenedCeiling),
    {name: 'CandidateAutomationError', message: /match the current policy exactly/},
  );
});

test('contract rejects weaker resource, leak, or UI scope', () => {
  const {contractDocument, contract} = loadFixtures();

  const weakResource = structuredClone(contractDocument);
  weakResource.resource.samplesPerScenario = 2;
  assert.throws(
    () => candidate.validateContract(weakResource),
    {name: 'CandidateAutomationError', message: /accepted minimum/},
  );

  assert.deepEqual(contract.ui.locales, ['en']);
  for (const [locales, message] of [
    [['en', 'es'], /UI locales must be exactly en/],
    [['es'], /UI locales must be exactly en/],
    [['es', 'en'], /UI locales must be exactly en/],
    [['en', 'en'], /contains duplicates/],
    [[], /non-empty array/],
  ]) {
    const weakUi = structuredClone(contractDocument);
    weakUi.ui.locales = locales;
    assert.throws(
      () => candidate.validateContract(weakUi),
      {name: 'CandidateAutomationError', message},
    );
  }

  const weakLeaks = structuredClone(contractDocument);
  weakLeaks.memoryLeaks.requiredScenarios.pop();
  assert.throws(
    () => candidate.validateContract(weakLeaks),
    {name: 'CandidateAutomationError', message: /leak scenarios drifted/},
  );

  const weakLeakIterations = structuredClone(contractDocument);
  weakLeakIterations.memoryLeaks.scenarioIterations.ask = 9;
  assert.throws(
    () => candidate.validateContract(weakLeakIterations),
    {name: 'CandidateAutomationError', message: /leak iterations must match/},
  );
});

test('duplicate JSON keys fail closed', () => {
  withTempDir((dir) => {
    const filePath = join(dir, 'duplicate.json');
    writeFileSync(filePath, '{"schemaVersion": 1, "schemaVersion": 1}');
    assert.throws(
      () => candidate.loadJson(filePath, 'candidate fixture'),
      {name: 'CandidateAutomationError', message: /repeats key: schemaVersion/},
    );
  });
});

test('authoritative performance ledger accepts only exact policy', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    const filePath = join(dir, 'ledger.json');
    writeFileSync(filePath, JSON.stringify(performanceLedger(contract)));
    candidate.validatePerformanceLedger(filePath, contract);
  });
});

test('performance ledger rejects non-authority and blocking metric', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    const informational = performanceLedger(contract);
    informational.authority = 'informational';
    informational.authorityReason = 'samples disagreed with themselves — the machine was busy';
    const infoPath = join(dir, 'informational.json');
    writeFileSync(infoPath, JSON.stringify(informational));
    assert.throws(
      () => candidate.validatePerformanceLedger(infoPath, contract),
      {
        name: 'CandidateAutomationError',
        message:
          /^performance ledger is not authoritative: samples disagreed with themselves — the machine was busy$/,
      },
    );

    const noReason = performanceLedger(contract);
    noReason.authority = 'informational';
    const noReasonPath = join(dir, 'informational-no-reason.json');
    writeFileSync(noReasonPath, JSON.stringify(noReason));
    assert.throws(
      () => candidate.validatePerformanceLedger(noReasonPath, contract),
      {name: 'CandidateAutomationError', message: /^performance ledger is not authoritative$/},
    );

    const contradiction = performanceLedger(contract);
    contradiction.authorityReason = 'stale';
    const contradictionPath = join(dir, 'contradiction.json');
    writeFileSync(contradictionPath, JSON.stringify(contradiction));
    assert.throws(
      () => candidate.validatePerformanceLedger(contradictionPath, contract),
      {
        name: 'CandidateAutomationError',
        message: /authoritative ledger must not carry an authorityReason/,
      },
    );

    const regression = performanceLedger(contract);
    const required = contract.performance.requiredMeasuredMetricIDs[0];
    const metric = regression.metrics.find((item) => item.id === required);
    metric.status = 'regression-candidate';
    delete metric.measured;
    regression.summary.regressionCandidates = 1;
    const regressionPath = join(dir, 'regression.json');
    writeFileSync(regressionPath, JSON.stringify(regression));
    assert.throws(
      () => candidate.validatePerformanceLedger(regressionPath, contract),
      {name: 'CandidateAutomationError', message: /blocking state regression-candidate/},
    );
  });
});

test('performance ledger rejects silent or inconsistent omissions', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    const missingRequired = performanceLedger(contract);
    const required = contract.performance.requiredMeasuredMetricIDs[0];
    const metric = missingRequired.metrics.find((item) => item.id === required);
    metric.status = 'not-measured';
    delete metric.measured;
    missingRequired.summary.notMeasured += 1;
    const missingPath = join(dir, 'missing-required.json');
    writeFileSync(missingPath, JSON.stringify(missingRequired));
    assert.throws(
      () => candidate.validatePerformanceLedger(missingPath, contract),
      {name: 'CandidateAutomationError', message: /blocking state not-measured/},
    );

    const badSummary = performanceLedger(contract);
    badSummary.summary.notMeasured = 0;
    const badPath = join(dir, 'bad-summary.json');
    writeFileSync(badPath, JSON.stringify(badSummary));
    assert.throws(
      () => candidate.validatePerformanceLedger(badPath, contract),
      {name: 'CandidateAutomationError', message: /notMeasured is inconsistent/},
    );
  });
});

test('candidate performance gate stops after a clean first run', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    const performance = join(dir, 'performance');
    const runner = performanceRunSideEffect(contract, {1: []});
    candidate.runCandidatePerformanceGate(ROOT, COMMIT, performance, contract, {
      ...performanceGateOptions(),
      environment: {},
      runCommandFn: runner.fn,
      stdout: makeSilentStdout(),
    });

    assert.equal(runner.calls.length, 1);
    const confirmation = JSON.parse(readFileSync(join(performance, 'confirmation.json'), 'utf8'));
    assert.equal(confirmation.outcome, 'clean-first-run');
    assert.equal(confirmation.observedRuns, 1);
    assert.equal(confirmation.selectedRun, 1);
    assert.ok(statSync(join(performance, 'ledger.json')).isFile());
    for (const name of [
      'host-readiness.json',
      'host-readiness-semantic.json',
      'host-readiness-spotlight.json',
    ]) {
      assert.ok(statSync(join(performance, name)).isFile());
    }
    assert.equal(existsSync(join(dir, 'performance-confirmation', 'run-2')), false);
    const {environment, acceptedExitCodes} = runner.calls[0].options;
    assert.equal(environment.PORTAVOZ_PERF_STRICT, '0');
    assert.equal(environment.PORTAVOZ_PERF_BINARY_SHA256, PERFORMANCE_BINARY_SHA256);
    assert.equal(environment.PORTAVOZ_PERF_SOURCE_COMMIT, COMMIT);
    assert.equal(environment.PORTAVOZ_PERF_HOST_MAXIMUM_CALIBRATION_WALL_MILLISECONDS, '200.0');
    assert.equal(environment.PORTAVOZ_PERF_HOST_MAXIMUM_CALIBRATION_DISPERSION_RATIO, '1.15');
    assert.equal(environment.PORTAVOZ_PERF_HOST_SAMPLE_INTERVAL_SECONDS, '0.5');
    assert.equal(environment.PORTAVOZ_PERF_HOST_REQUIRED_CONSECUTIVE_SAMPLES, '10');
    assert.deepEqual(acceptedExitCodes, [0, 2]);
  });
});

test('runCommand accepts declared exit and rechecks source', () => {
  let checkoutCount = 0;
  const exitCode = candidate.runCommand(ROOT, COMMIT, 'candidate exit', ['false'], {
    acceptedExitCodes: [0, 2],
    exactCheckoutFn: () => {
      checkoutCount += 1;
      return COMMIT;
    },
    developerEnvironmentFn: () => ({}),
    spawnSyncFn: () => ({status: 2}),
    stdout: makeSilentStdout(),
  });
  assert.equal(exitCode, 2);
  assert.equal(checkoutCount, 2);

  assert.throws(
    () =>
      candidate.runCommand(ROOT, COMMIT, 'invalid exit policy', ['false'], {
        acceptedExitCodes: [false],
      }),
    {name: 'CandidateAutomationError', message: /invalid accepted exit codes/},
  );
});

test('candidate builds one exact Release binary before measurement', () => {
  withTempDir((dir) => {
    const binary = join(dir, '.build', 'release', 'portavoz-cli');
    const commands = [];
    let probeCalls = 0;
    const clocks = [1_000_000_000n, 2_500_000_000n];
    let clockIdx = 0;
    const result = candidate.buildCandidatePerformanceBinary(dir, COMMIT, {
      environment: {},
      probeActivePortavozAppCountFn: () => {
        probeCalls += 1;
        return 0;
      },
      runCommandFn: (root, commit, label, command, opts) => {
        commands.push({root, commit, label, command, opts});
        mkdirSync(dirname(binary), {recursive: true});
        writeFileSync(binary, Buffer.from('exact release binary'));
        chmodSync(binary, 0o700);
        return 0;
      },
      monotonicNsFn: () => clocks[clockIdx++],
    });

    assert.equal(commands.length, 1);
    assert.deepEqual(commands[0], {
      root: dir,
      commit: COMMIT,
      label: 'Exact performance Release build',
      command: ['swift', 'build', '-c', 'release', '--product', 'portavoz-cli'],
      opts: {environment: {}},
    });
    assert.equal(probeCalls, 1);
    assert.equal(result.path, binary);
    assert.equal(result.wallMilliseconds, 1_500.0);
    assert.equal(
      result.sha256,
      createHash('sha256').update(Buffer.from('exact release binary')).digest('hex'),
    );
  });
});

test('candidate refuses an active app before the Release build', () => {
  let commandCalled = false;
  assert.throws(
    () =>
      candidate.buildCandidatePerformanceBinary(ROOT, COMMIT, {
        environment: {},
        probeActivePortavozAppCountFn: () => 1,
        runCommandFn: () => {
          commandCalled = true;
          return 0;
        },
      }),
    {name: 'CandidateAutomationError', message: /every Portavoz app runtime to be closed/},
  );
  assert.equal(commandCalled, false);
});

test('candidate performance gate retains fixed set and selects last clean', () => {
  const {contract} = loadFixtures();
  const metric = contract.performance.requiredMeasuredMetricIDs[0];
  withTempDir((dir) => {
    const performance = join(dir, 'performance');
    const runner = performanceRunSideEffect(contract, {1: [metric], 2: [], 3: []});
    candidate.runCandidatePerformanceGate(ROOT, COMMIT, performance, contract, {
      ...performanceGateOptions(),
      environment: {},
      runCommandFn: runner.fn,
      stdout: makeSilentStdout(),
    });

    assert.equal(runner.calls.length, 3);
    const confirmation = JSON.parse(readFileSync(join(performance, 'confirmation.json'), 'utf8'));
    assert.equal(confirmation.outcome, 'unconfirmed-regression');
    assert.equal(confirmation.observedRuns, 3);
    assert.equal(confirmation.selectedRun, 3);
    assert.deepEqual(confirmation.initialCandidateMetricIDs, [metric]);
    assert.deepEqual(confirmation.confirmedRegressionMetricIDs, []);
    const canonical = JSON.parse(readFileSync(join(performance, 'ledger.json'), 'utf8'));
    const measured = canonical.metrics.find((item) => item.id === metric).measured;
    assert.equal(measured, 3.0);
    const runsRoot = join(dir, 'performance-confirmation');
    for (let run = 1; run <= 3; run += 1) {
      assert.ok(statSync(join(runsRoot, `run-${run}`, 'ledger.json')).isFile());
    }
  });
});

test('candidate performance gate blocks confirmed regression', () => {
  const {contract} = loadFixtures();
  const metric = contract.performance.requiredMeasuredMetricIDs[0];
  withTempDir((dir) => {
    const performance = join(dir, 'performance');
    const runner = performanceRunSideEffect(contract, {1: [metric], 2: [metric], 3: [metric]});
    assert.throws(
      () =>
        candidate.runCandidatePerformanceGate(ROOT, COMMIT, performance, contract, {
          ...performanceGateOptions(),
          environment: {},
          runCommandFn: runner.fn,
          stdout: makeSilentStdout(),
        }),
      {name: 'CandidateAutomationError', message: /regression confirmed across three runs/},
    );

    assert.equal(existsSync(performance), false);
    const confirmation = JSON.parse(
      readFileSync(join(dir, 'performance-confirmation', 'confirmation.json'), 'utf8'),
    );
    assert.equal(confirmation.outcome, 'confirmed-regression');
    assert.deepEqual(confirmation.confirmedRegressionMetricIDs, [metric]);
  });
});

test('candidate performance gate blocks inconclusive mixed candidates', () => {
  const {contract} = loadFixtures();
  const [first, second] = contract.performance.requiredMeasuredMetricIDs;
  withTempDir((dir) => {
    const performance = join(dir, 'performance');
    const runner = performanceRunSideEffect(contract, {1: [first], 2: [second], 3: [first]});
    assert.throws(
      () =>
        candidate.runCandidatePerformanceGate(ROOT, COMMIT, performance, contract, {
          ...performanceGateOptions(),
          environment: {},
          runCommandFn: runner.fn,
          stdout: makeSilentStdout(),
        }),
      {name: 'CandidateAutomationError', message: /inconclusive/},
    );

    const confirmation = JSON.parse(
      readFileSync(join(dir, 'performance-confirmation', 'confirmation.json'), 'utf8'),
    );
    assert.equal(confirmation.outcome, 'inconclusive');
    assert.equal(confirmation.selectedRun, null);
  });
});

test('candidate performance gate rejects exit and identity mismatch', () => {
  const {contract} = loadFixtures();
  const metric = contract.performance.requiredMeasuredMetricIDs[0];
  withTempDir((dir) => {
    const runner = performanceRunSideEffect(contract, {1: [metric]}, {exitCodes: {1: 0}});
    assert.throws(
      () =>
        candidate.runCandidatePerformanceGate(ROOT, COMMIT, join(dir, 'performance'), contract, {
          ...performanceGateOptions(),
          environment: {},
          runCommandFn: runner.fn,
          stdout: makeSilentStdout(),
        }),
      {name: 'CandidateAutomationError', message: /exit status does not match/},
    );
  });

  for (const [identity, message] of [
    ['host', /changed host identity/],
    ['toolchain', /changed toolchain identity/],
  ]) {
    withTempDir((dir) => {
      const identities = {2: {[identity]: {[identity]: 'different'}}};
      const runner = performanceRunSideEffect(
        contract,
        {1: [metric], 2: [], 3: []},
        {identities},
      );
      assert.throws(
        () =>
          candidate.runCandidatePerformanceGate(ROOT, COMMIT, join(dir, 'performance'), contract, {
            ...performanceGateOptions(),
            environment: {},
            runCommandFn: runner.fn,
            stdout: makeSilentStdout(),
          }),
        {name: 'CandidateAutomationError', message},
      );
    });
  }
});

test('performance confirmation detects retained ledger tampering', () => {
  const {contract} = loadFixtures();
  const metric = contract.performance.requiredMeasuredMetricIDs[0];
  withTempDir((dir) => {
    const performance = join(dir, 'performance');
    const runner = performanceRunSideEffect(contract, {1: [metric], 2: [], 3: []});
    candidate.runCandidatePerformanceGate(ROOT, COMMIT, performance, contract, {
      ...performanceGateOptions(),
      environment: {},
      runCommandFn: runner.fn,
      stdout: makeSilentStdout(),
    });
    const runsRoot = join(dir, 'performance-confirmation');
    writeFileSync(join(runsRoot, 'run-2', 'ledger.json'), '{}\n');
    assert.throws(
      () =>
        candidate.validatePerformanceConfirmation(join(performance, 'confirmation.json'), contract, {
          runsRoot,
        }),
      {name: 'CandidateAutomationError', message: /digest does not match/},
    );
  });
});

test('performance confirmation detects readiness identity tampering', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    const performance = join(dir, 'performance');
    const runner = performanceRunSideEffect(contract, {1: []});
    candidate.runCandidatePerformanceGate(ROOT, COMMIT, performance, contract, {
      ...performanceGateOptions(),
      environment: {},
      runCommandFn: runner.fn,
      stdout: makeSilentStdout(),
    });
    const runsRoot = join(dir, 'performance-confirmation');
    const readinessPath = join(runsRoot, 'run-1', 'host-readiness.json');
    const document = JSON.parse(readFileSync(readinessPath, 'utf8'));
    document.binarySHA256 = 'c'.repeat(64);
    writeFileSync(readinessPath, JSON.stringify(document));

    assert.throws(
      () =>
        candidate.validatePerformanceConfirmation(join(performance, 'confirmation.json'), contract, {
          runsRoot,
        }),
      {name: 'CandidateAutomationError', message: /binary SHA-256 changed/},
    );
  });
});

test('performance confirmation requires each stage readiness receipt', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    const performance = join(dir, 'performance');
    const runner = performanceRunSideEffect(contract, {1: []});
    candidate.runCandidatePerformanceGate(ROOT, COMMIT, performance, contract, {
      ...performanceGateOptions(),
      environment: {},
      runCommandFn: runner.fn,
      stdout: makeSilentStdout(),
    });
    const runsRoot = join(dir, 'performance-confirmation');
    unlinkSync(join(runsRoot, 'run-1', 'host-readiness-semantic.json'));

    assert.throws(
      () =>
        candidate.validatePerformanceConfirmation(join(performance, 'confirmation.json'), contract, {
          runsRoot,
        }),
      {name: 'CandidateAutomationError'},
    );
  });
});

test('resource receipt requires exact release profile, samples, and Ask', () => {
  const {contract} = loadFixtures();
  const validated = validatedResourceReceipt();
  withTempDir((dir) => {
    const receiptPath = join(dir, 'receipt.json');
    writeFileSync(receiptPath, '{}');

    candidate.validateResourceReceipt(receiptPath, contract, {
      version: VERSION,
      build: BUILD,
      commit: COMMIT,
      profile: 'reference',
      validateReceiptFn: () => structuredClone(validated),
    });

    const incomplete = structuredClone(validated);
    delete incomplete.scenarios.idle.runs[3];
    assert.throws(
      () =>
        candidate.validateResourceReceipt(receiptPath, contract, {
          version: VERSION,
          build: BUILD,
          commit: COMMIT,
          profile: 'reference',
          validateReceiptFn: () => incomplete,
        }),
      {name: 'CandidateAutomationError', message: /idle must have exact runs 1\.\.\.3/},
    );

    const nondeterministic = structuredClone(validated);
    nondeterministic.askPipeline.runs[3].citations.digest = 'e'.repeat(64);
    assert.throws(
      () =>
        candidate.validateResourceReceipt(receiptPath, contract, {
          version: VERSION,
          build: BUILD,
          commit: COMMIT,
          profile: 'reference',
          validateReceiptFn: () => nondeterministic,
        }),
      {name: 'CandidateAutomationError', message: /citations are nondeterministic/},
    );

    const failedAsk = structuredClone(validated);
    failedAsk.askPipeline.state = 'fail';
    assert.throws(
      () =>
        candidate.validateResourceReceipt(receiptPath, contract, {
          version: VERSION,
          build: BUILD,
          commit: COMMIT,
          profile: 'reference',
          validateReceiptFn: () => failedAsk,
        }),
      {name: 'CandidateAutomationError', message: /Ask pipeline has blocking state fail/},
    );

    const unstable = structuredClone(validated);
    unstable.scenarios.idle.runs[3].metrics.wallDurationMilliseconds = 10_000.0;
    assert.throws(
      () =>
        candidate.validateResourceReceipt(receiptPath, contract, {
          version: VERSION,
          build: BUILD,
          commit: COMMIT,
          profile: 'reference',
          validateReceiptFn: () => unstable,
        }),
      {name: 'CandidateAutomationError', message: /idle has blocking state unstable/},
    );
  });
});

test('memory leak receipt requires exact release and zero-leak scenarios', () => {
  const {contract} = loadFixtures();
  const receipt = memoryLeakReceipt(contract);
  withTempDir((dir) => {
    const filePath = join(dir, 'receipt.json');
    writeFileSync(filePath, JSON.stringify(receipt));
    candidate.validateMemoryLeakReceipt(filePath, contract, {
      version: VERSION,
      build: BUILD,
      commit: COMMIT,
    });

    const wrongRelease = structuredClone(receipt);
    wrongRelease.release.commit = 'b'.repeat(40);
    writeFileSync(filePath, JSON.stringify(wrongRelease));
    assert.throws(
      () =>
        candidate.validateMemoryLeakReceipt(filePath, contract, {
          version: VERSION,
          build: BUILD,
          commit: COMMIT,
        }),
      {name: 'CandidateAutomationError', message: /release identity does not match/},
    );

    const leaking = structuredClone(receipt);
    leaking.scenarios[0].leakCount = 1;
    writeFileSync(filePath, JSON.stringify(leaking));
    assert.throws(
      () =>
        candidate.validateMemoryLeakReceipt(filePath, contract, {
          version: VERSION,
          build: BUILD,
          commit: COMMIT,
        }),
      {name: 'CandidateAutomationError', message: /leakCount must be 0/},
    );

    const wrongIterations = structuredClone(receipt);
    wrongIterations.scenarios[0].iterations = 99;
    writeFileSync(filePath, JSON.stringify(wrongIterations));
    assert.throws(
      () =>
        candidate.validateMemoryLeakReceipt(filePath, contract, {
          version: VERSION,
          build: BUILD,
          commit: COMMIT,
        }),
      {name: 'CandidateAutomationError', message: /iterations must be 100/},
    );
  });
});

test('long capture requires exact commit and canonical pass', () => {
  withTempDir((dir) => {
    const filePath = join(dir, 'long.json');
    writeFileSync(filePath, JSON.stringify(longCaptureReport()));
    candidate.validateLongCapture(filePath, COMMIT);

    const report = longCaptureReport();
    report.sourceCommit = 'b'.repeat(40);
    writeFileSync(filePath, JSON.stringify(report));
    assert.throws(
      () => candidate.validateLongCapture(filePath, COMMIT),
      {name: 'CandidateAutomationError', message: /not bound to the requested source commit/},
    );
  });
});

test('complete UI requires exact English catalog', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    writeUiReceipts(dir, contract);
    assert.deepEqual(readdirSync(dir).sort(), ['en-runtime.json']);
    candidate.validateUiReceipts(dir, contract);

    const english = JSON.parse(readFileSync(join(dir, 'en-runtime.json'), 'utf8'));
    english.tests.pop();
    english.caseCount -= 1;
    writeFileSync(join(dir, 'en-runtime.json'), JSON.stringify(english));
    assert.throws(
      () => candidate.validateUiReceipts(dir, contract),
      {name: 'CandidateAutomationError', message: /cases; expected/},
    );
  });
});

test('complete UI rejects budget failure and missing build evidence', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    writeUiReceipts(dir, contract);
    const englishPath = join(dir, 'en-runtime.json');
    const english = JSON.parse(readFileSync(englishPath, 'utf8'));
    english.budgetStatus = 'failed';
    english.budgetViolations = ['slow'];
    writeFileSync(englishPath, JSON.stringify(english));
    assert.throws(
      () => candidate.validateUiReceipts(dir, contract),
      {name: 'CandidateAutomationError', message: /failed its budget/},
    );

    writeUiReceipts(dir, contract);
    const nanRaw = readFileSync(englishPath, 'utf8').replace(
      '"buildDurationSeconds":12',
      '"buildDurationSeconds":NaN',
    );
    writeFileSync(englishPath, nanRaw);
    assert.throws(
      () => candidate.validateUiReceipts(dir, contract),
      {name: 'CandidateAutomationError'},
    );

    writeUiReceipts(dir, contract);
    const empty = structuredClone(contract);
    empty.ui.locales = [];
    assert.throws(
      () => candidate.validateUiReceipts(dir, empty),
      {name: 'CandidateAutomationError', message: /exactly one shared build duration/},
    );
  });
});

test('complete UI ignores a manual Spanish receipt', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    writeUiReceipts(dir, contract);
    const spanish = JSON.parse(readFileSync(join(dir, 'en-runtime.json'), 'utf8'));
    spanish.locale = 'es';
    spanish.budgetStatus = 'failed';
    writeFileSync(join(dir, 'es-runtime.json'), JSON.stringify(spanish));
    candidate.validateUiReceipts(dir, contract);

    unlinkSync(join(dir, 'en-runtime.json'));
    assert.throws(
      () => candidate.validateUiReceipts(dir, contract),
      {name: 'CandidateAutomationError'},
    );
  });
});

test('candidate runs the English release UI gate', () => {
  const source = readFileSync(join(ROOT, 'scripts', 'candidate_automation.mjs'), 'utf8');
  assert.ok(source.includes("'Complete real-app XCUITest',\n    ['make', 'test-ui-release'],"));
  assert.equal(source.includes('test-ui-bilingual'), false);
  const makefile = readFileSync(join(ROOT, 'Makefile'), 'utf8');
  assert.equal(makefile.includes('test-ui-bilingual'), false);
  const release = makefile
    .split('\n')
    .filter((line) => line.startsWith('test-ui-release:'));
  assert.deepEqual(release, [
    'test-ui-release: UI_TEST_LOCALES = en',
    'test-ui-release: UI_TEST_INTERRUPTION_REQUIRED = true',
    'test-ui-release: test-ui-scoped',
  ]);
  const phony = makefile.split('.PHONY:')[1].split('\n\n')[0].trim().split(/\s+/);
  assert.ok(phony.includes('test-ui-release'));
  assert.ok(phony.includes('test-ui-es'));
  const esHeader = makefile.split('test-ui-es: UI_TEST_LOCALES = es')[0].split('\n\n').at(-1);
  assert.ok(esHeader.includes('## Manual, non-gating Spanish pass'));
});

test('complete UI validates split harness attribution', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    writeUiReceipts(dir, contract);
    const englishPath = join(dir, 'en-runtime.json');
    const english = JSON.parse(readFileSync(englishPath, 'utf8'));
    const identifier = english.tests[0].identifier;
    english.runtimeAdjustments = [
      {
        identifier,
        reportedDurationSeconds: 31.0,
        attributedDurationSeconds: 1.0,
        excludedPreSetupSeconds: 29.998,
        excludedPostTeardownSeconds: 0.002,
        excludedHarnessSeconds: 30.0,
        reason: 'outside-test-activity-boundaries',
      },
    ];
    writeFileSync(englishPath, JSON.stringify(english));
    candidate.validateUiReceipts(dir, contract);

    english.runtimeAdjustments[0].excludedPostTeardownSeconds = 1.0;
    writeFileSync(englishPath, JSON.stringify(english));
    assert.throws(
      () => candidate.validateUiReceipts(dir, contract),
      {name: 'CandidateAutomationError', message: /runtime adjustment values differ/},
    );
  });
});

test('testSummary rejects zero or missing discovery', () => {
  assert.deepEqual(
    candidate.testSummary('Executed 4 tests, with 1 test skipped and 0 failures in 1.0 seconds'),
    [4, 1],
  );
  assert.throws(
    () => candidate.testSummary('Build complete'),
    {name: 'CandidateAutomationError', message: /no XCTest summary/},
  );
});

test('public model fixture requires real bounded audio frames', () => {
  const metadata = `<?xml version="1.0"?>
    <audio_info><audio_file><tracks><track>
    <num_channels>1</num_channels><sample_rate>22050</sample_rate>
    <audio_bytes>220500</audio_bytes><duration>5.0</duration>
    </track></tracks></audio_file></audio_info>`;
  withTempDir((dir) => {
    const filePath = join(dir, 'fixture.aiff');
    writeFileSync(filePath, Buffer.alloc(8_192, 0x30));
    const okSpawn = () => ({status: 0, stdout: metadata});

    candidate.validatePublicModelFixture(filePath, {spawnSyncFn: okSpawn});

    assert.throws(
      () =>
        candidate.validatePublicModelFixture(filePath, {
          minimumDurationSeconds: 60,
          spawnSyncFn: okSpawn,
        }),
      {name: 'CandidateAutomationError', message: /empty or unbounded PCM metadata/},
    );

    const empty = metadata.replace('220500', '0').replace('5.0', '0.0');
    assert.throws(
      () =>
        candidate.validatePublicModelFixture(filePath, {
          spawnSyncFn: () => ({status: 0, stdout: empty}),
        }),
      {name: 'CandidateAutomationError', message: /empty or unbounded PCM metadata/},
    );

    assert.throws(
      () =>
        candidate.validatePublicModelFixture(filePath, {
          spawnSyncFn: () => ({status: null, signal: 'SIGKILL', stdout: metadata}),
        }),
      {name: 'CandidateAutomationError', message: /metadata is unreadable/},
    );
  });
});

test('prepareOutput refuses an output that appears after the existence check', () => {
  withTempDir((dir) => {
    const output = join(dir, 'nested', 'candidate');
    const created = candidate.prepareOutput(output);
    assert.equal(created, output);
    assert.equal(statSync(output).mode & 0o777, 0o700);
    assert.throws(() => candidate.prepareOutput(output), /candidate output already exists/);

    const raced = join(dir, 'raced');
    assert.throws(
      () =>
        candidate.prepareOutput(raced, {
          pathExistsFn: () => {
            mkdirSync(raced);
            return false;
          },
        }),
      {name: 'CandidateAutomationError', message: /candidate output already exists/},
    );
  });
});

test('public conversation requires long distinct alternating turns', () => {
  const fixture = readFileSync(
    join(ROOT, 'Fixtures', 'CandidateAutomation', 'public-diarization-en-es-v1.txt'),
    'utf8',
  );
  const turns = candidate.parsePublicConversation(fixture);
  assert.deepEqual(
    turns.map(([voice]) => voice),
    [...candidate.EXPECTED_CONVERSATION_SEQUENCE],
  );
  assert.ok(
    turns.every(([, text]) => text.split(/\s+/).length >= candidate.MINIMUM_CONVERSATION_TURN_WORDS),
  );

  const sameVoice = fixture.replaceAll('[[voice Daniel]]', '[[voice Paulina]]');
  assert.throws(
    () => candidate.parsePublicConversation(sameVoice),
    {name: 'CandidateAutomationError', message: /alternating Daniel\/Paulina/},
  );

  const shortTurn = fixture.replace(turns[0][1], 'This public turn is intentionally too short.');
  assert.throws(
    () => candidate.parsePublicConversation(shortTurn),
    {name: 'CandidateAutomationError', message: /bounded, long/},
  );
});

test('public conversation wave join is exact and owner-only', () => {
  withTempDir((dir) => {
    const segments = [];
    const framesPerTurn = 16_000;
    for (let index = 0; index < 4; index += 1) {
      const filePath = join(dir, `turn-${index}.wav`);
      writeFileSync(filePath, buildMono16kWave(framesPerTurn));
      segments.push(filePath);
    }

    const output = join(dir, 'conversation.wav');
    candidate.concatenatePublicWaveSegments(segments, output, {
      silenceMilliseconds: candidate.EXPECTED_CONVERSATION_SILENCE_MILLISECONDS,
    });

    const parsed = parseWaveHeader(readFileSync(output));
    const expectedSilenceFrames = Math.round(16_000 * 0.7) * 3;
    assert.equal(parsed.frameCount, framesPerTurn * 4 + expectedSilenceFrames);
    assert.equal(parsed.channels, 1);
    assert.equal(parsed.sampleWidth, 2);
    assert.equal(parsed.sampleRate, 16_000);
    assert.equal(statSync(output).mode & 0o777, 0o600);

    const original = readFileSync(output);
    assert.throws(
      () =>
        candidate.concatenatePublicWaveSegments(segments, output, {
          silenceMilliseconds: candidate.EXPECTED_CONVERSATION_SILENCE_MILLISECONDS,
        }),
      {name: 'CandidateAutomationError', message: /output already exists/},
    );
    assert.deepEqual(readFileSync(output), original);
  });
});

test('public conversation renderer owns distinct voice processes', () => {
  const {contract} = loadFixtures();
  withTempDir((dir) => {
    const output = join(dir, 'conversation.wav');
    const commands = [];
    candidate.renderPublicConversation(ROOT, COMMIT, contract.modelFixture, output, {
      environment: {},
      exactCheckoutFn: () => COMMIT,
      runCommandFn: (_root, _commit, _label, command) => {
        commands.push(command);
        const segment = command[command.indexOf('-o') + 1];
        writeFileSync(segment, buildMono16kWave(16_000));
        return 0;
      },
      validatePublicModelFixtureFn: () => {},
    });

    assert.deepEqual(
      commands.map((cmd) => cmd[cmd.indexOf('-v') + 1]),
      [...candidate.EXPECTED_CONVERSATION_SEQUENCE],
    );
    assert.ok(commands.every((cmd) => cmd.includes('--data-format=LEI16@16000')));
    assert.ok(
      commands.every((cmd) => {
        const text = cmd[cmd.length - 1];
        return !text.includes('[[') && !text.includes(']]');
      }),
    );
    assert.ok(statSync(output).isFile());
    assert.equal(statSync(output).mode & 0o777, 0o600);
    assert.equal(
      readdirSync(dir).some((name) => /^\..*-turn-.*\.wav$/.test(name)),
      false,
    );
  });
});

test('profile detection is exact and rejects contract gaps', () => {
  const {contract} = loadFixtures();
  assert.equal(candidate.detectProfile(contract, 8 * 1024 ** 3), 'memory-8gb');
  assert.equal(candidate.detectProfile(contract, 16 * 1024 ** 3), 'memory-16gb');
  assert.equal(candidate.detectProfile(contract, 36 * 1024 ** 3), 'reference');
  assert.throws(
    () => candidate.detectProfile(contract, 24 * 1024 ** 3),
    {name: 'CandidateAutomationError', message: /does not map to exactly one/},
  );
});

test('receipt has no arbitrary state input and is owner-only', () => {
  const {contract} = loadFixtures();
  const receipt = candidate.candidateReceipt({
    version: VERSION,
    build: BUILD,
    commit: COMMIT,
    proofs: contract.proofs,
  });
  assert.equal(receipt.scope, 'candidate-automation');
  assert.ok(receipt.proofs.every((proof) => proof.state === 'pass'));
  assert.equal(JSON.stringify(receipt).toLowerCase().includes('notes'), false);
  const source = readFileSync(join(ROOT, 'scripts', 'candidate_automation.mjs'), 'utf8');
  assert.equal(source.includes('--proof'), false);
  assert.equal(source.includes('record-qualification'), false);

  withTempDir((dir) => {
    const filePath = join(dir, 'qualification.json');
    releaseReliability.writeJson(filePath, receipt);
    assert.equal(statSync(filePath).mode & 0o777, 0o600);
  });
});

test('run never emits qualification after a gate failure', () => {
  withTempDir((dir) => {
    const output = join(dir, 'candidate');
    assert.throws(
      () =>
        candidate.runCandidate({
          version: VERSION,
          build: BUILD,
          outputPath: output,
          deps: {
            exactCheckoutFn: () => COMMIT,
            physicalMemoryBytesFn: () => 36 * 1024 ** 3,
            probeActivePortavozAppCountFn: () => 0,
            runCommandFn: () => {
              throw new candidate.CandidateAutomationError('gate failed');
            },
            stdout: makeSilentStdout(),
          },
        }),
      {name: 'CandidateAutomationError', message: /gate failed/},
    );
    assert.equal(existsSync(join(output, 'qualification.json')), false);
  });
});

test('run emits receipt only after every specialized validator', () => {
  withTempDir((dir) => {
    const output = join(dir, 'candidate');
    const commands = [];
    const swiftClasses = [];
    let conversationCount = 0;
    let modelFixtureCount = 0;
    let deterministicCount = 0;
    let performanceCall = null;
    let resourceCount = 0;
    let memoryLeaksCount = 0;
    let longCaptureCount = 0;
    let uiCount = 0;

    const receiptPath = candidate.runCandidate({
      version: VERSION,
      build: BUILD,
      outputPath: output,
      deps: {
        exactCheckoutFn: () => COMMIT,
        physicalMemoryBytesFn: () => 36 * 1024 ** 3,
        runCommandFn: (root, commit, label, command, opts = {}) => {
          commands.push({root, commit, label, command, opts});
          return 0;
        },
        renderPublicConversationFn: () => {
          conversationCount += 1;
        },
        runSwiftTestClassesFn: (root, commit, label, classes, opts = {}) => {
          swiftClasses.push({root, commit, label, classes, opts});
        },
        validatePublicModelFixtureFn: () => {
          modelFixtureCount += 1;
        },
        validateDeterministicReceiptFn: () => {
          deterministicCount += 1;
        },
        buildCandidatePerformanceBinaryFn: () => performanceBuild(),
        sha256FileFn: () => PERFORMANCE_BINARY_SHA256,
        runCandidatePerformanceGateFn: (root, commit, perfRoot, contract, opts) => {
          performanceCall = {root, commit, perfRoot, contract, opts};
        },
        validateResourceReceiptFn: () => {
          resourceCount += 1;
        },
        validateMemoryLeakReceiptFn: () => {
          memoryLeaksCount += 1;
        },
        validateLongCaptureFn: () => {
          longCaptureCount += 1;
        },
        validateUiReceiptsFn: () => {
          uiCount += 1;
        },
        stdout: makeSilentStdout(),
      },
    });

    const receipt = JSON.parse(readFileSync(receiptPath, 'utf8'));
    assert.equal(receipt.release.commit, COMMIT);
    assert.equal(receipt.proofs.length, 8);
    assert.equal(commands.length, 7);
    assert.equal(conversationCount, 1);
    assert.equal(swiftClasses.length, 2);
    assert.equal(modelFixtureCount, 2);

    const byLabel = new Map(commands.map((call) => [call.label, call]));
    const deterministicEnv = byLabel.get('Finite deterministic release scope').opts.environment;
    assert.equal(deterministicEnv.PORTAVOZ_TEST_WAV, null);
    assert.equal(performanceCall.opts.environment.PORTAVOZ_TEST_WAV, null);

    const resourceCall = commands.find((call) =>
      call.label.startsWith('Release resource baseline'),
    );
    assert.equal(resourceCall.opts.environment.PORTAVOZ_SIGN_IDENTITY, '-');

    const leakCall = byLabel.get('Content-free real-app Apuntador leak baseline');
    assert.ok(leakCall.command.includes('scripts/run-apuntador-leak-baseline.sh'));
    assert.ok(leakCall.command.includes('--live-assist-iterations'));
    assert.equal(leakCall.command.includes('--iterations'), false);
    assert.equal(leakCall.opts.environment.PORTAVOZ_SIGN_IDENTITY, '-');

    const modelEnv = swiftClasses[0].opts.environment;
    assert.equal(modelEnv.PORTAVOZ_MODEL_TESTS, '1');
    assert.ok(modelEnv.PORTAVOZ_TEST_WAV.includes('public-model-lane.aiff'));
    assert.ok(modelEnv.PORTAVOZ_TEST_CONVERSATION_WAV.includes('public-diarization-lane.wav'));

    assert.equal(deterministicCount, 1);
    assert.ok(performanceCall !== null);
    assert.equal(resourceCount, 1);
    assert.equal(memoryLeaksCount, 1);
    assert.equal(longCaptureCount, 1);
    assert.equal(uiCount, 1);
    assert.equal(statSync(receiptPath).mode & 0o777, 0o600);
  });
});

test('run measures performance before instrumentation-heavy gates', () => {
  withTempDir((dir) => {
    const output = join(dir, 'candidate');
    const events = [];
    candidate.runCandidate({
      version: VERSION,
      build: BUILD,
      outputPath: output,
      deps: {
        exactCheckoutFn: () => COMMIT,
        physicalMemoryBytesFn: () => 36 * 1024 ** 3,
        runCommandFn: (_root, _commit, label) => {
          events.push(label);
          return 0;
        },
        renderPublicConversationFn: () => {},
        runSwiftTestClassesFn: () => {},
        validatePublicModelFixtureFn: () => {},
        validateDeterministicReceiptFn: () => {},
        buildCandidatePerformanceBinaryFn: () => {
          events.push('performance-build');
          return performanceBuild();
        },
        sha256FileFn: () => PERFORMANCE_BINARY_SHA256,
        runCandidatePerformanceGateFn: () => {
          events.push('performance');
        },
        validateResourceReceiptFn: () => {},
        validateMemoryLeakReceiptFn: () => {},
        validateLongCaptureFn: () => {},
        validateUiReceiptsFn: () => {},
        stdout: makeSilentStdout(),
      },
    });

    assert.deepEqual(events.slice(0, 2), ['performance-build', 'performance']);
    assert.ok(
      events.indexOf('performance') < events.indexOf('Finite deterministic release scope'),
    );
    assert.ok(
      events.indexOf('performance')
        < events.indexOf('Content-free real-app Apuntador leak baseline'),
    );
    assert.ok(
      events.indexOf('performance')
        < events.findIndex((event) => event.startsWith('Release resource baseline')),
    );
  });
});

test('model failure removes both public scratch audio files', () => {
  withTempDir((dir) => {
    const output = join(dir, 'candidate');
    assert.throws(
      () =>
        candidate.runCandidate({
          version: VERSION,
          build: BUILD,
          outputPath: output,
          deps: {
            exactCheckoutFn: () => COMMIT,
            physicalMemoryBytesFn: () => 36 * 1024 ** 3,
            runCommandFn: (_root, _commit, label, command) => {
              if (label.startsWith('Public synthetic spoken')) {
                const target = command[command.indexOf('-o') + 1];
                writeFileSync(target, Buffer.from('public synthetic audio'));
              }
              return 0;
            },
            renderPublicConversationFn: (_root, _commit, _fixture, target) => {
              writeFileSync(target, Buffer.from('public synthetic conversation'));
            },
            validatePublicModelFixtureFn: () => {},
            validateDeterministicReceiptFn: () => {},
            buildCandidatePerformanceBinaryFn: () => performanceBuild(),
            sha256FileFn: () => PERFORMANCE_BINARY_SHA256,
            runCandidatePerformanceGateFn: () => {},
            runSwiftTestClassesFn: () => {
              throw new candidate.CandidateAutomationError('model failed');
            },
            stdout: makeSilentStdout(),
          },
        }),
      {name: 'CandidateAutomationError', message: /model failed/},
    );
    assert.equal(existsSync(join(output, 'public-model-lane.aiff')), false);
    assert.equal(existsSync(join(output, 'public-diarization-lane.wav')), false);
    assert.equal(existsSync(join(output, 'qualification.json')), false);
  });
});

test('invalid release identity fails before creating output', () => {
  withTempDir((dir) => {
    const output = join(dir, 'candidate');
    assert.throws(
      () =>
        candidate.runCandidate({
          version: 'private version with spaces',
          build: BUILD,
          outputPath: output,
          deps: {exactCheckoutFn: () => COMMIT},
        }),
      {name: 'CandidateAutomationError', message: /release\.version has an unsafe value/},
    );
    assert.equal(existsSync(output), false);
  });
});

test('run restores process umask after failure', () => {
  const original = process.umask(0o027);
  process.umask(original);
  try {
    assert.throws(
      () =>
        candidate.runCandidate({
          version: VERSION,
          build: BUILD,
          runCandidateInternalFn: () => {
            throw new candidate.CandidateAutomationError('gate failed');
          },
        }),
      {name: 'CandidateAutomationError', message: /gate failed/},
    );
    const observed = process.umask(0o077);
    process.umask(observed);
    assert.equal(observed, original);
  } finally {
    process.umask(original);
  }
});

test('CLI argument parsing and error exit status', () => {
  const out = makeSilentStdout();
  const err = makeSilentStdout();
  assert.equal(candidate.main(['--help'], {stdout: out, stderr: err}), 0);
  assert.match(out.text, /usage: candidate_automation\.mjs/);

  const missingErr = makeSilentStdout();
  assert.equal(candidate.main(['--version', VERSION], {stdout: out, stderr: missingErr}), 2);
  assert.match(missingErr.text, /--build is required/);

  const failErr = makeSilentStdout();
  assert.equal(
    candidate.main(['--version', VERSION, '--build', BUILD], {
      stdout: out,
      stderr: failErr,
      runCandidateFn: () => {
        throw new candidate.CandidateAutomationError('boom');
      },
    }),
    2,
  );
  assert.match(failErr.text, /candidate automation error: boom/);
});

test('cli runs main when started through a symlinked scripts path', () => {
  const directory = mkdtempSync(join(tmpdir(), 'candidate-entry-'));
  try {
    const linked = join(directory, 'scripts');
    symlinkSync(join(ROOT, 'scripts'), linked);
    const result = spawnSync(process.execPath, [join(linked, 'candidate_automation.mjs'), 'bogus'], {
      encoding: 'utf8',
    });
    assert.equal(result.status, 2);
    assert.match(result.stderr, /unrecognized argument: bogus/);
  } finally {
    rmSync(directory, {recursive: true, force: true});
  }
});

test('loadJson rejects a UTF-8 byte order mark like the Python harness', () => {
  const directory = mkdtempSync(join(tmpdir(), 'candidate-bom-'));
  try {
    const path = join(directory, 'receipt.json');
    writeFileSync(path, '\ufeff{"schemaVersion": 1}');
    assert.throws(
      () => candidate.loadJson(path, 'receipt'),
      (error) => error instanceof candidate.CandidateAutomationError && /not valid UTF-8 JSON/.test(error.message),
    );
  } finally {
    rmSync(directory, {recursive: true, force: true});
  }
});
