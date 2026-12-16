import assert from 'node:assert/strict';
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';
import * as review from './commitment_link_policy_review.mjs';
import {resolvePathNonStrict} from './private_research_baseline.mjs';

const {quality} = review;
const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const FIXTURE = join(ROOT, 'Fixtures', 'CommitmentLinkQuality', 'public-synthetic-v1.json');
const COMMIT = 'b'.repeat(40);
const ACKNOWLEDGEMENT = 'selected-candidate-metrics-reviewed-no-serving-approval-v1';

function withTempDir(run) {
  const dir = mkdtempSync(join(tmpdir(), 'commitment-link-review-'));
  try {
    return run(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function makeFakeGitRunner(commit, {dirtyAfterStatus = null} = {}) {
  let statusCalls = 0;
  return command => {
    if (command[0] === 'git' && command[1] === 'status') {
      statusCalls += 1;
      const dirty = dirtyAfterStatus !== null && statusCalls >= dirtyAfterStatus;
      return {returncode: 0, stdout: dirty ? ' M changed\n' : '', stderr: ''};
    }
    if (command.length === 3 && command[0] === 'git' && command[1] === 'rev-parse' && command[2] === 'HEAD') {
      return {returncode: 0, stdout: `${commit}\n`, stderr: ''};
    }
    if (command[0] === 'git' && command[1] === 'check-ignore') {
      return {returncode: 0, stdout: '', stderr: ''};
    }
    throw new Error(`unexpected command: ${command.join(' ')}`);
  };
}

function publicFixtureDoc() {
  return quality.validateFixture(quality.loadJson(FIXTURE, 'fixture'));
}

function similarityObservations() {
  const fixture = publicFixtureDoc();
  const control = quality.controlObservations(fixture);
  return {
    schemaVersion: 1,
    kind: quality.SIMILARITY_OBSERVATION_KIND,
    fixtureGeneration: fixture.generation,
    fixtureSHA256: quality.fixtureDigest(fixture),
    adapter: 'product-accelerate-exact-scored-v1',
    embeddingProfileFingerprint: 'a'.repeat(64),
    build: '0.9.0+1',
    commit: COMMIT,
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

function privateFixtureDoc() {
  const fixture = publicFixtureDoc();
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

function privateObservations() {
  const fixture = privateFixtureDoc();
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

function buildDocuments() {
  const pubFixture = publicFixtureDoc();
  const pubObs = similarityObservations();
  const pubReplay = quality.replaySimilarityPolicies(pubFixture, pubObs);
  const privFixture = privateFixtureDoc();
  const privObs = privateObservations();
  const privReplay = quality.replayPrivateSimilarityPolicies(privFixture, privObs);
  const matrix = quality.comparePublicPrivateProfile(
    pubFixture,
    pubObs,
    pubReplay,
    privFixture,
    privObs,
    privReplay,
  );
  return {
    publicObservations: pubObs,
    publicReplay: pubReplay,
    privateObservations: privObs,
    privateReplay: privReplay,
    matrix,
    privateFixture: privFixture,
  };
}

function writeSources(root) {
  const documents = buildDocuments();
  const privateFixturePath = join(root, 'private-fixture.json');
  writeFileSync(privateFixturePath, `${JSON.stringify(documents.privateFixture, null, 2)}\n`, 'utf8');
  chmodSync(privateFixturePath, 0o600);
  const bundle = join(root, 'profile-matrix');
  mkdirSync(bundle, {mode: 0o700});
  chmodSync(bundle, 0o700);
  const paths = {};
  for (const [key, filename] of Object.entries(review.BUNDLE_FILES)) {
    const filePath = join(bundle, filename);
    writeFileSync(filePath, `${JSON.stringify(documents[key], null, 2)}\n`, 'utf8');
    chmodSync(filePath, 0o600);
    paths[key] = filePath;
  }
  const matrixBytes = readFileSync(paths.matrix);
  return {
    bundle,
    privateFixture: privateFixturePath,
    paths,
    matrixDocumentSha: quality.documentDigest(documents.matrix),
    matrixFileSha: review.sha256Bytes(matrixBytes),
  };
}

test('review accepts exact candidate metrics without serving authority', () => {
  const documents = buildDocuments();
  const {matrix} = documents;
  const contract = review.loadContract();
  const receipt = review.buildReviewReceipt(matrix, contract, {
    matrixFileSha256: 'c'.repeat(64),
    acceptedMatrixSha256: 'c'.repeat(64),
    acceptedSourceCommit: COMMIT,
    selectedCandidateId: 'matrix-candidate-001',
    acceptedReviewAcknowledgement: ACKNOWLEDGEMENT,
  });

  assert.equal(receipt.kind, review.REVIEW_KIND);
  assert.equal(receipt.selectionStatus, 'owner-selected-for-evaluation');
  assert.equal(receipt.qualityFloorStatus, 'accepted-for-confirmation-evaluation');
  assert.equal(receipt.productDecision, 'not-evaluated');
  assert.equal(receipt.servingStatus, 'not-approved');
  const candidate = matrix.candidates[0];
  assert.deepEqual(receipt.acceptedQualityFloor, {public: candidate.public, private: candidate.private});
  assert.equal(review.validateReviewReceipt(receipt, matrix, contract, {matrixFileSha256: 'c'.repeat(64)}), receipt);
  const privateText = documents.privateFixture.cases[0].candidate.text;
  assert.equal(JSON.stringify(receipt).includes(privateText), false);
});

test('review rejects unacknowledged drift and empty candidate', () => {
  const {matrix} = buildDocuments();
  const contract = review.loadContract();
  const base = {
    matrixFileSha256: 'c'.repeat(64),
    acceptedMatrixSha256: 'c'.repeat(64),
    acceptedSourceCommit: COMMIT,
    selectedCandidateId: 'matrix-candidate-001',
    acceptedReviewAcknowledgement: ACKNOWLEDGEMENT,
  };
  for (const [key, value, pattern] of [
    ['acceptedMatrixSha256', 'd'.repeat(64), /digest/],
    ['acceptedSourceCommit', 'e'.repeat(40), /source commit/],
    ['acceptedReviewAcknowledgement', 'reviewed', /acknowledgement/],
    ['selectedCandidateId', 'missing', /absent/],
  ]) {
    assert.throws(
      () => review.buildReviewReceipt(matrix, contract, {...base, [key]: value}),
      error => error instanceof review.ReviewError && pattern.test(error.message),
    );
  }

  const emptyCandidate = matrix.candidates[matrix.candidates.length - 1].candidateID;
  assert.throws(
    () => review.buildReviewReceipt(matrix, contract, {...base, selectedCandidateId: emptyCandidate}),
    error => error instanceof review.ReviewNotAdmissible && /admits no/.test(error.message),
  );
});

test('admission is owner-only, non-overwriting, and revalidatable', () => {
  withTempDir(root => {
    const {bundle, privateFixture, matrixFileSha} = writeSources(root);
    const output = join(root, 'private-evidence', 'policy-review.json');
    const runner = makeFakeGitRunner(COMMIT);

    const {receipt, output: retained} = review.admitReview(bundle, privateFixture, output, {
      acceptedMatrixSha256: matrixFileSha,
      acceptedSourceCommit: COMMIT,
      selectedCandidateId: 'matrix-candidate-001',
      acceptedReviewAcknowledgement: ACKNOWLEDGEMENT,
      root,
      runner,
    });

    assert.equal(retained, resolvePathNonStrict(output));
    assert.equal(statSync(retained).mode & 0o777, 0o600);
    assert.deepEqual(review.validateRetainedReview(bundle, privateFixture, retained), receipt);
    assert.throws(
      () => review.admitReview(bundle, privateFixture, output, {
        acceptedMatrixSha256: matrixFileSha,
        acceptedSourceCommit: COMMIT,
        selectedCandidateId: 'matrix-candidate-001',
        acceptedReviewAcknowledgement: ACKNOWLEDGEMENT,
        root,
        runner,
      }),
      error => error instanceof review.BaselineError && /already exists/.test(error.message),
    );
  });
});

test('admission withdraws receipt if checkout changes after publication', () => {
  withTempDir(root => {
    const {bundle, privateFixture, matrixFileSha} = writeSources(root);
    const output = join(root, 'private-evidence', 'policy-review.json');
    const runner = makeFakeGitRunner(COMMIT, {dirtyAfterStatus: 3});

    assert.throws(
      () => review.admitReview(bundle, privateFixture, output, {
        acceptedMatrixSha256: matrixFileSha,
        acceptedSourceCommit: COMMIT,
        selectedCandidateId: 'matrix-candidate-001',
        acceptedReviewAcknowledgement: ACKNOWLEDGEMENT,
        root,
        runner,
      }),
      error => error instanceof review.BaselineError && /must be clean/.test(error.message),
    );
    assert.equal(existsSync(output), false);
  });
});

test('contract and inputs fail closed', () => {
  const contract = review.loadContract();
  const broken = structuredClone(contract);
  broken.servingStatus = 'approved';
  withTempDir(dir => {
    const contractPath = join(dir, 'contract.json');
    writeFileSync(contractPath, JSON.stringify(broken), 'utf8');
    assert.throws(
      () => review.loadContract(contractPath),
      error => error instanceof review.ReviewError && /servingStatus/.test(error.message),
    );

    const {bundle, privateFixture, paths} = writeSources(dir);
    chmodSync(paths.matrix, 0o644);
    assert.throws(
      () => review.loadReviewSources(bundle, privateFixture, contract),
      error => error instanceof review.ReviewError && /mode-0600/.test(error.message),
    );

    chmodSync(paths.matrix, 0o600);
    const linkedBundle = join(dir, 'matrix-link');
    symlinkSync(bundle, linkedBundle, 'dir');
    assert.throws(
      () => review.loadReviewSources(linkedBundle, privateFixture, contract),
      error => error instanceof review.ReviewError && /symbolic link/.test(error.message),
    );
  });
});
