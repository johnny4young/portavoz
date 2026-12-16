import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import {test} from 'node:test';
import {fileURLToPath} from 'node:url';
import * as matrix from './exact_path_matrix.mjs';

const SCRIPT = resolve(dirname(fileURLToPath(import.meta.url)), 'exact_path_matrix.mjs');
const COMMIT = 'a'.repeat(40);
const TOOLCHAIN = 'Apple Swift version 6.2.3 (swiftlang-6.2.3.1.4 clang-1700.6.3.2)';

function loadDefaults() {
  return {
    contract: matrix.loadContract(matrix.DEFAULT_CONTRACT),
    profiles: matrix.loadProfiles(matrix.DEFAULT_RESOURCE_CONTRACT),
  };
}

function makeEngine(contract, name, build, query) {
  return {
    engine: name,
    buildMilliseconds: build,
    queryWallMilliseconds: {
      sampleCount: contract.queryCount * contract.runsPerQuery,
      p50Milliseconds: query,
      p95Milliseconds: query * 1.1,
      maximumMilliseconds: query * 1.2,
    },
    resultCount: contract.resultLimit,
  };
}

function makeObservation(contract, scale, scaleIndex, repetition) {
  const queryBase = 10.0 + scaleIndex * 2.0 + repetition * 0.1;
  const candidateBase = 12.0 + scaleIndex * 3.0 + repetition * 0.1;
  const comparisonCount = contract.queryCount * contract.runsPerQuery;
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
      queryCount: contract.queryCount,
      runsPerQuery: contract.runsPerQuery,
      resultLimit: contract.resultLimit,
      rawEmbeddingBytes: scale * contract.dimension * 4,
      controlDatabaseBytes: scale * 2_200 + repetition * 4_096,
      fixturePreparationMilliseconds: 20.0 + repetition,
      buildOrder: matrix.BUILD_ORDER,
    },
    engines: [
      makeEngine(contract, 'accelerateExact', 100.0 + repetition, queryBase),
      makeEngine(contract, 'sqliteVecExact', 80.0 + repetition, candidateBase),
    ],
    agreement: {
      comparisonCount,
      expectedTopHitCount: comparisonCount,
      topHitMatchCount: comparisonCount,
      exactRankMatchCount: comparisonCount,
      overlapAtKCount: comparisonCount * contract.resultLimit,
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
  return matrix.buildReceipt(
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
  const dir = mkdtempSync(join(tmpdir(), 'exact-path-matrix-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('complete stable matrix passes and emits only aggregates', () => {
  const {contract, profiles} = loadDefaults();
  const receipt = makeReceipt(makeObservations(contract), contract, profiles);

  assert.equal(receipt.schemaVersion, 2);
  assert.equal(receipt.outcome, 'pass');
  assert.equal(receipt.hostProfile, 'memory-16gb');
  assert.deepEqual(
    receipt.scales.map(row => row.corpusSize),
    [1_000, 10_000, 50_000, 100_000],
  );
  assert.ok(receipt.scales.every(row => row.state === 'pass'));
  const first = receipt.scales[0];
  assert.equal(first.observationCount, 3);
  assert.equal(first.engines[0].engine, 'accelerateExact');
  assert.equal(first.engines[1].engine, 'sqliteVecExact');
  assert.ok(first.engines[0].maximumWithinObservationTimingP95ToP50Ratio <= 1.25);
  assert.equal(first.agreement.comparisonCount, 120);
  assert.equal(first.agreement.overlapAtKCount, 1_200);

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
  ]) {
    assert.ok(!encoded.includes(forbidden), `unexpected token: ${forbidden}`);
  }
  assert.deepEqual(matrix.validateHostReceipt(receipt, contract, profiles), receipt);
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
  assert.equal(last.agreement, null);
});

test('unstable query or build timing blocks the scale', () => {
  const {contract, profiles} = loadDefaults();
  const observations = makeObservations(contract);
  observations[0].engines[0].queryWallMilliseconds.p95Milliseconds = 20.0;
  observations[0].engines[0].queryWallMilliseconds.maximumMilliseconds = 20.0;

  const receipt = makeReceipt(observations, contract, profiles);
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.scales[0].state, 'unstable');
  assert.ok(receipt.scales[0].engines[0].maximumWithinObservationTimingP95ToP50Ratio > 1.25);
  matrix.validateHostReceipt(receipt, contract, profiles);
});

test('host receipt rejects tampered state and unbounded numeric output', () => {
  const {contract, profiles} = loadDefaults();
  let receipt = makeReceipt(makeObservations(contract), contract, profiles);
  receipt.scales[0].state = 'unstable';
  assert.throws(
    () => matrix.validateHostReceipt(receipt, contract, profiles),
    error => error instanceof matrix.MatrixError && /state is inconsistent/.test(error.message),
  );

  receipt = makeReceipt(makeObservations(contract), contract, profiles);
  receipt.scales[0].engines[0].maximumWithinObservationTimingP95ToP50Ratio = 1.0;
  assert.throws(
    () => matrix.validateHostReceipt(receipt, contract, profiles),
    error => error instanceof matrix.MatrixError && /aggregate lower bound/.test(error.message),
  );

  const observations = makeObservations(contract);
  observations[0].engines[0].queryWallMilliseconds.p50Milliseconds = 0.0;
  receipt = makeReceipt(observations, contract, profiles);
  assert.equal(receipt.scales[0].engines[0].maximumWithinObservationTimingP95ToP50Ratio, null);
  assert.ok(!JSON.stringify(receipt).includes('Infinity'));
  matrix.validateHostReceipt(receipt, contract, profiles);
});

test('lower rank drift remains visible without invalidating same top-k', () => {
  const {contract, profiles} = loadDefaults();
  const observations = makeObservations(contract);
  observations[0].agreement.exactRankMatchCount = 39;

  const receipt = makeReceipt(observations, contract, profiles);
  assert.equal(receipt.outcome, 'pass');
  assert.equal(receipt.scales[0].state, 'pass');
  assert.equal(receipt.scales[0].agreement.exactRankMatchCount, 119);
});

test('top-hit or top-k set disagreement blocks the scale', () => {
  const {contract, profiles} = loadDefaults();
  const observations = makeObservations(contract);
  observations[0].agreement.overlapAtKCount -= 1;

  const receipt = makeReceipt(observations, contract, profiles);
  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.scales[0].state, 'agreement-failed');
});

test('unknown content fields and nonfinite numbers fail closed', () => {
  const {contract, profiles} = loadDefaults();
  let observations = makeObservations(contract);
  observations[0].meetingTitle = 'private meeting';
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /forbidden meetingTitle/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].engines[0].buildMilliseconds = Number.NaN;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /must be finite/.test(error.message),
  );
});

test('configuration, engine order and counts fail closed', () => {
  const {contract, profiles} = loadDefaults();
  let observations = makeObservations(contract);
  observations[0].configuration.runsPerQuery = 3;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /runsPerQuery/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].engines.reverse();
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /canonical order/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].engines[0].queryWallMilliseconds.sampleCount = 39;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /sampleCount/.test(error.message),
  );
});

test('integer fields reject boolean and fractional spellings', () => {
  const {contract, profiles} = loadDefaults();
  let observations = makeObservations(contract);
  observations[0].schemaVersion = true;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /schemaVersion/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].configuration.dimension = 512.5;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /dimension/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[0].agreement.comparisonCount = 40.5;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /comparisonCount/.test(error.message),
  );
});

test('mixed host, wrong profile and duplicate observation fail closed', () => {
  const {contract, profiles} = loadDefaults();
  let observations = makeObservations(contract);
  observations.at(-1).host.processorCount = 12;
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /different hosts/.test(error.message),
  );

  assert.throws(
    () => matrix.buildReceipt(
      makeObservations(contract),
      contract,
      profiles,
      'memory-8gb',
      COMMIT,
      TOOLCHAIN,
    ),
    error => error instanceof matrix.MatrixError && /does not match host profile/.test(error.message),
  );

  observations = makeObservations(contract);
  observations[1] = structuredClone(observations[0]);
  assert.throws(
    () => makeReceipt(observations, contract, profiles),
    error => error instanceof matrix.MatrixError && /repeats an identical/.test(error.message),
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
    error => error instanceof matrix.MatrixError && /not a supported Tahoe host/.test(error.message),
  );

  withTempDir(dir => {
    const filePath = join(dir, 'contract.json');
    const raw = JSON.parse(readFileSync(matrix.DEFAULT_CONTRACT, 'utf8'));
    assert.deepEqual(raw.supportedOperatingSystemMajors, [26]);
    raw.supportedOperatingSystemMajors = [15, 26];
    writeFileSync(filePath, JSON.stringify(raw));
    assert.throws(
      () => matrix.loadContract(filePath),
      error => error instanceof matrix.MatrixError && /operating-system matrix/.test(error.message),
    );
  });
});

test('duplicate json keys are rejected before validation', () => {
  withTempDir(dir => {
    const filePath = join(dir, 'observations.jsonl');
    writeFileSync(filePath, '{"schemaVersion":1,"schemaVersion":1}\n');
    assert.throws(
      () => matrix.readObservations(filePath),
      error => error instanceof matrix.MatrixError && /duplicate JSON key/.test(error.message),
    );
  });
});

test('resource profiles require the shared schema four contract', () => {
  const {profiles} = loadDefaults();
  assert.deepEqual(
    new Set(Object.keys(profiles)),
    new Set(['memory-8gb', 'memory-16gb', 'reference']),
  );
  const source = JSON.parse(readFileSync(matrix.DEFAULT_RESOURCE_CONTRACT, 'utf8'));
  withTempDir(dir => {
    const filePath = join(dir, 'resource-contract.json');

    const stale = structuredClone(source);
    stale.schemaVersion = 3;
    writeFileSync(filePath, JSON.stringify(stale));
    assert.throws(
      () => matrix.loadProfiles(filePath),
      error => error instanceof matrix.MatrixError && /schemaVersion must be 4/.test(error.message),
    );

    const unsupported = structuredClone(source);
    unsupported.preparations[0].marker = 'stale-marker\n';
    writeFileSync(filePath, JSON.stringify(unsupported));
    assert.throws(
      () => matrix.loadProfiles(filePath),
      error => error instanceof matrix.MatrixError && /supported preparation/.test(error.message),
    );
  });
});

test('direct empty input and invalid timestamp fail closed', () => {
  const {contract, profiles} = loadDefaults();
  assert.throws(
    () => makeReceipt([], contract, profiles),
    error => error instanceof matrix.MatrixError && /observation stream is empty/.test(error.message),
  );

  assert.throws(
    () => matrix.buildReceipt(
      makeObservations(contract),
      contract,
      profiles,
      'memory-16gb',
      COMMIT,
      TOOLCHAIN,
      '2026-99-01T00:00:00Z',
    ),
    error => error instanceof matrix.MatrixError && /UTC timestamp/.test(error.message),
  );
});

test('cli exit codes distinguish pass, blocked and malformed', () => {
  const {contract} = loadDefaults();
  withTempDir(dir => {
    const filePath = join(dir, 'observations.jsonl');
    const observations = makeObservations(contract);

    writeFileSync(filePath, observations.map(item => `${JSON.stringify(item)}\n`).join(''));
    const passing = runCli(filePath);
    assert.equal(passing.status, 0);
    assert.equal(JSON.parse(passing.stdout).outcome, 'pass');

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
