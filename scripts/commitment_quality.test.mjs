import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readFileSync, rmSync, statSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  CommitmentQualityError,
  LANGUAGES,
  SCORECARD_KIND,
  compare,
  deterministicObservation,
  fixtureDigest,
  loadJson,
  loopbackEndpoint,
  main,
  observation,
  score,
  validateFixture,
  validateObservations,
  writePrivateJson,
} from './commitment_quality.mjs';

const ROOT = fileURLToPath(new URL('../', import.meta.url));
const FIXTURE = join(ROOT, 'Fixtures', 'CommitmentQuality', 'public-synthetic-v1.json');

function loadCanonicalFixture() {
  return validateFixture(loadJson(FIXTURE, 'fixture'));
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'commitment-quality-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('canonical fixture is balanced and public', () => {
  const fixture = loadCanonicalFixture();

  assert.equal(fixture.generation, 'public-synthetic-v1');
  assert.equal(fixture.contentSource, 'public-synthetic-only');
  assert.equal(fixture.cases.length, 48);
  const byLanguage = Object.fromEntries(
    [...LANGUAGES].map(language => [
      language,
      fixture.cases.filter(item => item.language === language).length,
    ]),
  );
  assert.deepEqual(byLanguage, {en: 16, es: 16, mixed: 16});
});

test('fixture rejects missing direct action evidence', () => {
  const broken = structuredClone(loadCanonicalFixture());
  broken.cases[0].actionItem.evidenceIDs = [];

  assert.throws(
    () => validateFixture(broken),
    error => error instanceof CommitmentQualityError && /actionItem evidence/.test(error.message),
  );
});

test('fixture rejects negative candidate truth', () => {
  const broken = structuredClone(loadCanonicalFixture());
  const suggestion = broken.cases.find(item => item.label === 'suggestion');
  suggestion.expected.candidate = true;
  suggestion.expected.evidenceIDs = suggestion.actionItem.evidenceIDs;

  assert.throws(
    () => validateFixture(broken),
    error => error instanceof CommitmentQualityError && /label and candidate/.test(error.message),
  );
});

test('deterministic control is perfect on the declared rule fixture', () => {
  const fixture = loadCanonicalFixture();
  const observations = fixture.cases.map(item => deterministicObservation(item));

  const [scorecard, details] = score(fixture, observations, 'research-deterministic-v1');

  assert.equal(scorecard.counts.truePositive, 12);
  assert.equal(scorecard.counts.trueNegative, 36);
  assert.equal(scorecard.counts.falsePositive, 0);
  assert.equal(scorecard.counts.falseNegative, 0);
  assert.equal(scorecard.metrics.candidateF1, 1.0);
  assert.equal(scorecard.metrics.ownerFalsePositiveRate, 0.0);
  assert.equal(scorecard.metrics.deadlineFalsePositiveRate, 0.0);
  assert.equal(scorecard.metrics.evidenceExactRate, 1.0);
  assert.ok(details.filter(item => item.observed.candidate).every(item => item.evidenceValid));
  assert.equal(scorecard.qualityDecision, 'review-required');
  assert.equal(scorecard.productDecision, 'not-evaluated');
});

test('unsupported candidates fail closed and false fields are measured', () => {
  const fixture = loadCanonicalFixture();
  const observations = fixture.cases.map(item => deterministicObservation(item));
  const positive = fixture.cases.find(item => item.expected.candidate);
  const negative = fixture.cases.find(item => !item.expected.candidate);
  const byId = new Map(observations.map(item => [item.id, item]));
  byId.set(positive.id, observation(positive.id, true, positive.expected.owner, null, []));
  byId.set(negative.id, observation(negative.id, true, 'Invented owner', 'friday', negative.actionItem.evidenceIDs));

  const [scorecard] = score(fixture, [...byId.values()], 'test-adapter');

  assert.equal(scorecard.counts.unsupportedCandidate, 1);
  assert.equal(scorecard.counts.falseNegative, 1);
  assert.equal(scorecard.counts.falsePositive, 1);
  assert.equal(scorecard.counts.ownerFalsePositive, 1);
  assert.equal(scorecard.counts.deadlineFalsePositive, 1);
});

test('observation contract rejects missing and duplicate cases', () => {
  const fixture = loadCanonicalFixture();
  const observations = fixture.cases.map(item => deterministicObservation(item));
  assert.throws(
    () => validateObservations({observations: observations.slice(0, -1)}, fixture),
    error => error instanceof CommitmentQualityError && /exactly one/.test(error.message),
  );
  observations[observations.length - 1].id = observations[0].id;
  assert.throws(
    () => validateObservations({observations}, fixture),
    error => error instanceof CommitmentQualityError && /duplicate/.test(error.message),
  );
});

test('model endpoint is loopback-only', () => {
  assert.equal(
    loopbackEndpoint('http://127.0.0.1:11434/v1/chat/completions'),
    'http://127.0.0.1:11434/v1/chat/completions',
  );
  assert.equal(
    loopbackEndpoint('http://[::1]:11434/v1/chat/completions'),
    'http://[::1]:11434/v1/chat/completions',
  );
  for (const endpoint of [
    'http://localhost:11434/v1/chat/completions',
    'https://api.example.com/v1/chat/completions',
    'http://192.168.1.10:11434/v1/chat/completions',
    'http://localhost:11434/api/generate',
  ]) {
    assert.throws(() => loopbackEndpoint(endpoint), CommitmentQualityError);
  }
});

test('private details are owner-only and non-overwriting', () => {
  withTempDir(dir => {
    const target = join(dir, 'details.json');
    writePrivateJson(target, {safe: true});

    assert.equal(statSync(target).mode & 0o777, 0o600);
    assert.throws(
      () => writePrivateJson(target, {safe: true}),
      error => error instanceof CommitmentQualityError && /already exists/.test(error.message),
    );
  });
});

test('comparison requires same fixture and never selects a winner', () => {
  const fixture = loadCanonicalFixture();
  const observations = fixture.cases.map(item => deterministicObservation(item));
  const [left] = score(fixture, observations, 'left');
  const [right] = score(fixture, observations, 'right');

  const comparison = compare(left, right);

  assert.equal(comparison.winner, 'not-evaluated');
  assert.equal(comparison.productDecision, 'not-evaluated');
  assert.ok(Object.values(comparison.metricDeltaRightMinusLeft).every(value => value === 0));
  right.fixtureSHA256 = '1'.repeat(64);
  assert.throws(
    () => compare(left, right),
    error => error instanceof CommitmentQualityError && /same fixture/.test(error.message),
  );
});

test('comparison rejects inconsistent scorecard counts', () => {
  const fixture = loadCanonicalFixture();
  const observations = fixture.cases.map(item => deterministicObservation(item));
  const [left] = score(fixture, observations, 'left');
  const right = structuredClone(left);
  right.counts.truePositive -= 1;

  assert.throws(
    () => compare(left, right),
    error => error instanceof CommitmentQualityError && /inconsistent/.test(error.message),
  );
});

test('cli validate and deterministic run', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'commitment-cli-'));
  try {
    const details = join(dir, 'details.json');
    const sink = {write() {}};
    assert.equal(await main(['validate', '--fixture', FIXTURE], sink), 0);
    assert.equal(
      await main([
        'run', '--fixture', FIXTURE,
        '--adapter', 'deterministic',
        '--details-output', details,
      ], sink),
      0,
    );
    assert.ok(existsSync(details));
    const detailDocument = JSON.parse(readFileSync(details, 'utf8'));
    assert.equal(detailDocument.fixtureSHA256, fixtureDigest(loadCanonicalFixture()));
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('make deterministic target emits one json scorecard', () => {
  const result = spawnSync(
    'make',
    ['--no-print-directory', 'commitment-quality-deterministic'],
    {cwd: ROOT, encoding: 'utf8'},
  );
  assert.equal(result.status, 0, result.stderr);
  const document = JSON.parse(result.stdout);

  assert.equal(document.kind, SCORECARD_KIND);
  assert.equal(document.adapter, 'research-deterministic-v1');
});
