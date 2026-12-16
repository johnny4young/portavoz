import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {
  chmodSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';
import * as quality from './commitment_link_quality.mjs';
import {resolvePathNonStrict} from './private_research_baseline.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const FIXTURE = join(ROOT, 'Fixtures', 'CommitmentLinkQuality', 'public-synthetic-v1.json');
const CORPUS = join(ROOT, 'Fixtures', 'CommitmentLinkQuality', 'public-corpus-v1.json');

function withTempDir(run) {
  const dir = mkdtempSync(join(tmpdir(), 'commitment-link-quality-'));
  try {
    return run(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function runMain(args) {
  let stdout = '';
  let stderr = '';
  const code = quality.main(args, {
    stdout: {write(chunk) { stdout += chunk; }},
    stderr: {write(chunk) { stderr += chunk; }},
  });
  return {code, stdout, stderr};
}

function loadFixture() {
  return quality.validateFixture(quality.loadJson(FIXTURE, 'fixture'));
}

function similarityObservations() {
  const fixture = loadFixture();
  const control = quality.controlObservations(fixture);
  return {
    schemaVersion: 1,
    kind: quality.SIMILARITY_OBSERVATION_KIND,
    fixtureGeneration: fixture.generation,
    fixtureSHA256: quality.fixtureDigest(fixture),
    adapter: 'product-accelerate-exact-scored-v1',
    embeddingProfileFingerprint: 'a'.repeat(64),
    build: '0.9.0+1',
    commit: 'b'.repeat(40),
    evaluationStatus: 'not-evaluated',
    servingStatus: 'not-approved',
    observations: control.observations.map(row => ({
      caseID: row.caseID,
      semanticHits: row.semanticHitSegmentIDs.map((evidenceId, rank) => ({
        evidenceSegmentID: evidenceId,
        similarity: Number((0.9 - rank * 0.1).toFixed(6)),
      })),
      suggestions: row.suggestions,
    })),
  };
}

function privateFixture() {
  const fixture = loadFixture();
  return {
    schemaVersion: 1,
    kind: quality.PRIVATE_FIXTURE_KIND,
    generation: 'private-anonymized-v1',
    contentSource: quality.PRIVATE_SOURCE,
    anonymization: {
      policy: quality.PRIVATE_ANONYMIZATION_POLICY,
      reviewStatus: quality.PRIVATE_REVIEW_STATUS,
      containsAudio: false,
      containsFilePaths: false,
      containsAccountIdentifiers: false,
      containsDirectIdentifiers: false,
    },
    cases: fixture.cases,
  };
}

function privateSimilarityObservations() {
  const fixture = privateFixture();
  const pub = similarityObservations();
  return {
    schemaVersion: 1,
    kind: quality.PRIVATE_SIMILARITY_OBSERVATION_KIND,
    fixtureGeneration: fixture.generation,
    fixtureSHA256: quality.fixtureDigest(fixture),
    contentSource: quality.PRIVATE_SOURCE,
    anonymization: fixture.anonymization,
    adapter: 'product-accelerate-exact-private-scored-v1',
    embeddingProfileFingerprint: pub.embeddingProfileFingerprint,
    build: pub.build,
    commit: pub.commit,
    evaluationStatus: 'not-evaluated',
    servingStatus: 'not-approved',
    observations: pub.observations,
  };
}

function countBy(items, keyFn) {
  const counts = {};
  for (const item of items) {
    const key = keyFn(item);
    counts[key] = (counts[key] ?? 0) + 1;
  }
  return counts;
}

test('public corpus is bounded and rejects incomplete languages', () => {
  const corpus = quality.loadPublicCorpus(CORPUS);
  assert.deepEqual(
    Object.fromEntries(Object.entries(corpus.vocabularies).map(([lang, rows]) => [lang, rows.length])),
    {en: 12, es: 12, mixed: 12},
  );
  const broken = structuredClone(corpus);
  delete broken.templates.distractorTitle.mixed;
  withTempDir(dir => {
    const path = join(dir, 'broken-corpus.json');
    writeFileSync(path, JSON.stringify(broken), 'utf8');
    assert.throws(() => quality.loadPublicCorpus(path), /languages are incomplete/);
  });
});

test('public fixture is reproducible, balanced, and bounded', () => {
  const fixture = loadFixture();
  assert.deepEqual(fixture, quality.publicFixture());
  assert.equal(fixture.cases.length, 36);
  assert.deepEqual(countBy(fixture.cases, item => item.language), {en: 12, es: 12, mixed: 12});
  assert.equal(fixture.cases.filter(item => item.expected.linkableCommitmentIDs.length > 0).length, 18);
  assert.ok(fixture.cases.every(item => item.targets.length <= 2));
  assert.ok(fixture.cases.some(item => item.targets.some(target => target.evidence.length === 2)));
});

test('private fixture reuses balance and requires owner attestation', () => {
  const fixture = privateFixture();
  assert.equal(quality.validatePrivateFixture(fixture), fixture);
  assert.equal(fixture.cases.length, 36);
  assert.deepEqual(countBy(fixture.cases, item => item.language), {en: 12, es: 12, mixed: 12});

  for (const [mutate, pattern] of [
    [value => { value.anonymization.reviewStatus = 'automatic'; }, /owner-reviewed/],
    [value => { value.anonymization.containsDirectIdentifiers = true; }, /containsDirectIdentifiers/],
    [value => { value.cases.pop(); }, /exactly 36/],
  ]) {
    const broken = structuredClone(fixture);
    mutate(broken);
    assert.throws(() => quality.validatePrivateFixture(broken), pattern);
  }
});

test('private fixture rejects obvious identifier patterns', () => {
  const fixture = privateFixture();
  for (const [text, pattern] of [
    ['Contact person@example.com', /email address/],
    ['Open https://example.com/private', /URL/],
    ['Read /Users/person/meeting.txt', /filesystem path/],
    ['Call +1 (555) 123-4567', /phone-like number/],
    ['Raw 123e4567-e89b-12d3-a456-426614174000', /UUID/],
  ]) {
    const broken = structuredClone(fixture);
    broken.cases[0].candidate.text = text;
    assert.throws(() => quality.validatePrivateFixture(broken), pattern);
  }
});

test('private fixture cli requires owner-only regular input', () => {
  withTempDir(dir => {
    const path = join(dir, 'private-pack.json');
    writeFileSync(path, JSON.stringify(privateFixture()), 'utf8');
    chmodSync(path, 0o644);
    assert.equal(runMain(['validate-private', '--fixture', path]).code, 64);

    chmodSync(path, 0o600);
    assert.equal(runMain(['validate-private', '--fixture', path]).code, 0);

    const link = join(dir, 'private-pack-link.json');
    symlinkSync(path, link);
    assert.equal(runMain(['validate-private', '--fixture', link]).code, 64);
  });

  const repoPath = join(ROOT, `private-pack-unignored-test-${process.pid}.json`);
  try {
    writeFileSync(repoPath, JSON.stringify(privateFixture()), 'utf8');
    chmodSync(repoPath, 0o600);
    assert.equal(runMain(['validate-private', '--fixture', repoPath]).code, 64);
  } finally {
    try { unlinkSync(repoPath); } catch {}
  }
});

test('private similarity contract binds private provenance', () => {
  const fixture = privateFixture();
  const observations = privateSimilarityObservations();
  assert.equal(quality.validatePrivateSimilarityObservations(observations, fixture), observations);
  assert.equal(observations.fixtureSHA256, quality.fixtureDigest(fixture));
  assert.equal(observations.contentSource, quality.PRIVATE_SOURCE);
  assert.equal(observations.evaluationStatus, 'not-evaluated');
  assert.equal(observations.servingStatus, 'not-approved');

  for (const [mutate, pattern] of [
    [value => { value.contentSource = quality.PUBLIC_SOURCE; }, /contentSource/],
    [value => { value.anonymization.reviewStatus = 'automatic'; }, /anonymization provenance/],
    [value => { value.kind = quality.SIMILARITY_OBSERVATION_KIND; }, /kind/],
  ]) {
    const broken = structuredClone(observations);
    mutate(broken);
    assert.throws(() => quality.validatePrivateSimilarityObservations(broken, fixture), pattern);
  }
});

test('private similarity cli requires owner-only ignored evidence', () => {
  withTempDir(root => {
    const fixturePath = join(root, 'private-pack.json');
    const observationPath = join(root, 'private-similarity.json');
    writeFileSync(fixturePath, JSON.stringify(privateFixture()), 'utf8');
    writeFileSync(observationPath, JSON.stringify(privateSimilarityObservations()), 'utf8');
    chmodSync(fixturePath, 0o600);
    chmodSync(observationPath, 0o644);
    assert.equal(
      runMain(['validate-private-similarity', '--fixture', fixturePath, '--observations', observationPath]).code,
      64,
    );
    chmodSync(observationPath, 0o600);
    assert.equal(
      runMain(['validate-private-similarity', '--fixture', fixturePath, '--observations', observationPath]).code,
      0,
    );
  });
});

test('private destination preflight refuses repository leakage', () => {
  withTempDir(dir => {
    const destination = join(dir, 'private-similarity.json');
    assert.equal(
      quality.validatePrivateDestinationPath(destination, 'private similarity observations'),
      resolvePathNonStrict(destination),
    );
  });
  const repoDest = join(ROOT, 'private-similarity-unignored.json');
  assert.throws(
    () => quality.validatePrivateDestinationPath(repoDest, 'private similarity observations'),
    /covered by \.gitignore/,
  );
});

test('private policy replay is distinct, deterministic, and non-serving', () => {
  const fixture = privateFixture();
  const observations = privateSimilarityObservations();
  const first = quality.replayPrivateSimilarityPolicies(fixture, observations);
  const second = quality.replayPrivateSimilarityPolicies(fixture, observations);

  assert.deepEqual(first, second);
  assert.equal(first.kind, quality.PRIVATE_POLICY_REPLAY_KIND);
  assert.equal(first.fixtureSHA256, quality.fixtureDigest(fixture));
  assert.equal(first.sourceObservationSHA256, quality.documentDigest(observations));
  assert.equal(first.contentSource, quality.PRIVATE_SOURCE);
  assert.deepEqual(first.anonymization, fixture.anonymization);
  assert.equal(first.candidateCount, 3);
  assert.deepEqual(first.candidates.map(row => row.minimumSimilarity), [-1.0, 0.85, 0.95]);
  assert.equal(first.evaluationStatus, 'review-required');
  assert.equal(first.selectionStatus, 'not-selected');
  assert.equal(first.productDecision, 'not-evaluated');
  assert.equal(first.servingStatus, 'not-approved');
  assert.throws(() => quality.replaySimilarityPolicies(fixture, observations), quality.CommitmentLinkQualityError);
});

test('private policy replay rejects tampering and source drift', () => {
  const fixture = privateFixture();
  const observations = privateSimilarityObservations();
  const replay = quality.replayPrivateSimilarityPolicies(fixture, observations);
  assert.equal(quality.validatePrivatePolicyReplay(replay, fixture, observations), replay);

  for (const mutate of [
    value => { value.selectionStatus = 'selected'; },
    value => { value.anonymization.reviewStatus = 'automatic'; },
    value => { value.candidates[0].metrics.linkPrecision = 0.123; },
  ]) {
    const broken = structuredClone(replay);
    mutate(broken);
    assert.throws(
      () => quality.validatePrivatePolicyReplay(broken, fixture, observations),
      /deterministic recomputation/,
    );
  }

  const drifted = structuredClone(observations);
  drifted.build = '0.9.0+2';
  assert.throws(
    () => quality.validatePrivatePolicyReplay(replay, fixture, drifted),
    /deterministic recomputation/,
  );
});

test('private policy replay cli keeps all artifacts owner-only', () => {
  withTempDir(root => {
    const fixturePath = join(root, 'private-pack.json');
    const observationsPath = join(root, 'private-similarity.json');
    const replayPath = join(root, 'private-policy-replay.json');
    writeFileSync(fixturePath, JSON.stringify(privateFixture()), 'utf8');
    writeFileSync(observationsPath, JSON.stringify(privateSimilarityObservations()), 'utf8');
    chmodSync(fixturePath, 0o600);
    chmodSync(observationsPath, 0o600);

    assert.equal(runMain([
      'replay-private-similarity',
      '--fixture', fixturePath,
      '--observations', observationsPath,
      '--output', replayPath,
    ]).code, 0);
    assert.equal(runMain([
      'validate-private-policy-replay',
      '--fixture', fixturePath,
      '--observations', observationsPath,
      '--replay', replayPath,
    ]).code, 0);
    assert.equal(statSync(replayPath).mode & 0o777, 0o600);
    assert.equal(runMain([
      'replay-private-similarity',
      '--fixture', fixturePath,
      '--observations', observationsPath,
      '--output', replayPath,
    ]).code, 64);
  });
});

test('profile matrix aligns public and private observed thresholds', () => {
  const pubFixture = loadFixture();
  const pubObservations = similarityObservations();
  const pubReplay = quality.replaySimilarityPolicies(pubFixture, pubObservations);
  const privFixture = privateFixture();
  const privObservations = privateSimilarityObservations();
  for (const row of privObservations.observations) {
    for (const hit of row.semanticHits) {
      hit.similarity = Number((hit.similarity + 0.025).toFixed(6));
    }
  }
  const privReplay = quality.replayPrivateSimilarityPolicies(privFixture, privObservations);

  const first = quality.comparePublicPrivateProfile(
    pubFixture,
    pubObservations,
    pubReplay,
    privFixture,
    privObservations,
    privReplay,
    {expectedBuild: '0.9.0+1', expectedCommit: 'b'.repeat(40)},
  );
  const second = quality.comparePublicPrivateProfile(
    pubFixture,
    pubObservations,
    pubReplay,
    privFixture,
    privObservations,
    privReplay,
  );

  assert.deepEqual(first, second);
  assert.equal(first.kind, quality.PROFILE_MATRIX_KIND);
  assert.equal(first.alignedCandidateCount, 5);
  assert.deepEqual(first.candidates.map(row => row.minimumSimilarity), [-1.0, 0.85, 0.875, 0.95, 0.9625]);
  assert.equal(first.evaluationStatus, 'review-required');
  assert.equal(first.selectionStatus, 'not-selected');
  assert.equal(first.productDecision, 'not-evaluated');
  assert.equal(first.servingStatus, 'not-approved');
  assert.equal(first.public.observationSHA256, quality.documentDigest(pubObservations));
  assert.equal(first.private.replaySHA256, quality.documentDigest(privReplay));
  const fixtureText = pubFixture.cases[0].candidate.text;
  assert.equal(JSON.stringify(first).includes(fixtureText), false);
});

test('profile matrix rejects noncomparable sources and tampering', () => {
  const pubFixture = loadFixture();
  const pubObservations = similarityObservations();
  const pubReplay = quality.replaySimilarityPolicies(pubFixture, pubObservations);
  const privFixture = privateFixture();
  const privObservations = privateSimilarityObservations();
  const privReplay = quality.replayPrivateSimilarityPolicies(privFixture, privObservations);
  const matrix = quality.comparePublicPrivateProfile(
    pubFixture,
    pubObservations,
    pubReplay,
    privFixture,
    privObservations,
    privReplay,
  );

  const mismatched = structuredClone(privObservations);
  mismatched.embeddingProfileFingerprint = 'c'.repeat(64);
  const mismatchedReplay = quality.replayPrivateSimilarityPolicies(privFixture, mismatched);
  assert.throws(
    () => quality.comparePublicPrivateProfile(
      pubFixture, pubObservations, pubReplay, privFixture, mismatched, mismatchedReplay,
    ),
    /embeddingProfileFingerprint/,
  );
  assert.throws(
    () => quality.comparePublicPrivateProfile(
      pubFixture, pubObservations, pubReplay, privFixture, privObservations, privReplay,
      {expectedCommit: 'd'.repeat(40)},
    ),
    /expected commit/,
  );

  const broken = structuredClone(matrix);
  broken.candidates[0].private.metrics.linkPrecision = 0.123;
  assert.throws(
    () => quality.validatePublicPrivateProfileMatrix(
      broken, pubFixture, pubObservations, pubReplay, privFixture, privObservations, privReplay,
    ),
    /deterministic recomputation/,
  );
});

test('profile matrix cli publishes owner-only and never overwrites', () => {
  withTempDir(root => {
    const bundle = join(root, 'matrix-bundle');
    assert.equal(
      quality.validatePrivateDirectoryDestination(bundle, 'profile matrix bundle'),
      resolvePathNonStrict(bundle),
    );
    mkdirSync(bundle, {mode: 0o700});
    assert.throws(
      () => quality.validatePrivateDirectoryDestination(bundle, 'profile matrix bundle'),
      /already exists/,
    );

    const paths = {
      publicFixture: join(root, 'public-fixture.json'),
      publicObservations: join(root, 'public-observations.json'),
      publicReplay: join(root, 'public-replay.json'),
      privateFixture: join(root, 'private-fixture.json'),
      privateObservations: join(root, 'private-observations.json'),
      privateReplay: join(root, 'private-replay.json'),
      matrix: join(root, 'profile-matrix.json'),
    };
    const docs = {
      publicFixture: loadFixture(),
      publicObservations: similarityObservations(),
      privateFixture: privateFixture(),
      privateObservations: privateSimilarityObservations(),
    };
    docs.publicReplay = quality.replaySimilarityPolicies(docs.publicFixture, docs.publicObservations);
    docs.privateReplay = quality.replayPrivateSimilarityPolicies(docs.privateFixture, docs.privateObservations);
    for (const [key, doc] of Object.entries(docs)) {
      writeFileSync(paths[key], JSON.stringify(doc), 'utf8');
      chmodSync(paths[key], 0o600);
    }

    const common = [
      '--public-fixture', paths.publicFixture,
      '--public-observations', paths.publicObservations,
      '--public-replay', paths.publicReplay,
      '--private-fixture', paths.privateFixture,
      '--private-observations', paths.privateObservations,
      '--private-replay', paths.privateReplay,
      '--expected-build', '0.9.0+1',
      '--expected-commit', 'b'.repeat(40),
    ];
    assert.equal(runMain(['compare-profile-matrix', ...common, '--output', paths.matrix]).code, 0);
    assert.equal(runMain(['validate-profile-matrix', ...common, '--matrix', paths.matrix]).code, 0);
    assert.equal(statSync(paths.matrix).mode & 0o777, 0o600);
    assert.equal(runMain(['compare-profile-matrix', ...common, '--output', paths.matrix]).code, 64);
  });
});

test('profile matrix runner is clean, atomic, and download free', () => {
  const runnerPath = join(ROOT, 'scripts', 'run-commitment-link-profile-matrix.sh');
  const runner = readFileSync(runnerPath, 'utf8');

  assert.equal(spawnSync('bash', ['-n', runnerPath]).status, 0);
  assert.ok(runner.split('git status --porcelain --untracked-files=all').length - 1 >= 2);
  assert.equal(runner.split('swift build -c release --product portavoz-cli').length - 1, 1);
  assert.equal(runner.split('--asset-download never').length - 1, 2);
  assert.equal(runner.includes('--asset-download if-needed'), false);
  assert.ok(runner.includes('compare-profile-matrix'));
  assert.ok(runner.includes('validate-profile-matrix'));
  assert.ok(runner.includes('mv "$stage" "$output"'));
});

test('fixture rejects link truth without exact owner', () => {
  const broken = structuredClone(loadFixture());
  const item = broken.cases.find(
    entry => entry.expected.linkableCommitmentIDs.length > 0 && entry.candidate.assignee.kind === 'person',
  );
  const targetId = item.expected.linkableCommitmentIDs[0];
  const target = item.targets.find(entry => entry.id === targetId);
  target.assignee = quality.owner('person', 'person-conflict');
  assert.throws(() => quality.validateFixture(broken), /exact ownership/);
});

test('fixture rejects semantic and link truth drift', () => {
  const broken = structuredClone(loadFixture());
  const item = broken.cases.find(entry => entry.expected.mustAbstain);
  item.expected.linkableCommitmentIDs = [item.targets[0].id];
  assert.throws(() => quality.validateFixture(broken), /semantically relevant|abstention truth/);
});

test('perfect control is explicitly review only', () => {
  const fixture = loadFixture();
  const [scorecard, details] = quality.evaluate(fixture, quality.controlObservations(fixture));

  assert.equal(scorecard.counts.cases, 36);
  assert.equal(scorecard.counts.linkableCases, 18);
  assert.equal(scorecard.counts.abstentionCases, 18);
  assert.equal(scorecard.counts.suggestions, 21);
  assert.equal(scorecard.metrics.semanticTargetRecallAt20, 1.0);
  assert.equal(scorecard.metrics.linkF1, 1.0);
  assert.equal(scorecard.metrics.abstentionAccuracy, 1.0);
  assert.equal(scorecard.metrics.supportedSuggestionRate, 1.0);
  assert.equal(scorecard.qualityDecision, 'review-required');
  assert.equal(scorecard.productDecision, 'not-evaluated');
  assert.equal(details.length, 36);

  const multiEvidenceCase = fixture.cases.find(item => item.targets.some(target => target.evidence.length === 2));
  const multiObservation = quality.controlObservations(fixture).observations.find(
    row => row.caseID === multiEvidenceCase.id,
  );
  assert.equal(multiObservation.suggestions[0].matchedEvidenceSegmentIDs.length, 2);
});

test('wrong-person suggestion is false and unsupported', () => {
  const fixture = loadFixture();
  const observations = quality.controlObservations(fixture);
  const item = fixture.cases.find(entry => entry.class === 'wrong-person');
  const observation = observations.observations.find(entry => entry.caseID === item.id);
  const target = item.targets[0];
  const hit = observation.semanticHitSegmentIDs[0];
  observation.suggestions = [{
    commitmentID: target.id,
    assignee: target.assignee,
    matchedEvidenceSegmentIDs: [hit],
    bestSemanticRank: 1,
  }];

  const [scorecard] = quality.evaluate(fixture, observations);
  assert.equal(scorecard.counts.falsePositiveSuggestions, 1);
  assert.equal(scorecard.counts.unsupportedSuggestions, 1);
  assert.equal(scorecard.metrics.falseSuggestionRate, 0.055556);
});

test('semantically wrong but policy valid suggestion is still false', () => {
  const fixture = loadFixture();
  const observations = quality.controlObservations(fixture);
  const item = fixture.cases.find(entry => entry.class === 'no-overlap');
  const observation = observations.observations.find(entry => entry.caseID === item.id);
  const target = item.targets[0];
  const hit = target.evidence[0].id;
  observation.semanticHitSegmentIDs = [hit];
  observation.suggestions = [{
    commitmentID: target.id,
    assignee: target.assignee,
    matchedEvidenceSegmentIDs: [hit],
    bestSemanticRank: 1,
  }];

  const [scorecard] = quality.evaluate(fixture, observations);
  assert.equal(scorecard.counts.falsePositiveSuggestions, 1);
  assert.equal(scorecard.counts.supportedSuggestions, 22);
  assert.equal(scorecard.counts.unsupportedSuggestions, 0);
  assert.ok(scorecard.metrics.linkPrecision < 1.0);
});

test('observation contract rejects missing, duplicate, and unknown evidence', () => {
  const fixture = loadFixture();
  const observations = quality.controlObservations(fixture);

  const missing = structuredClone(observations);
  missing.observations.pop();
  assert.throws(() => quality.validateObservations(missing, fixture), /exactly one/);

  const duplicate = structuredClone(observations);
  duplicate.observations[duplicate.observations.length - 1].caseID = duplicate.observations[0].caseID;
  assert.throws(() => quality.validateObservations(duplicate, fixture), /duplicate observation/);

  const unknown = structuredClone(observations);
  unknown.observations[0].semanticHitSegmentIDs = ['evidence-unknown'];
  assert.throws(() => quality.validateObservations(unknown, fixture), /unknown evidence/);
});

test('observation contract rejects over-bounded and drifted fixture', () => {
  const fixture = loadFixture();
  const observations = quality.controlObservations(fixture);

  const overBounded = structuredClone(observations);
  const firstSuggestions = overBounded.observations[0].suggestions;
  overBounded.observations[0].suggestions = [
    ...firstSuggestions, ...firstSuggestions, ...firstSuggestions, ...firstSuggestions,
  ];
  assert.throws(() => quality.validateObservations(overBounded, fixture), /bounded to three/);

  const drifted = structuredClone(observations);
  drifted.fixtureSHA256 = '0'.repeat(64);
  assert.throws(() => quality.validateObservations(drifted, fixture), /digest does not match/);
});

test('similarity contract binds profile provenance and stays non-serving', () => {
  const fixture = loadFixture();
  const observations = similarityObservations();
  assert.equal(quality.validateSimilarityObservations(observations, fixture), observations);
  assert.equal(observations.evaluationStatus, 'not-evaluated');
  assert.equal(observations.servingStatus, 'not-approved');
  assert.equal(observations.observations.length, 36);

  for (const [key, value, pattern] of [
    ['embeddingProfileFingerprint', 'short', /fingerprint/],
    ['build', 'invalid build', /build/],
    ['commit', 'ABC', /commit/],
    ['evaluationStatus', 'accepted', /not-evaluated/],
    ['servingStatus', 'approved', /not-approved/],
  ]) {
    const broken = structuredClone(observations);
    broken[key] = value;
    assert.throws(() => quality.validateSimilarityObservations(broken, fixture), pattern);
  }
});

test('similarity contract rejects unknown, duplicate, and misordered scores', () => {
  const fixture = loadFixture();
  const observations = similarityObservations();
  const rowIndex = observations.observations.findIndex(item => item.semanticHits.length >= 2);
  const row = observations.observations[rowIndex];

  for (const [mutate, pattern] of [
    [value => { value.observations[0].unexpected = true; }, /exactly/],
    [value => { value.observations[rowIndex].semanticHits[0].evidenceSegmentID = 'evidence-unknown'; }, /unknown/],
    [value => {
      value.observations[rowIndex].semanticHits.push(structuredClone(value.observations[rowIndex].semanticHits[0]));
    }, /duplicates/],
  ]) {
    const broken = structuredClone(observations);
    mutate(broken);
    assert.throws(() => quality.validateSimilarityObservations(broken, fixture), pattern);
  }

  for (const similarity of [Number.NaN, 1.1]) {
    const broken = structuredClone(observations);
    const brokenRow = broken.observations.find(item => item.caseID === row.caseID);
    brokenRow.semanticHits[0].similarity = similarity;
    assert.throws(() => quality.validateSimilarityObservations(broken, fixture), /finite cosine/);
  }

  const misordered = structuredClone(observations);
  const misorderedRow = misordered.observations.find(item => item.caseID === row.caseID);
  misorderedRow.semanticHits[0].similarity = 0.1;
  misorderedRow.semanticHits[1].similarity = 0.9;
  assert.throws(() => quality.validateSimilarityObservations(misordered, fixture), /descending similarity/);
});

test('policy replay enumerates distinct outcomes without selecting one', () => {
  const fixture = loadFixture();
  const observations = similarityObservations();
  const first = quality.replaySimilarityPolicies(fixture, observations);
  const second = quality.replaySimilarityPolicies(fixture, observations);

  assert.deepEqual(first, second);
  assert.equal(first.kind, quality.POLICY_REPLAY_KIND);
  assert.equal(first.sourceObservationSHA256, quality.documentDigest(observations));
  assert.equal(first.sweepGeneration, quality.POLICY_SWEEP_GENERATION);
  assert.equal(first.policyRule, quality.POLICY_RULE);
  assert.equal(first.candidateCount, 3);
  assert.deepEqual(first.candidates.map(row => row.minimumSimilarity), [-1.0, 0.85, 0.95]);
  assert.equal(first.candidates[0].admittedSuggestions, 21);
  assert.equal(first.candidates[first.candidates.length - 1].admittedSuggestions, 0);
  assert.equal(first.candidates[first.candidates.length - 1].rejectedSuggestions, 21);
  assert.equal(first.evaluationStatus, 'review-required');
  assert.equal(first.selectionStatus, 'not-selected');
  assert.equal(first.productDecision, 'not-evaluated');
  assert.equal(first.servingStatus, 'not-approved');
});

test('policy replay rejects unsupported baseline suggestions', () => {
  const fixture = loadFixture();
  const observations = similarityObservations();
  const suggestion = observations.observations.find(row => row.suggestions.length > 0).suggestions[0];
  suggestion.bestSemanticRank += 1;
  assert.throws(
    () => quality.replaySimilarityPolicies(fixture, observations),
    /unsupported legal suggestion/,
  );
});

test('policy replay keeps one candidate for an all-abstaining adapter', () => {
  const fixture = loadFixture();
  const observations = similarityObservations();
  for (const row of observations.observations) {
    row.suggestions = [];
  }
  const replay = quality.replaySimilarityPolicies(fixture, observations);
  assert.equal(replay.candidateCount, 1);
  assert.equal(replay.candidates[0].minimumSimilarity, -1.0);
  assert.equal(replay.candidates[0].admittedSuggestions, 0);
  assert.equal(replay.candidates[0].rejectedSuggestions, 0);
});

test('policy replay validation rejects tampering and source drift', () => {
  const fixture = loadFixture();
  const observations = similarityObservations();
  const replay = quality.replaySimilarityPolicies(fixture, observations);
  assert.equal(quality.validatePolicyReplay(replay, fixture, observations), replay);

  for (const mutate of [
    value => { value.selectionStatus = 'selected'; },
    value => { value.candidates[0].metrics.linkPrecision = 0.123; },
    value => { value.candidates.reverse(); },
  ]) {
    const broken = structuredClone(replay);
    mutate(broken);
    assert.throws(
      () => quality.validatePolicyReplay(broken, fixture, observations),
      /deterministic recomputation/,
    );
  }

  const drifted = structuredClone(observations);
  drifted.build = '0.9.0+2';
  assert.throws(
    () => quality.validatePolicyReplay(replay, fixture, drifted),
    /deterministic recomputation/,
  );
});

test('details output is owner-only and non-overwriting', () => {
  withTempDir(dir => {
    const path = join(dir, 'details.json');
    quality.writeJson(path, {safe: true}, {ownerOnly: true});
    assert.equal(statSync(path).mode & 0o777, 0o600);
    assert.throws(() => quality.writeJson(path, {safe: true}, {ownerOnly: true}), /already exists/);
  });
});

test('cli validate, control, and evaluate', () => {
  const fixture = loadFixture();
  withTempDir(dir => {
    const observationsPath = join(dir, 'observations.json');
    writeFileSync(observationsPath, JSON.stringify(quality.controlObservations(fixture)), 'utf8');
    const similarityPath = join(dir, 'similarity.json');
    writeFileSync(similarityPath, JSON.stringify(similarityObservations()), 'utf8');
    const detailsPath = join(dir, 'details.json');
    const replayPath = join(dir, 'policy-replay.json');

    assert.equal(runMain(['validate', '--fixture', FIXTURE]).code, 0);
    assert.equal(runMain(['control', '--fixture', FIXTURE]).code, 0);
    assert.equal(runMain(['validate-similarity', '--fixture', FIXTURE, '--observations', similarityPath]).code, 0);
    assert.equal(runMain([
      'replay-similarity', '--fixture', FIXTURE, '--observations', similarityPath, '--output', replayPath,
    ]).code, 0);
    assert.equal(runMain([
      'validate-policy-replay', '--fixture', FIXTURE, '--observations', similarityPath, '--replay', replayPath,
    ]).code, 0);
    assert.equal(runMain([
      'evaluate', '--fixture', FIXTURE, '--observations', observationsPath, '--details-output', detailsPath,
    ]).code, 0);

    assert.equal(statSync(detailsPath).isFile(), true);
    assert.equal(statSync(detailsPath).mode & 0o777, 0o600);
    assert.equal(statSync(replayPath).isFile(), true);
    assert.equal(statSync(replayPath).mode & 0o777, 0o600);
  });
});

test('make target emits one review-only scorecard', () => {
  const result = spawnSync('make', ['--no-print-directory', 'commitment-link-quality-control'], {
    cwd: ROOT,
    encoding: 'utf8',
  });
  assert.equal(result.status, 0, result.stderr);
  const scorecard = JSON.parse(result.stdout);
  assert.equal(scorecard.kind, quality.SCORECARD_KIND);
  assert.equal(scorecard.qualityDecision, 'review-required');
  assert.equal(scorecard.productDecision, 'not-evaluated');
});
