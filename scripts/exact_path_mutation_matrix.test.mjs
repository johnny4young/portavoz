import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import {test} from 'node:test';
import {fileURLToPath} from 'node:url';
import * as mutationMatrix from './exact_path_mutation_matrix.mjs';

const SCRIPT = resolve(dirname(fileURLToPath(import.meta.url)), 'exact_path_mutation_matrix.mjs');
const COMMIT = 'b'.repeat(40);
const TOOLCHAIN = 'Apple Swift version 6.2.3 (swiftlang-6.2.3.1.4 clang-1700.6.3.2)';

function loadDefaults() {
  return {
    contract: mutationMatrix.loadContract(mutationMatrix.DEFAULT_CONTRACT),
    profiles: mutationMatrix.foundation.loadProfiles(mutationMatrix.DEFAULT_RESOURCE_CONTRACT),
  };
}

function makeEngine(contract, name, rebuild) {
  const mutations = [];
  for (let batchIndex = 0; batchIndex < contract.batchSizes.length; batchIndex += 1) {
    const batchSize = contract.batchSizes[batchIndex];
    for (let operationIndex = 0; operationIndex < mutationMatrix.OPERATION_ORDER.length; operationIndex += 1) {
      const operation = mutationMatrix.OPERATION_ORDER[operationIndex];
      const base = rebuild / 100 + batchIndex + operationIndex * 0.1;
      mutations.push({
        operation,
        batchSize,
        wallMilliseconds: {
          sampleCount: contract.runsPerBatch,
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

function makeObservation(contract, scale, scaleIndex, repetition) {
  const [comparisons, expectedHits] = mutationMatrix.expectedAgreement(contract);
  return {
    schemaVersion: 1,
    fixtureVersion: contract.fixtureVersion,
    measurementPolicyVersion: contract.measurementPolicyVersion,
    buildConfiguration: 'release',
    host: {
      operatingSystem: 'Version 26.0 (Build 25A123)',
      architecture: 'arm64',
      processorCount: 10,
      physicalMemoryBytes: 16 * 1024 ** 3,
    },
    configuration: {
      corpusSize: scale,
      dimension: contract.dimension,
      runsPerBatch: contract.runsPerBatch,
      resultLimit: contract.resultLimit,
      batchSizes: contract.batchSizes,
      rawEmbeddingBytes: scale * contract.dimension * 4,
      fixturePreparationMilliseconds: 2.0 + repetition * 0.1,
      rebuildLifecycle: contract.rebuildLifecycle,
      mutationLifecycle: contract.mutationLifecycle,
    },
    engines: [
      makeEngine(contract, 'accelerateExact', 200.0 + scaleIndex + repetition),
      makeEngine(contract, 'sqliteVecExact', 20.0 + scaleIndex + repetition),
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

function makeObservations(contract) {
  const result = [];
  for (let scaleIndex = 0; scaleIndex < contract.canonicalScales.length; scaleIndex += 1) {
    const scale = contract.canonicalScales[scaleIndex];
    for (let repetition = 0; repetition < 3; repetition += 1) {
      result.push(makeObservation(contract, scale, scaleIndex, repetition));
    }
  }
  return result;
}

function makeReceipt(observations, contract, profiles) {
  return mutationMatrix.buildReceipt(
    observations,
    contract,
    profiles,
    'memory-16gb',
    COMMIT,
    TOOLCHAIN,
    '2026-08-01T12:00:00Z',
  );
}

function runCli(inputPath) {
  return spawnSync(
    process.execPath,
    [
      SCRIPT,
      '--input',
      inputPath,
      '--profile',
      'memory-16gb',
      '--commit',
      COMMIT,
      '--toolchain',
      TOOLCHAIN,
    ],
    {encoding: 'utf8'},
  );
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'exact-path-mutation-matrix-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('complete matrix requires review and remains content-free', () => {
  const {contract, profiles} = loadDefaults();
  const receipt = makeReceipt(makeObservations(contract), contract, profiles);

  assert.equal(receipt.schemaVersion, 1);
  assert.equal(receipt.outcome, 'review-required');
  assert.equal(receipt.reviewPolicyVersion, 'human-threshold-free-mutation-review-v1');
  assert.equal(receipt.hostProfile, 'memory-16gb');
  assert.ok(receipt.scales.every(scale => scale.state === 'review-required'));
  const first = receipt.scales[0];
  assert.equal(first.observationCount, 3);
  assert.equal(first.agreement.comparisonCount, 138);
  assert.equal(first.agreement.expectedTopHitCount, 93);
  assert.equal(first.engines[0].engine, 'accelerateExact');
  assert.equal(first.engines[1].engine, 'sqliteVecExact');
  assert.equal(first.engines[0].mutations.length, contract.batchSizes.length * 3);

  const encoded = JSON.stringify(receipt);
  for (const forbidden of [
    'segmentID',
    'meetingID',
    'transcript',
    'queryVector',
    'modelIdentifier',
    'databasePath',
    'filePath',
    'rawError',
    'operatorNotes',
    'candidateToControl',
    'performanceRatio',
    'speedup',
  ]) {
    assert.ok(!encoded.includes(forbidden), `unexpected token: ${forbidden}`);
  }
  assert.deepEqual(mutationMatrix.validateHostReceipt(receipt, contract, profiles), receipt);
});

test('contract has no performance threshold', () => {
  const {contract} = loadDefaults();
  assert.equal(Object.prototype.hasOwnProperty.call(contract, 'maximumTimingP95ToP50Ratio'), false);
  assert.equal(Object.prototype.hasOwnProperty.call(contract, 'minimumPerformanceImprovement'), false);
  assert.equal(contract.reviewPolicyVersion, 'human-threshold-free-mutation-review-v1');
});

test('missing scale is a complete blocked receipt', () => {
  const {contract, profiles} = loadDefaults();
  const observations = makeObservations(contract);
  observations.pop();

  const receipt = makeReceipt(observations, contract, profiles);
  assert.equal(receipt.outcome, 'blocked');
  const last = receipt.scales.at(-1);
  assert.equal(last.state, 'incomplete');
  assert.equal(last.observationCount, 2);
  assert.deepEqual(last.engines, []);
  assert.equal(last.agreement, null);
});

test('timing variability remains visible without automatic verdict', () => {
  const {contract, profiles} = loadDefaults();
  const observations = makeObservations(contract);
  const distribution = observations[0].engines[0].mutations[0].wallMilliseconds;
  distribution.p50Milliseconds = 1.0;
  distribution.p95Milliseconds = 1000.0;
  distribution.maximumMilliseconds = 1000.0;

  const receipt = makeReceipt(observations, contract, profiles);
  assert.equal(receipt.outcome, 'review-required');
  const ratios = receipt.scales[0].engines[0].mutations[0].wallMilliseconds.withinObservationP95ToP50Ratio;
  assert.equal(ratios.maximum, 1000.0);
});

test('top-hit or top-k disagreement blocks the scale', () => {
  const {contract, profiles} = loadDefaults();
  const observations = makeObservations(contract);
  observations[0].agreement.topKSetMatchCount -= 1;

  const receipt = makeReceipt(observations, contract, profiles);
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.scales[0].state, 'agreement-failed');
});

test('lower rank drift remains reviewable', () => {
  const {contract, profiles} = loadDefaults();
  const observations = makeObservations(contract);
  observations[0].agreement.exactRankMatchCount -= 1;

  const receipt = makeReceipt(observations, contract, profiles);
  assert.equal(receipt.outcome, 'review-required');
  assert.equal(receipt.scales[0].state, 'review-required');
  assert.equal(receipt.scales[0].agreement.exactRankMatchCount, 137);
});

test('unknown content fields and nonfinite numbers fail closed', () => {
  const {contract, profiles} = loadDefaults();
  let observations = makeObservations(contract);
  observations[0].meetingTitle = 'private meeting';
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /forbidden meetingTitle/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].engines[0].fullRebuildMilliseconds = Number.NaN;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /must be finite/.test(error.message),
  );
});

test('configuration, engine order and counts fail closed', () => {
  const {contract, profiles} = loadDefaults();
  let observations = makeObservations(contract);
  observations[0].configuration.runsPerBatch = 3;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /runsPerBatch/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].engines.reverse();
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /canonical order/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].engines[0].mutations[0].wallMilliseconds.sampleCount = 4;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /sampleCount/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].configuration.mutationLifecycle = 'mislabelled';
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /mutationLifecycle/.test(error.message),
  );
});

test('integer fields reject boolean and fractional spellings', () => {
  const {contract, profiles} = loadDefaults();
  let observations = makeObservations(contract);
  observations[0].schemaVersion = true;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /schemaVersion/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].configuration.dimension = 512.5;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /dimension/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].agreement.comparisonCount = 46.5;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /comparisonCount/.test(error.message),
  );
});

test('mixed host, wrong profile and duplicate observation fail closed', () => {
  const {contract, profiles} = loadDefaults();
  let observations = makeObservations(contract);
  observations.at(-1).host.processorCount = 12;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /different hosts/.test(error.message),
  );

  assert.throws(
    () => mutationMatrix.buildReceipt(
      makeObservations(contract),
      contract,
      profiles,
      'memory-8gb',
      COMMIT,
      TOOLCHAIN,
    ),
    error => error instanceof mutationMatrix.MatrixError && /does not match host profile/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[1] = structuredClone(observations[0]);
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /repeats an identical/.test(error.message),
  );

  observations = makeObservations(contract);
  observations.push(structuredClone(observations[0]));
  observations.at(-1).configuration.fixturePreparationMilliseconds += 1;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /excess observations/.test(error.message),
  );
});

test('sequoia host and sequoia contract are rejected', () => {
  const {contract, profiles} = loadDefaults();
  const observations = makeObservations(contract);
  for (const observation of observations) {
    observation.host.operatingSystem = 'Version 15.7 (Build 24G222)';
  }
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /not a supported Tahoe host/.test(error.message),
  );

  withTempDir(dir => {
    const filePath = join(dir, 'contract.json');
    const raw = JSON.parse(readFileSync(mutationMatrix.DEFAULT_CONTRACT, 'utf8'));
    assert.deepEqual(raw.supportedOperatingSystemMajors, [26]);
    raw.supportedOperatingSystemMajors = [15, 26];
    writeFileSync(filePath, JSON.stringify(raw));
    assert.throws(
      () => mutationMatrix.loadContract(filePath),
      error => error instanceof mutationMatrix.MatrixError && /operating-system matrix/.test(error.message),
    );
  });
});

test('receipt rejects tampered state and ratio shape', () => {
  const {contract, profiles} = loadDefaults();
  let receipt = makeReceipt(makeObservations(contract), contract, profiles);
  receipt.scales[0].state = 'agreement-failed';
  assert.throws(
    () => mutationMatrix.validateHostReceipt(receipt, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /state is inconsistent/.test(error.message),
  );

  receipt = makeReceipt(makeObservations(contract), contract, profiles);
  receipt.scales[0].state = [];
  assert.throws(
    () => mutationMatrix.validateHostReceipt(receipt, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /bounded string/.test(error.message),
  );

  receipt = makeReceipt(makeObservations(contract), contract, profiles);
  const ratios = receipt.scales[0].engines[0].mutations[0].wallMilliseconds.withinObservationP95ToP50Ratio;
  ratios.p50 = 0.5;
  assert.throws(
    () => mutationMatrix.validateHostReceipt(receipt, contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /finite and >= 1/.test(error.message),
  );
});

test('duplicate json keys, empty input and timestamp fail closed', () => {
  const {contract, profiles} = loadDefaults();
  withTempDir(dir => {
    const filePath = join(dir, 'observations.jsonl');
    writeFileSync(filePath, '{"schemaVersion":1,"schemaVersion":1}\n');
    assert.throws(
      () => mutationMatrix.foundation.readObservations(filePath),
      error => error instanceof mutationMatrix.MatrixError && /duplicate JSON key/.test(error.message),
    );
  });

  assert.throws(
    () => makeReceipt([], contract, profiles),
    error => error instanceof mutationMatrix.MatrixError && /stream is empty/.test(error.message),
  );

  assert.throws(
    () => mutationMatrix.buildReceipt(
      makeObservations(contract),
      contract,
      profiles,
      'memory-16gb',
      COMMIT,
      TOOLCHAIN,
      '2026-99-01T00:00:00Z',
    ),
    error => error instanceof mutationMatrix.MatrixError && /UTC timestamp/.test(error.message),
  );

  assert.throws(
    () => mutationMatrix.buildReceipt(
      makeObservations(contract),
      contract,
      profiles,
      'memory-16gb',
      123,
      TOOLCHAIN,
    ),
    error => error instanceof mutationMatrix.MatrixError && /source commit/.test(error.message),
  );

  assert.throws(
    () => mutationMatrix.buildReceipt(
      makeObservations(contract),
      contract,
      profiles,
      'memory-16gb',
      COMMIT,
      123,
    ),
    error => error instanceof mutationMatrix.MatrixError && /toolchain/.test(error.message),
  );
});

test('cli exit codes distinguish review, blocked and malformed', () => {
  const {contract} = loadDefaults();
  withTempDir(dir => {
    const filePath = join(dir, 'observations.jsonl');
    const observations = makeObservations(contract);

    writeFileSync(filePath, observations.map(item => `${JSON.stringify(item)}\n`).join(''));
    const review = runCli(filePath);
    assert.equal(review.status, 0);
    assert.equal(JSON.parse(review.stdout).outcome, 'review-required');

    writeFileSync(filePath, observations.slice(0, -1).map(item => `${JSON.stringify(item)}\n`).join(''));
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
