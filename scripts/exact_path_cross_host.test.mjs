import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import {test} from 'node:test';
import {fileURLToPath} from 'node:url';
import * as crossHost from './exact_path_cross_host.mjs';
import * as hostMatrix from './exact_path_matrix.mjs';

const SCRIPT = resolve(dirname(fileURLToPath(import.meta.url)), 'exact_path_cross_host.mjs');
const COMMIT = 'a'.repeat(40);
const TOOLCHAIN = 'Apple Swift version 6.2.3 (swiftlang-6.2.3.1.4 clang-1700.6.3.2)';
const MEMORY = {
  'memory-8gb': 8 * 1024 ** 3,
  'memory-16gb': 16 * 1024 ** 3,
  reference: 36 * 1024 ** 3,
};

function loadDefaults() {
  const hostContract = hostMatrix.loadContract(hostMatrix.DEFAULT_CONTRACT);
  const profiles = hostMatrix.loadProfiles(hostMatrix.DEFAULT_RESOURCE_CONTRACT);
  const contract = crossHost.loadContract(crossHost.DEFAULT_CONTRACT, hostContract);
  return {hostContract, profiles, contract};
}

function makeObservations(hostContract, profile, osMajor) {
  const result = [];
  const comparisonCount = hostContract.queryCount * hostContract.runsPerQuery;
  for (let scaleIndex = 0; scaleIndex < hostContract.canonicalScales.length; scaleIndex += 1) {
    const scale = hostContract.canonicalScales[scaleIndex];
    for (let repetition = 0; repetition < 3; repetition += 1) {
      const queryBase = 10.0 + scaleIndex * 2.0 + repetition * 0.1;
      const candidateBase = 12.0 + scaleIndex * 3.0 + repetition * 0.1;
      result.push({
        schemaVersion: 1,
        fixtureVersion: hostContract.fixtureVersion,
        measurementPolicyVersion: hostContract.measurementPolicyVersion,
        buildConfiguration: 'release',
        host: {
          operatingSystem: `Version ${osMajor}.1 (Build 25A123)`,
          architecture: 'arm64',
          processorCount: 10,
          physicalMemoryBytes: MEMORY[profile],
        },
        configuration: {
          corpusSize: scale,
          dimension: hostContract.dimension,
          queryCount: hostContract.queryCount,
          runsPerQuery: hostContract.runsPerQuery,
          resultLimit: hostContract.resultLimit,
          rawEmbeddingBytes: scale * hostContract.dimension * 4,
          controlDatabaseBytes: scale * 2_200 + repetition * 4_096,
          fixturePreparationMilliseconds: 20.0 + repetition,
          buildOrder: hostMatrix.BUILD_ORDER,
        },
        engines: [
          {
            engine: 'accelerateExact',
            buildMilliseconds: 100.0 + repetition,
            queryWallMilliseconds: {
              sampleCount: comparisonCount,
              p50Milliseconds: queryBase,
              p95Milliseconds: queryBase * 1.1,
              maximumMilliseconds: queryBase * 1.2,
            },
            resultCount: hostContract.resultLimit,
          },
          {
            engine: 'sqliteVecExact',
            buildMilliseconds: 80.0 + repetition,
            queryWallMilliseconds: {
              sampleCount: comparisonCount,
              p50Milliseconds: candidateBase,
              p95Milliseconds: candidateBase * 1.1,
              maximumMilliseconds: candidateBase * 1.2,
            },
            resultCount: hostContract.resultLimit,
          },
        ],
        agreement: {
          comparisonCount,
          expectedTopHitCount: comparisonCount,
          topHitMatchCount: comparisonCount,
          exactRankMatchCount: comparisonCount,
          overlapAtKCount: comparisonCount * hostContract.resultLimit,
        },
      });
    }
  }
  return result;
}

function makeReceipt(
  hostContract,
  profiles,
  profile,
  osMajor,
  {commit = COMMIT, toolchain = TOOLCHAIN, agreementFailure = false, zeroControlTiming = false} = {},
) {
  const observations = makeObservations(hostContract, profile, osMajor);
  if (agreementFailure) {
    observations[0].agreement.overlapAtKCount -= 1;
  }
  if (zeroControlTiming) {
    for (const observation of observations) {
      Object.assign(observation.engines[0].queryWallMilliseconds, {
        p50Milliseconds: 0.0,
        p95Milliseconds: 0.0,
        maximumMilliseconds: 0.0,
      });
    }
  }
  return hostMatrix.buildReceipt(
    observations,
    hostContract,
    profiles,
    profile,
    commit,
    toolchain,
    '2026-08-01T12:00:00Z',
  );
}

function makeReceipts(hostContract, profiles, osMajors = [26, 26, 26]) {
  return [
    makeReceipt(hostContract, profiles, 'memory-8gb', osMajors[0]),
    makeReceipt(hostContract, profiles, 'memory-16gb', osMajors[1]),
    makeReceipt(hostContract, profiles, 'reference', osMajors[2]),
  ];
}

function makeScorecard(receipts, {contract, hostContract, profiles}) {
  return crossHost.buildScorecard(receipts, contract, hostContract, profiles, '2026-08-01T13:00:00Z');
}

function runCli(inputPath) {
  return spawnSync(process.execPath, [SCRIPT, '--input', inputPath], {encoding: 'utf8'});
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'exact-path-cross-host-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('complete comparable three-profile tahoe matrix passes', () => {
  const defaults = loadDefaults();
  const scorecard = makeScorecard(makeReceipts(defaults.hostContract, defaults.profiles), defaults);

  assert.equal(scorecard.outcome, 'pass');
  assert.deepEqual(scorecard.coverage.missingHostProfiles, []);
  assert.deepEqual(scorecard.coverage.presentOperatingSystemMajors, [26]);
  assert.equal(scorecard.comparability.sameSourceCommit, true);
  assert.equal(scorecard.comparability.sameToolchain, true);
  assert.equal(scorecard.comparisonPolicyVersion, 'within-host-query-p50-p95-ratio-v1');
  assert.deepEqual(scorecard.profiles.map(row => row.state), ['pass', 'pass', 'pass']);
  const firstScale = scorecard.profiles[0].scales[0];
  assert.ok(firstScale.candidateToControlQueryP50Ratio > 0);
  assert.equal(firstScale.exactRankAgreementRate, 1.0);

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
    'operatorNotes',
  ]) {
    assert.ok(!encoded.includes(forbidden), `unexpected token: ${forbidden}`);
  }
});

test('missing profile coverage produces blocked scorecard', () => {
  const defaults = loadDefaults();
  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  const missingProfile = makeScorecard(receipts.slice(0, -1), defaults);

  assert.equal(missingProfile.outcome, 'blocked');
  assert.deepEqual(missingProfile.coverage.missingHostProfiles, ['reference']);
  assert.equal(missingProfile.profiles.at(-1).state, 'missing');
  assert.deepEqual(missingProfile.coverage.missingOperatingSystemMajors, []);
});

test('sequoia host receipt is rejected', () => {
  const defaults = loadDefaults();
  assert.throws(
    () => makeReceipt(defaults.hostContract, defaults.profiles, 'memory-8gb', 15),
    error => error instanceof hostMatrix.MatrixError && /not a supported Tahoe host/.test(error.message),
  );

  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[0].host.operatingSystem = 'Version 15.7 (Build 24G222)';
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostError && /supported Tahoe host/.test(error.message),
  );
});

test('source or toolchain mismatch is visible and blocks comparison', () => {
  const defaults = loadDefaults();
  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[2] = makeReceipt(defaults.hostContract, defaults.profiles, 'reference', 26, {
    commit: 'b'.repeat(40),
    toolchain: 'Apple Swift version 6.3.0 (swiftlang-6.3.0.1 clang-1800.1)',
  });

  const scorecard = makeScorecard(receipts, defaults);
  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.comparability.sameSourceCommit, false);
  assert.equal(scorecard.comparability.sameToolchain, false);
  assert.equal(scorecard.comparability.sourceCommits.length, 2);
  assert.equal(scorecard.comparability.toolchains.length, 2);
});

test('valid blocked host receipt blocks without becoming malformed', () => {
  const defaults = loadDefaults();
  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[1] = makeReceipt(defaults.hostContract, defaults.profiles, 'memory-16gb', 26, {
    agreementFailure: true,
  });

  const scorecard = makeScorecard(receipts, defaults);
  assert.equal(scorecard.outcome, 'blocked');
  const profile = scorecard.profiles[1];
  assert.equal(profile.state, 'blocked');
  assert.equal(profile.scales[0].state, 'agreement-failed');
  assert.ok(profile.scales[0].candidateToControlQueryP50Ratio > 0);
});

test('zero control timing is not reported as equal performance', () => {
  const defaults = loadDefaults();
  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[0] = makeReceipt(defaults.hostContract, defaults.profiles, 'memory-8gb', 26, {
    zeroControlTiming: true,
  });

  const scorecard = makeScorecard(receipts, defaults);
  assert.equal(scorecard.outcome, 'blocked');
  const profile = scorecard.profiles[0];
  assert.equal(profile.state, 'not-comparable');
  assert.equal(profile.scales[0].state, 'not-comparable');
  assert.equal(profile.scales[0].candidateToControlQueryP50Ratio, null);
});

test('tampered receipt payload and state fail closed', () => {
  const defaults = loadDefaults();

  let receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[0].meetingTitle = 'private meeting';
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostError && /forbidden meetingTitle/.test(error.message),
  );

  receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[0].outcome = 'blocked';
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostError && /outcome is inconsistent/.test(error.message),
  );

  receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[0].generatedAt = '2026-99-01T00:00:00Z';
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostError && /UTC timestamp/.test(error.message),
  );

  receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[0].scales[0].engines[0].maximumWithinObservationTimingP95ToP50Ratio = true;
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostError && /must be numeric/.test(error.message),
  );

  receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  Object.assign(receipts[0].scales[0].engines[0].queryWallMilliseconds.p50Observation, {
    p50: 100.0,
    p95: 101.0,
    maximum: 102.0,
  });
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostError && /not monotonic/.test(error.message),
  );
});

test('duplicate receipt or profile is malformed', () => {
  const defaults = loadDefaults();
  let receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts.push(structuredClone(receipts[0]));
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostError && /identical receipt/.test(error.message),
  );

  receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  receipts[2] = makeReceipt(defaults.hostContract, defaults.profiles, 'memory-16gb', 26);
  receipts[2].generatedAt = '2026-08-01T12:30:00Z';
  assert.throws(
    () => makeScorecard(receipts, defaults),
    error => error instanceof crossHost.CrossHostError && /repeats profile/.test(error.message),
  );
});

test('empty stream is a complete blocked scorecard', () => {
  const defaults = loadDefaults();
  const scorecard = makeScorecard([], defaults);
  assert.equal(scorecard.outcome, 'blocked');
  assert.deepEqual(scorecard.coverage.missingHostProfiles, ['memory-8gb', 'memory-16gb', 'reference']);
  assert.deepEqual(scorecard.coverage.missingOperatingSystemMajors, [26]);
});

test('contract coverage and comparison policy cannot be weakened', () => {
  const defaults = loadDefaults();
  withTempDir(dir => {
    const filePath = join(dir, 'contract.json');
    const raw = JSON.parse(readFileSync(crossHost.DEFAULT_CONTRACT, 'utf8'));
    for (const key of ['requiredHostProfiles', 'requiredOperatingSystemMajors']) {
      const weakened = structuredClone(raw);
      weakened[key].pop();
      writeFileSync(filePath, JSON.stringify(weakened));
      assert.throws(
        () => crossHost.loadContract(filePath, defaults.hostContract),
        error => error instanceof crossHost.CrossHostError,
      );
    }

    const weakened = structuredClone(raw);
    weakened.comparisonPolicyVersion = 'unversioned';
    writeFileSync(filePath, JSON.stringify(weakened));
    assert.throws(
      () => crossHost.loadContract(filePath, defaults.hostContract),
      error => error instanceof crossHost.CrossHostError && /comparison policy/.test(error.message),
    );
  });
});

test('scorecard timestamp must be real utc', () => {
  const defaults = loadDefaults();
  assert.throws(
    () => crossHost.buildScorecard(
      makeReceipts(defaults.hostContract, defaults.profiles),
      defaults.contract,
      defaults.hostContract,
      defaults.profiles,
      '2026-99-01T00:00:00Z',
    ),
    error => error instanceof crossHost.CrossHostError && /UTC timestamp/.test(error.message),
  );
});

test('scorecard can be recomputed exactly from its receipts', () => {
  const defaults = loadDefaults();
  const receipts = makeReceipts(defaults.hostContract, defaults.profiles);
  let scorecard = makeScorecard(receipts, defaults);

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

  scorecard.coverage.presentOperatingSystemMajors[0] = 26.5;
  assert.throws(
    () => crossHost.validateScorecardAgainstReceipts(
      scorecard,
      receipts,
      defaults.contract,
      defaults.hostContract,
      defaults.profiles,
    ),
    error => error instanceof crossHost.CrossHostError && /does not exactly match/.test(error.message),
  );

  scorecard = makeScorecard(receipts, defaults);
  scorecard.meetingTitle = 'private meeting';
  assert.throws(
    () => crossHost.validateScorecardAgainstReceipts(
      scorecard,
      receipts,
      defaults.contract,
      defaults.hostContract,
      defaults.profiles,
    ),
    error => error instanceof crossHost.CrossHostError && /forbidden meetingTitle/.test(error.message),
  );
});

test('duplicate json keys are rejected before receipt validation', () => {
  withTempDir(dir => {
    const filePath = join(dir, 'receipts.jsonl');
    writeFileSync(filePath, '{"schemaVersion":2,"schemaVersion":2}\n');
    assert.throws(
      () => crossHost.readReceipts(filePath),
      error => error instanceof crossHost.CrossHostError && /duplicate JSON key/.test(error.message),
    );
  });
});

test('cli exit codes distinguish pass, blocked and malformed', () => {
  const defaults = loadDefaults();
  withTempDir(dir => {
    const filePath = join(dir, 'receipts.jsonl');
    const receipts = makeReceipts(defaults.hostContract, defaults.profiles);

    writeFileSync(filePath, receipts.map(item => `${JSON.stringify(item)}\n`).join(''));
    const passing = runCli(filePath);
    assert.equal(passing.status, 0);
    assert.equal(JSON.parse(passing.stdout).outcome, 'pass');

    writeFileSync(filePath, receipts.slice(0, -1).map(item => `${JSON.stringify(item)}\n`).join(''));
    const blocked = runCli(filePath);
    assert.equal(blocked.status, 1);
    assert.equal(JSON.parse(blocked.stdout).outcome, 'blocked');

    writeFileSync(filePath, '{"schemaVersion":2,"schemaVersion":2}\n');
    const malformed = runCli(filePath);
    assert.equal(malformed.status, 2);
    assert.equal(malformed.stdout, '');
    assert.match(malformed.stderr, /duplicate JSON key/);
  });
});
