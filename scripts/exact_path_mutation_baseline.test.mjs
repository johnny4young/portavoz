import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join} from 'node:path';
import {test} from 'node:test';
import * as baseline from './exact_path_mutation_baseline.mjs';
import * as crossHost from './exact_path_mutation_cross_host.mjs';

const RETAINED_AT = '2026-08-01T15:00:00Z';
const SOURCE_COMMIT = 'c'.repeat(40);
const ACKNOWLEDGEMENT = 'timings-reviewed-no-engine-decision-v1';
const TOOLCHAIN = 'Apple Swift version 6.2.3 (swiftlang-6.2.3.1.4 clang-1700.6.3.2)';

function makeRunner({commit = SOURCE_COMMIT, dirty = false, ignored = true, dirtyStatusCall = null} = {}) {
  let statusCalls = 0;
  return command => {
    if (command[0] === 'git' && command[1] === 'status') {
      statusCalls += 1;
      const changed = dirty || statusCalls === dirtyStatusCall;
      return {returncode: 0, stdout: changed ? ' M Sources/Changed.swift\n' : '', stderr: ''};
    }
    if (command[0] === 'git' && command[1] === 'rev-parse' && command[2] === 'HEAD') {
      return {returncode: 0, stdout: `${commit}\n`, stderr: ''};
    }
    if (command[0] === 'git' && command[1] === 'check-ignore' && command[2] === '--quiet') {
      return {returncode: ignored ? 0 : 1, stdout: '', stderr: ''};
    }
    return {returncode: 64, stdout: '', stderr: `unexpected command: ${command.join(' ')}`};
  };
}

function makeFixture() {
  const hostContract = crossHost.hostMatrix.loadContract(crossHost.hostMatrix.DEFAULT_CONTRACT);
  const profiles = crossHost.foundation.loadProfiles(crossHost.hostMatrix.DEFAULT_RESOURCE_CONTRACT);
  const crossContract = crossHost.loadContract(crossHost.DEFAULT_CONTRACT, hostContract);
  const admissionContract = baseline.loadContract(baseline.DEFAULT_CONTRACT, crossContract, hostContract);
  const base = mkdtempSync(join(tmpdir(), 'exact-path-mutation-baseline-'));
  const repository = join(base, 'repository');
  mkdirSync(repository);
  const receiptPath = join(base, 'receipts.jsonl');
  const scorecardPath = join(base, 'scorecard.json');
  const output = join(base, 'private', 'nested', 'baseline.json');

  function makeEngine(name, rebuild) {
    const mutations = [];
    for (let batchIndex = 0; batchIndex < hostContract.batchSizes.length; batchIndex += 1) {
      const batchSize = hostContract.batchSizes[batchIndex];
      for (
        let operationIndex = 0;
        operationIndex < crossHost.hostMatrix.OPERATION_ORDER.length;
        operationIndex += 1
      ) {
        const operation = crossHost.hostMatrix.OPERATION_ORDER[operationIndex];
        const baseTime = rebuild / 100 + batchIndex + operationIndex * 0.1;
        mutations.push({
          operation,
          batchSize,
          wallMilliseconds: {
            sampleCount: hostContract.runsPerBatch,
            p50Milliseconds: baseTime,
            p95Milliseconds: baseTime * 1.1,
            maximumMilliseconds: baseTime * 1.2,
          },
        });
      }
    }
    return {engine: name, fullRebuildMilliseconds: rebuild, mutations};
  }

  function makeReceipt(profile, memoryGib, osMajor, processorCount) {
    const [comparisons, expectedHits] = crossHost.hostMatrix.expectedAgreement(hostContract);
    const observations = [];
    for (let scaleIndex = 0; scaleIndex < hostContract.canonicalScales.length; scaleIndex += 1) {
      const scale = hostContract.canonicalScales[scaleIndex];
      for (let repetition = 0; repetition < 3; repetition += 1) {
        observations.push({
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
            makeEngine('accelerateExact', 200.0 + scaleIndex + repetition),
            makeEngine('sqliteVecExact', 20.0 + scaleIndex + repetition),
          ],
          agreement: {
            comparisonCount: comparisons,
            expectedTopHitCount: expectedHits,
            topHitMatchCount: comparisons,
            exactRankMatchCount: comparisons,
            topKSetMatchCount: comparisons,
          },
        });
      }
    }
    return crossHost.hostMatrix.buildReceipt(
      observations,
      hostContract,
      profiles,
      profile,
      SOURCE_COMMIT,
      TOOLCHAIN,
      `2026-08-01T1${osMajor % 10}:00:00Z`,
    );
  }

  function makeReceipts() {
    return [
      makeReceipt('memory-8gb', 8, 26, 8),
      makeReceipt('memory-16gb', 16, 26, 10),
      makeReceipt('reference', 64, 26, 12),
    ];
  }

  function makeScorecard(receipts) {
    return crossHost.buildScorecard(receipts, crossContract, hostContract, profiles, {
      generatedAt: '2026-08-01T14:00:00Z',
    });
  }

  function writeReceipts(receipts) {
    writeFileSync(receiptPath, receipts.map(receipt => `${JSON.stringify(receipt)}\n`).join(''), 'utf8');
  }

  function writeEvidence(receipts, scorecard) {
    writeReceipts(receipts);
    writeFileSync(scorecardPath, baseline.canonicalScorecardFileBytes(scorecard));
  }

  function scorecardDigest() {
    return createHash('sha256').update(readFileSync(scorecardPath)).digest('hex');
  }

  function build(scorecard, receipts) {
    return baseline.buildBaseline(
      scorecard,
      receipts,
      admissionContract,
      crossContract,
      hostContract,
      profiles,
      {
        scorecardFileSha256: baseline.sha256Bytes(baseline.canonicalScorecardFileBytes(scorecard)),
        acceptedSourceCommit: SOURCE_COMMIT,
        acceptedReviewAcknowledgement: ACKNOWLEDGEMENT,
        retainedAt: RETAINED_AT,
      },
    );
  }

  function validate(document) {
    return baseline.validateBaseline(document, admissionContract, crossContract, hostContract, profiles);
  }

  function admit({outputPath = output, runner = makeRunner()} = {}) {
    return baseline.admitBaseline(receiptPath, scorecardPath, outputPath, {
      acceptedScorecardSha256: scorecardDigest(),
      acceptedSourceCommit: SOURCE_COMMIT,
      acceptedReviewAcknowledgement: ACKNOWLEDGEMENT,
      root: repository,
      runner,
      retainedAt: RETAINED_AT,
    });
  }

  function runCli(outputPath) {
    const outChunks = [];
    const errChunks = [];
    const sink = target => ({write: chunk => target.push(chunk)});
    return baseline.main(
      [
        '--receipts',
        receiptPath,
        '--scorecard',
        scorecardPath,
        '--output',
        outputPath,
        '--accept-scorecard-sha256',
        scorecardDigest(),
        '--accept-source-commit',
        SOURCE_COMMIT,
        '--accept-review-acknowledgement',
        ACKNOWLEDGEMENT,
      ],
      {
        root: repository,
        runner: makeRunner(),
        stdout: sink(outChunks),
        stderr: sink(errChunks),
      },
    );
  }

  return {
    hostContract,
    profiles,
    crossContract,
    admissionContract,
    base,
    repository,
    receiptPath,
    scorecardPath,
    output,
    makeReceipt,
    makeReceipts,
    makeScorecard,
    writeReceipts,
    writeEvidence,
    scorecardDigest,
    build,
    validate,
    admit,
    runCli,
    cleanup() {
      rmSync(base, {recursive: true, force: true});
    },
  };
}

function withFixture(fn) {
  const fixture = makeFixture();
  try {
    return fn(fixture);
  } finally {
    fixture.cleanup();
  }
}

test('explicit review publishes recomputable owner-only baseline', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts().reverse();
    fixture.writeEvidence(receipts, fixture.makeScorecard(receipts));

    const {baseline: document, output} = fixture.admit();

    assert.equal(output, realpathSync(fixture.output));
    assert.equal(document.authority, 'research-correction-cost-only');
    assert.equal(document.engineDecision, 'not-evaluated');
    assert.equal(document.performanceDecision, 'not-evaluated');
    assert.equal(document.reviewAcknowledgement, ACKNOWLEDGEMENT);
    assert.equal(document.sourceCommit, SOURCE_COMMIT);
    assert.equal(document.retainedAt, RETAINED_AT);
    assert.equal(document.scorecardFileSHA256, fixture.scorecardDigest());
    assert.deepEqual(
      document.hostReceipts.map(receipt => receipt.hostProfile),
      ['memory-8gb', 'memory-16gb', 'reference'],
    );
    assert.equal(statSync(output).mode & 0o777, 0o600);
    assert.equal(statSync(dirname(output)).mode & 0o777, 0o700);
    assert.equal(statSync(dirname(dirname(output))).mode & 0o777, 0o700);
    const persisted = JSON.parse(readFileSync(output, 'utf8'));
    assert.deepEqual(fixture.validate(persisted), document);
    const encoded = JSON.stringify(document);
    for (const forbidden of [
      'meetingTitle',
      'transcript',
      'queryVector',
      'segmentID',
      'databasePath',
      'operatorNotes',
      'reviewerIdentity',
    ]) {
      assert.ok(!encoded.includes(forbidden), `unexpected token: ${forbidden}`);
    }
  });
});

test('digest, source and acknowledgement are required before io', () => {
  withFixture(fixture => {
    const baseOptions = {
      acceptedScorecardSha256: '0'.repeat(64),
      acceptedSourceCommit: SOURCE_COMMIT,
      acceptedReviewAcknowledgement: ACKNOWLEDGEMENT,
      root: fixture.repository,
      runner: makeRunner(),
    };
    const invalid = [
      ['acceptedScorecardSha256', 'accept', /lowercase SHA-256/],
      ['acceptedSourceCommit', 'HEAD', /full lowercase commit/],
      ['acceptedReviewAcknowledgement', 'reviewed', /acknowledgement is inconsistent/],
    ];
    for (const [key, value, pattern] of invalid) {
      assert.throws(
        () => baseline.admitBaseline(
          join(fixture.base, 'missing-receipts.jsonl'),
          join(fixture.base, 'missing-scorecard.json'),
          fixture.output,
          {...baseOptions, [key]: value},
        ),
        error => error instanceof baseline.BaselineError && pattern.test(error.message),
      );
    }
    assert.equal(existsSync(fixture.output), false);
    assert.equal(existsSync(dirname(fixture.output)), false);
  });
});

test('valid blocked scorecard is not admitted', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts().slice(0, -1);
    fixture.writeEvidence(receipts, fixture.makeScorecard(receipts));

    assert.throws(
      () => fixture.admit(),
      error => error instanceof baseline.BaselineNotAdmissible && /scorecard is blocked/.test(error.message),
    );
    assert.equal(existsSync(fixture.output), false);
  });
});

test('scorecard must match the exact receipt set', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts();
    const scorecard = fixture.makeScorecard(receipts);
    receipts[0] = fixture.makeReceipt('memory-8gb', 8, 26, 9);
    fixture.writeEvidence(receipts, scorecard);

    assert.throws(
      () => fixture.admit(),
      error => error instanceof baseline.BaselineError && /does not exactly match/.test(error.message),
    );
    assert.equal(existsSync(fixture.output), false);
  });
});

test('scorecard file must be exact canonical stdout', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts();
    const scorecard = fixture.makeScorecard(receipts);
    fixture.writeReceipts(receipts);
    writeFileSync(fixture.scorecardPath, `${JSON.stringify(scorecard, null, 2)}\n`, 'utf8');

    assert.throws(
      () => fixture.admit(),
      error => error instanceof baseline.BaselineError && /canonical cross-host stdout/.test(error.message),
    );
  });
});

test('scalar, payload, duplicate and nonfinite json fail closed', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts();
    let scorecard = fixture.makeScorecard(receipts);
    scorecard.coverage.presentOperatingSystemMajors[0] = 26.5;
    fixture.writeEvidence(receipts, scorecard);
    assert.throws(
      () => fixture.admit(),
      error => error instanceof baseline.BaselineError && /does not exactly match/.test(error.message),
    );

    scorecard = fixture.makeScorecard(receipts);
    const nonCanonicalFloat = baseline.canonicalScorecardFileBytes(scorecard)
      .toString('utf8')
      .replace('"presentOperatingSystemMajors":[26]', '"presentOperatingSystemMajors":[26.0]');
    fixture.writeReceipts(receipts);
    writeFileSync(fixture.scorecardPath, nonCanonicalFloat, 'utf8');
    assert.throws(
      () => fixture.admit(),
      error => error instanceof baseline.BaselineError && /canonical cross-host stdout/.test(error.message),
    );

    scorecard = fixture.makeScorecard(receipts);
    scorecard.meetingTitle = 'private meeting';
    fixture.writeEvidence(receipts, scorecard);
    assert.throws(
      () => fixture.admit(),
      error => error instanceof baseline.BaselineError && /forbidden meetingTitle/.test(error.message),
    );

    for (const [text, pattern] of [
      ['{"schemaVersion":1,"schemaVersion":1}\n', /duplicate JSON key/],
      ['{"schemaVersion":NaN}\n', /non-finite JSON/],
    ]) {
      writeFileSync(fixture.scorecardPath, text, 'utf8');
      assert.throws(
        () => fixture.admit(),
        error => error instanceof baseline.BaselineError && pattern.test(error.message),
      );
    }
    assert.equal(existsSync(fixture.output), false);
  });
});

test('existing output and input aliases are never overwritten', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts();
    fixture.writeEvidence(receipts, fixture.makeScorecard(receipts));
    mkdirSync(dirname(fixture.output), {recursive: true});
    writeFileSync(fixture.output, 'sentinel\n', 'utf8');

    assert.throws(
      () => fixture.admit(),
      error => error instanceof baseline.BaselineError && /already exists/.test(error.message),
    );
    assert.equal(readFileSync(fixture.output, 'utf8'), 'sentinel\n');

    const alias = join(fixture.base, 'alias-scorecard.json');
    symlinkSync(fixture.scorecardPath, alias);
    assert.throws(
      () => baseline.validateOutputDestination(
        alias,
        [fixture.receiptPath, fixture.scorecardPath],
        fixture.repository,
      ),
      error => error instanceof baseline.BaselineError && /must not replace/.test(error.message),
    );
  });
});

test('existing parent permissions are not changed', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts();
    fixture.writeEvidence(receipts, fixture.makeScorecard(receipts));
    const parent = join(fixture.base, 'existing');
    mkdirSync(parent, {mode: 0o755});
    chmodSync(parent, 0o755);
    const output = join(parent, 'baseline.json');

    fixture.admit({outputPath: output});

    assert.equal(statSync(parent).mode & 0o777, 0o755);
    assert.equal(statSync(output).mode & 0o777, 0o600);
  });
});

test('repository-local output must be ignored', () => {
  withFixture(fixture => {
    const output = join(fixture.repository, 'evidence', 'baseline.json');
    assert.throws(
      () => baseline.validateOutputDestination(
        output,
        [fixture.receiptPath, fixture.scorecardPath],
        fixture.repository,
        makeRunner({ignored: false}),
      ),
      error => error instanceof baseline.BaselineError && /must be ignored/.test(error.message),
    );
    assert.equal(existsSync(dirname(output)), false);

    assert.equal(
      baseline.validateOutputDestination(
        output,
        [fixture.receiptPath, fixture.scorecardPath],
        fixture.repository,
        makeRunner({ignored: true}),
      ),
      join(realpathSync(fixture.repository), 'evidence', 'baseline.json'),
    );
  });
});

test('admission contract cannot gain decision authority', () => {
  withFixture(fixture => {
    const raw = JSON.parse(readFileSync(baseline.DEFAULT_CONTRACT, 'utf8'));
    const contractPath = join(fixture.base, 'admission.json');
    const mutations = [
      ['authority', 'product-engine-selection'],
      ['engineDecision', 'sqlite-vec'],
      ['performanceDecision', 'candidate-faster'],
      ['reviewPolicyVersion', 'automatic-v1'],
      ['requiredReviewAcknowledgement', 'reviewed'],
      ['requiredScorecardOutcome', 'pass'],
      ['maximumBaselineBytes', raw.maximumBaselineBytes + 1],
    ];
    for (const [key, value] of mutations) {
      const weakened = structuredClone(raw);
      weakened[key] = value;
      writeFileSync(contractPath, JSON.stringify(weakened), 'utf8');
      assert.throws(
        () => baseline.loadContract(contractPath, fixture.crossContract, fixture.hostContract),
        error => error instanceof baseline.BaselineError,
      );
    }
  });
});

test('persisted baseline rejects tampering', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts();
    const scorecard = fixture.makeScorecard(receipts);
    const document = fixture.build(scorecard, receipts);
    const cases = [
      [value => { value.scorecardFileSHA256 = '0'.repeat(64); }, /scorecardFileSHA256/],
      [value => { value.authority = 'product'; }, /authority/],
      [value => { value.performanceDecision = 'fast'; }, /performanceDecision/],
      [value => { value.reviewAcknowledgement = 'reviewed'; }, /acknowledgement/],
      [value => { value.hostReceipts.reverse(); }, /canonical profile order/],
    ];
    for (const [mutate, pattern] of cases) {
      const tampered = structuredClone(document);
      mutate(tampered);
      assert.throws(
        () => fixture.validate(tampered),
        error => error instanceof baseline.BaselineError && pattern.test(error.message),
      );
    }
  });
});

test('retained document is detached from input evidence', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts();
    const originalReceipts = structuredClone(receipts);
    const scorecard = fixture.makeScorecard(receipts);
    const originalScorecard = structuredClone(scorecard);

    const document = fixture.build(scorecard, receipts);
    document.scorecard.profiles[0].host.processorCount += 1;
    document.hostReceipts[0].host.processorCount += 1;

    assert.deepEqual(receipts, originalReceipts);
    assert.deepEqual(scorecard, originalScorecard);
  });
});

test('bounded readers reject oversized inputs', () => {
  withFixture(fixture => {
    writeFileSync(fixture.scorecardPath, '{}', 'utf8');
    writeFileSync(fixture.receiptPath, '{}\n', 'utf8');
    assert.throws(
      () => baseline.readBoundedJson(fixture.scorecardPath, 'scorecard', 1),
      error => error instanceof baseline.BaselineError && /scorecard exceeds/.test(error.message),
    );
    assert.throws(
      () => baseline.readBoundedReceipts(fixture.receiptPath, 1),
      error => error instanceof baseline.BaselineError && /stream exceeds/.test(error.message),
    );
  });
});

test('checkout is clean, stable and matches reviewed commit', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts();
    fixture.writeEvidence(receipts, fixture.makeScorecard(receipts));

    assert.throws(
      () => fixture.admit({runner: makeRunner({dirty: true})}),
      error => error instanceof baseline.BaselineError && /must be clean/.test(error.message),
    );
    assert.throws(
      () => fixture.admit({runner: makeRunner({commit: 'd'.repeat(40)})}),
      error => error instanceof baseline.BaselineError && /does not match/.test(error.message),
    );

    const changedAfterPublication = makeRunner({dirtyStatusCall: 3});
    assert.throws(
      () => fixture.admit({runner: changedAfterPublication}),
      error => error instanceof baseline.BaselineError && /must be clean/.test(error.message),
    );
    assert.equal(existsSync(fixture.output), false);
  });
});

test('cli exit codes distinguish retained, blocked and malformed', () => {
  withFixture(fixture => {
    const receipts = fixture.makeReceipts();
    fixture.writeEvidence(receipts, fixture.makeScorecard(receipts));
    const retainedOutput = join(fixture.base, 'retained.json');
    assert.equal(fixture.runCli(retainedOutput), 0);
    assert.equal(statSync(retainedOutput).isFile(), true);

    const blockedReceipts = receipts.slice(0, -1);
    fixture.writeEvidence(blockedReceipts, fixture.makeScorecard(blockedReceipts));
    const blockedOutput = join(fixture.base, 'blocked.json');
    assert.equal(fixture.runCli(blockedOutput), 1);
    assert.equal(existsSync(blockedOutput), false);

    writeFileSync(fixture.scorecardPath, '{"schemaVersion":1,"schemaVersion":1}\n', 'utf8');
    const malformedOutput = join(fixture.base, 'malformed.json');
    assert.equal(fixture.runCli(malformedOutput), 2);
    assert.equal(existsSync(malformedOutput), false);
  });
});
