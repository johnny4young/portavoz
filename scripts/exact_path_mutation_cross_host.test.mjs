import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import {test} from 'node:test';
import {fileURLToPath} from 'node:url';
import * as crossHost from './exact_path_mutation_cross_host.mjs';

const SCRIPT = resolve(dirname(fileURLToPath(import.meta.url)), 'exact_path_mutation_cross_host.mjs');
const COMMIT = 'c'.repeat(40);
const TOOLCHAIN = 'Apple Swift version 6.2.3 (swiftlang-6.2.3.1.4 clang-1700.6.3.2)';

function loadDefaults() {
  const hostContract = crossHost.hostMatrix.loadContract(crossHost.hostMatrix.DEFAULT_CONTRACT);
  const profiles = crossHost.foundation.loadProfiles(crossHost.hostMatrix.DEFAULT_RESOURCE_CONTRACT);
  const contract = crossHost.loadContract(crossHost.DEFAULT_CONTRACT, hostContract);
  return {hostContract, profiles, contract};
}

function makeEngine(hostContract, name, rebuild) {
  const mutations = [];
  for (let batchIndex = 0; batchIndex < hostContract.batchSizes.length; batchIndex += 1) {
    const batchSize = hostContract.batchSizes[batchIndex];
    for (
      let operationIndex = 0;
      operationIndex < crossHost.hostMatrix.OPERATION_ORDER.length;
      operationIndex += 1
    ) {
      const operation = crossHost.hostMatrix.OPERATION_ORDER[operationIndex];
      const base = rebuild / 100 + batchIndex + operationIndex * 0.1;
      mutations.push({
        operation,
        batchSize,
        wallMilliseconds: {
          sampleCount: hostContract.runsPerBatch,
          p50Milliseconds: base,
          p95Milliseconds: base * 1.1,
          maximumMilliseconds: base * 1.2,
        },
      });
    }
  }
  return {
    engine: name,
    fullRebuildMilliseconds: rebuild,
    mutations,
  };
}

function makeObservation(hostContract, scale, scaleIndex, repetition, memoryGib, osMajor, processorCount) {
  const [comparisons, expectedHits] = crossHost.hostMatrix.expectedAgreement(hostContract);
  return {
    schemaVersion: 1,
    fixtureVersion: hostContract.fixtureVersion,
    measurementPolicyVersion: hostContract.measurementPolicyVersion,
    buildConfiguration: 'release',
    host: {
      operatingSystem: `Version ${osMajor}.0 (Build 25A123)`,
      architecture: 'arm64',
      processorCount,
      physicalMemoryBytes: memoryGib * 1024 ** 3,
    },
    configuration: {
      corpusSize: scale,
      dimension: hostContract.dimension,
      runsPerBatch: hostContract.runsPerBatch,
      resultLimit: hostContract.resultLimit,
      batchSizes: hostContract.batchSizes,
      rawEmbeddingBytes: scale * hostContract.dimension * 4,
      fixturePreparationMilliseconds: 2.0 + repetition * 0.1,
      rebuildLifecycle: hostContract.rebuildLifecycle,
      mutationLifecycle: hostContract.mutationLifecycle,
    },
    engines: [
      makeEngine(hostContract, 'accelerateExact', 200.0 + scaleIndex + repetition),
      makeEngine(hostContract, 'sqliteVecExact', 20.0 + scaleIndex + repetition),
    ],
    agreement: {
      comparisonCount: comparisons,
      expectedTopHitCount: expectedHits,
      topHitMatchCount: comparisons,
      exactRankMatchCount: comparisons,
      topKSetMatchCount: comparisons,
    },
  };
}

function makeReceipt(hostContract, profiles, profile, memoryGib, osMajor, processorCount, {complete = true} = {}) {
  const observations = [];
  for (let scaleIndex = 0; scaleIndex < hostContract.canonicalScales.length; scaleIndex += 1) {
    const scale = hostContract.canonicalScales[scaleIndex];
    for (let repetition = 0; repetition < 3; repetition += 1) {
      observations.push(
        makeObservation(hostContract, scale, scaleIndex, repetition, memoryGib, osMajor, processorCount),
      );
    }
  }
  if (!complete) {
    observations.pop();
  }
  return crossHost.hostMatrix.buildReceipt(
    observations,
    hostContract,
    profiles,
    profile,
    COMMIT,
    TOOLCHAIN,
    `2026-08-01T1${osMajor % 10}:00:00Z`,
  );
}

function makeReceipts(hostContract, profiles) {
  return [
    makeReceipt(hostContract, profiles, 'memory-8gb', 8, 26, 8),
    makeReceipt(hostContract, profiles, 'memory-16gb', 16, 26, 10),
    makeReceipt(hostContract, profiles, 'reference', 64, 26, 12),
  ];
}

function makeScorecard(receipts, {contract, hostContract, profiles}) {
  return crossHost.buildScorecard(receipts, contract, hostContract, profiles, {
    generatedAt: '2026-08-01T14:00:00Z',
  });
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'exact-path-mutation-cross-host-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function loadContractValue(value, hostContract) {
  return withTempDir(dir => {
    const filePath = join(dir, 'contract.json');
    writeFileSync(filePath, JSON.stringify(value));
    return crossHost.loadContract(filePath, hostContract);
  });
}

function runCli(inputPath) {
  return spawnSync(process.execPath, [SCRIPT, '--input', inputPath], {encoding: 'utf8'});
}

test('complete comparable matrix requires review and has no ratios', () => {
  const defaults = loadDefaults();
  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  const scorecard = makeScorecard(receipts, defaults);

  assert.equal(scorecard.schemaVersion, 1);
  assert.equal(scorecard.outcome, 'review-required');
  assert.equal(scorecard.crossHostReviewPolicyVersion, 'human-threshold-free-mutation-cross-host-review-v1');
  assert.deepEqual(scorecard.coverage.presentHostProfiles, ['memory-8gb', 'memory-16gb', 'reference']);
  assert.deepEqual(scorecard.coverage.presentOperatingSystemMajors, [26]);
  assert.equal(scorecard.comparability.sameSourceCommit, true);
  assert.equal(scorecard.comparability.sameToolchain, true);
  assert.ok(scorecard.profiles.every(row => row.state === 'review-required'));

  const encoded = JSON.stringify(scorecard);
  for (const forbidden of [
    'segmentID',
    'meetingID',
    'transcript',
    'queryVector',
    'modelIdentifier',
    'databasePath',
    'filePath',
    'rawError',
    'candidateToControl',
    'performanceRatio',
    'speedup',
    'minimumPerformanceImprovement',
    'maximumTimingP95ToP50Ratio',
  ]) {
    assert.ok(!encoded.includes(forbidden), `unexpected token: ${forbidden}`);
  }
  assert.deepEqual(
    crossHost.validateScorecardAgainstReceipts(
      scorecard,
      receipts,
      defaults.contract,
      defaults.hostContract,
      defaults.profiles,
    ),
    scorecard,
  );
});

test('missing profile coverage is blocked', () => {
  const defaults = loadDefaults();
  const scorecard = makeScorecard(makeReceipts(defaults.hostContract, defaults.profiles).slice(0, -1), defaults);
  assert.equal(scorecard.outcome, 'blocked');
  assert.deepEqual(scorecard.coverage.missingHostProfiles, ['reference']);
  assert.equal(scorecard.profiles.at(-1).state, 'missing');
  assert.deepEqual(scorecard.coverage.missingOperatingSystemMajors, []);
});

test('sequoia host receipt is rejected', () => {
  const defaults = loadDefaults();
  assert.throws(
    () => makeReceipt(defaults.hostContract, defaults.profiles, 'memory-8gb', 8, 15, 8),
    error => error instanceof crossHost.hostMatrix.MatrixError && /not a supported Tahoe host/.test(error.message),
  );

  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[0].host.operatingSystem = 'Version 15.7 (Build 24G222)';
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostMutationError && /supported Tahoe host/.test(error.message),
  );
});

test('source or toolchain mismatch is visible and blocked', () => {
  const defaults = loadDefaults();
  let receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts.at(-1).sourceCommit = 'd'.repeat(40);
  let scorecard = makeScorecard(receipts, defaults);
  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.comparability.sameSourceCommit, false);

  receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts.at(-1).toolchain = 'Apple Swift version 6.2.4 (swiftlang-6.2.4 clang-1700.6.4)';
  scorecard = makeScorecard(receipts, defaults);
  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.comparability.sameToolchain, false);
});

test('blocked host receipt blocks cross-host review', () => {
  const defaults = loadDefaults();
  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[1] = makeReceipt(defaults.hostContract, defaults.profiles, 'memory-16gb', 16, 26, 10, {
    complete: false,
  });

  const scorecard = makeScorecard(receipts, defaults);
  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.profiles[1].state, 'blocked');
});

test('tampered host receipt is malformed, not merely blocked', () => {
  const defaults = loadDefaults();
  let receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[0].profiles = [];
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostMutationError && /forbidden profiles/.test(error.message),
  );

  receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[0].scales[0].state = 'agreement-failed';
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostMutationError && /state is inconsistent/.test(error.message),
  );
});

test('duplicate receipt or profile is malformed', () => {
  const defaults = loadDefaults();
  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  assert.throws(
    () => makeScorecard([...receipts, structuredClone(receipts[0])], defaults),
    error => error instanceof crossHost.CrossHostMutationError && /repeats an identical receipt/.test(error.message),
  );

  const duplicateProfile = makeReceipt(defaults.hostContract, defaults.profiles, 'memory-8gb', 8, 26, 8);
  duplicateProfile.generatedAt = '2026-08-01T13:00:00Z';
  assert.throws(
    () => makeScorecard([...receipts, duplicateProfile], defaults),
    error => error instanceof crossHost.CrossHostMutationError && /repeats profile/.test(error.message),
  );
});

test('empty stream is a complete blocked scorecard', () => {
  const defaults = loadDefaults();
  const scorecard = makeScorecard([], defaults);
  assert.equal(scorecard.outcome, 'blocked');
  assert.deepEqual(scorecard.coverage.missingHostProfiles, ['memory-8gb', 'memory-16gb', 'reference']);
  assert.equal(scorecard.comparability.sameSourceCommit, false);
  assert.equal(scorecard.comparability.sameToolchain, false);
});

test('contract identity and coverage cannot be weakened', () => {
  const defaults = loadDefaults();
  let contract = structuredClone(defaults.contract);
  contract.requiredHostProfiles = ['memory-16gb'];
  assert.throws(
    () => loadContractValue(contract, defaults.hostContract),
    error => error instanceof crossHost.CrossHostMutationError && /profiles are not supported/.test(error.message),
  );

  contract = structuredClone(defaults.contract);
  contract.hostReviewPolicyVersion = 'automatic-pass-v1';
  assert.throws(
    () => loadContractValue(contract, defaults.hostContract),
    error => error instanceof crossHost.CrossHostMutationError
      && /host review policy is inconsistent/.test(error.message),
  );

  contract = structuredClone(defaults.contract);
  contract.minimumPerformanceImprovement = 0.3;
  assert.throws(
    () => loadContractValue(contract, defaults.hostContract),
    error => error instanceof crossHost.CrossHostMutationError
      && /forbidden minimumPerformanceImprovement/.test(error.message),
  );
});

test('scorecard timestamp must be real utc', () => {
  const defaults = loadDefaults();
  assert.throws(
    () => crossHost.buildScorecard(
      makeReceipts(defaults.hostContract, defaults.profiles),
      defaults.contract,
      defaults.hostContract,
      defaults.profiles,
      {generatedAt: '2026-99-01T00:00:00Z'},
    ),
    error => error instanceof crossHost.CrossHostMutationError && /UTC timestamp/.test(error.message),
  );
});

test('scorecard recomputes exactly and rejects tampering', () => {
  const defaults = loadDefaults();
  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  const originalReceipts = structuredClone(receipts);
  const scorecard = makeScorecard(receipts, defaults);
  scorecard.profiles[0].host.processorCount += 1;
  scorecard.profiles[0].scales[0].fixturePreparationMilliseconds.p50 += 1;
  scorecard.profiles[0].scales[0].engines[0].fullRebuildMilliseconds.p50 += 1;

  assert.deepEqual(receipts, originalReceipts);

  assert.throws(
    () => crossHost.validateScorecardAgainstReceipts(
      scorecard,
      receipts,
      defaults.contract,
      defaults.hostContract,
      defaults.profiles,
    ),
    error => error instanceof crossHost.CrossHostMutationError && /does not exactly match/.test(error.message),
  );
});

test('duplicate json keys are rejected before validation', () => {
  assert.throws(
    () => crossHost.parseReceipts('{"schemaVersion":1,"schemaVersion":1}\n'),
    error => error instanceof crossHost.CrossHostMutationError && /duplicate JSON key/.test(error.message),
  );
});

test('cli exit codes distinguish review, blocked and malformed', () => {
  const defaults = loadDefaults();
  withTempDir(dir => {
    const filePath = join(dir, 'receipts.jsonl');
    const receipts = makeReceipts(defaults.hostContract, defaults.profiles);

    writeFileSync(filePath, receipts.map(item => `${JSON.stringify(item)}\n`).join(''));
    const review = runCli(filePath);
    assert.equal(review.status, 0);
    assert.equal(JSON.parse(review.stdout).outcome, 'review-required');

    writeFileSync(filePath, receipts.slice(0, -1).map(item => `${JSON.stringify(item)}\n`).join(''));
    const blocked = runCli(filePath);
    assert.equal(blocked.status, 1);
    assert.equal(JSON.parse(blocked.stdout).outcome, 'blocked');

    writeFileSync(filePath, '{"schemaVersion":1,"schemaVersion":1}\n');
    const malformed = runCli(filePath);
    assert.equal(malformed.status, 2);
    assert.equal(malformed.stdout, '');
    assert.match(malformed.stderr, /duplicate JSON key/);
  });
});
