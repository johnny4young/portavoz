#!/usr/bin/env node
// Retain one explicit, non-serving commitment-link calibration review.

import {lstatSync, realpathSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as quality from './commitment_link_quality.mjs';
import {
  BaselineError,
  BaselineNotAdmissible,
  expandHome,
  readBoundedBytes,
  requireSourceCheckout,
  resolvePathNonStrict,
  runCommand,
  sha256Bytes,
  validateCommit,
  validateOutputDestination,
  validateSha256,
  withdrawOutput,
  writeOwnerOnly,
} from './private_research_baseline.mjs';

export {BaselineError, BaselineNotAdmissible, quality, sha256Bytes};

const SCRIPT_DIRECTORY = dirname(fileURLToPath(import.meta.url));
export const REPOSITORY = resolve(SCRIPT_DIRECTORY, '..');
export const DEFAULT_CONTRACT = join(
  REPOSITORY,
  'docs',
  'evidence',
  'commitment-link-policy-review-admission.json',
);
export const PUBLIC_FIXTURE = join(
  REPOSITORY,
  'Fixtures',
  'CommitmentLinkQuality',
  'public-synthetic-v1.json',
);
export const REVIEW_KIND = 'commitment-link-policy-calibration-review';
export const BUNDLE_FILES = Object.freeze({
  publicObservations: 'public-similarity.json',
  publicReplay: 'public-policy-replay.json',
  privateObservations: 'private-similarity.json',
  privateReplay: 'private-policy-replay.json',
  matrix: 'profile-matrix.json',
});

const CONTRACT_KEYS = Object.freeze([
  'schemaVersion',
  'receiptSchemaVersion',
  'matrixSchemaVersion',
  'reviewPolicyVersion',
  'requiredReviewAcknowledgement',
  'requiredMatrixEvaluationStatus',
  'requiredMatrixSelectionStatus',
  'authority',
  'selectionStatus',
  'qualityFloorStatus',
  'qualityFloorMeaning',
  'productDecision',
  'servingStatus',
  'maximumArtifactBytes',
  'maximumReceiptBytes',
]);

const RECEIPT_KEYS = Object.freeze([
  'schemaVersion',
  'kind',
  'reviewPolicyVersion',
  'reviewAcknowledgement',
  'authority',
  'sourceCommit',
  'build',
  'embeddingProfileFingerprint',
  'matrixFileSHA256',
  'matrixDocumentSHA256',
  'matrixAuthorities',
  'selectedCandidateID',
  'minimumSimilarity',
  'acceptedQualityFloor',
  'qualityFloorMeaning',
  'selectionStatus',
  'qualityFloorStatus',
  'productDecision',
  'servingStatus',
]);

export class ReviewError extends BaselineError {
  constructor(message) {
    super(message);
    this.name = 'ReviewError';
  }
}

export class ReviewNotAdmissible extends ReviewError {
  constructor(message) {
    super(message);
    this.name = 'ReviewNotAdmissible';
  }
}

function deepEqual(left, right) {
  if (Object.is(left, right)) {
    return true;
  }
  if (typeof left === 'number' && typeof right === 'number') {
    return left === right;
  }
  if (left === null || right === null || typeof left !== 'object' || typeof right !== 'object') {
    return false;
  }
  if (Array.isArray(left) !== Array.isArray(right)) {
    return false;
  }
  if (Array.isArray(left)) {
    if (left.length !== right.length) {
      return false;
    }
    for (let index = 0; index < left.length; index += 1) {
      if (!deepEqual(left[index], right[index])) {
        return false;
      }
    }
    return true;
  }
  const leftKeys = Object.keys(left);
  const rightKeys = Object.keys(right);
  if (leftKeys.length !== rightKeys.length) {
    return false;
  }
  for (const key of leftKeys) {
    if (!Object.prototype.hasOwnProperty.call(right, key)) {
      return false;
    }
    if (!deepEqual(left[key], right[key])) {
      return false;
    }
  }
  return true;
}

export function loadContract(filePath = DEFAULT_CONTRACT) {
  let contract;
  try {
    contract = quality.exactObject(
      quality.loadJson(filePath, 'commitment-link review admission contract'),
      'commitment-link review admission contract',
      CONTRACT_KEYS,
    );
  } catch (error) {
    if (error instanceof quality.CommitmentLinkQualityError) {
      throw new ReviewError(error.message);
    }
    throw error;
  }
  const integerValues = {
    schemaVersion: 1,
    receiptSchemaVersion: 1,
    matrixSchemaVersion: 1,
    maximumArtifactBytes: 4_194_304,
    maximumReceiptBytes: 2_097_152,
  };
  for (const [key, expected] of Object.entries(integerValues)) {
    const value = contract[key];
    if (typeof value !== 'number' || !Number.isInteger(value) || value !== expected) {
      throw new ReviewError(`commitment-link review ${key} is not supported`);
    }
  }
  const expectedValues = {
    reviewPolicyVersion: 'explicit-human-matrix-digest-source-and-candidate-v1',
    requiredReviewAcknowledgement: 'selected-candidate-metrics-reviewed-no-serving-approval-v1',
    requiredMatrixEvaluationStatus: 'review-required',
    requiredMatrixSelectionStatus: 'not-selected',
    authority: 'private-commitment-link-calibration-only',
    selectionStatus: 'owner-selected-for-evaluation',
    qualityFloorStatus: 'accepted-for-confirmation-evaluation',
    qualityFloorMeaning: 'selected-candidate-observed-metrics-v1',
    productDecision: 'not-evaluated',
    servingStatus: 'not-approved',
  };
  for (const [key, expected] of Object.entries(expectedValues)) {
    if (contract[key] !== expected) {
      throw new ReviewError(`commitment-link review ${key} is not supported`);
    }
  }
  return contract;
}

export function validateReviewAcknowledgement(value, contract) {
  let acknowledgement;
  try {
    acknowledgement = quality.boundedText(value, 'accepted commitment-link review acknowledgement', 96);
  } catch (error) {
    if (error instanceof quality.CommitmentLinkQualityError) {
      throw new ReviewError(error.message);
    }
    throw error;
  }
  if (acknowledgement !== contract.requiredReviewAcknowledgement) {
    throw new ReviewError('commitment-link review acknowledgement is inconsistent');
  }
  return acknowledgement;
}

export function validateCandidateId(value) {
  try {
    return quality.safeId(value, 'selected commitment-link candidate');
  } catch (error) {
    if (error instanceof quality.CommitmentLinkQualityError) {
      throw new ReviewError(error.message);
    }
    throw error;
  }
}

export function validateBundleDirectory(inputPath) {
  const expanded = expandHome(inputPath);
  let metadata;
  try {
    metadata = lstatSync(expanded);
  } catch {
    throw new ReviewError('commitment-link profile matrix bundle was not found');
  }
  if (metadata.isSymbolicLink()) {
    throw new ReviewError('commitment-link profile matrix bundle must not be a symbolic link');
  }
  if (!metadata.isDirectory()) {
    throw new ReviewError('commitment-link profile matrix bundle must be a directory');
  }
  if ((metadata.mode & 0o777) !== 0o700) {
    throw new ReviewError('commitment-link profile matrix bundle must be mode 0700');
  }
  try {
    return realpathSync(expanded);
  } catch {
    throw new ReviewError('commitment-link profile matrix bundle could not be resolved');
  }
}

export function loadReviewSources(bundlePath, privateFixturePath, contract) {
  const bundle = validateBundleDirectory(bundlePath);
  let privatePath;
  let paths;
  let publicFixtureDoc;
  let privateFixtureDoc;
  let documents;
  let matrix;
  try {
    privatePath = quality.validatePrivateFixturePath(privateFixturePath);
    paths = {};
    for (const [key, filename] of Object.entries(BUNDLE_FILES)) {
      paths[key] = quality.validateOwnerOnlyPrivatePath(
        join(bundle, filename),
        `commitment-link review ${key}`,
      );
    }
    publicFixtureDoc = quality.validateFixture(quality.loadJson(PUBLIC_FIXTURE, 'public fixture'));
    if (!deepEqual(publicFixtureDoc, quality.publicFixture())) {
      throw new quality.CommitmentLinkQualityError('public fixture does not match the canonical authority');
    }
    privateFixtureDoc = quality.validatePrivateFixture(quality.loadJson(privatePath, 'private fixture'));
    documents = {};
    for (const [key, filePath] of Object.entries(paths)) {
      documents[key] = quality.loadJson(
        filePath,
        `commitment-link review ${key}`,
        contract.maximumArtifactBytes,
      );
    }
    matrix = quality.validatePublicPrivateProfileMatrix(
      documents.matrix,
      publicFixtureDoc,
      documents.publicObservations,
      documents.publicReplay,
      privateFixtureDoc,
      documents.privateObservations,
      documents.privateReplay,
    );
  } catch (error) {
    if (error instanceof quality.CommitmentLinkQualityError) {
      throw new ReviewError(error.message);
    }
    throw error;
  }

  let matrixFile;
  try {
    matrixFile = readBoundedBytes(
      paths.matrix,
      'commitment-link profile matrix',
      contract.maximumArtifactBytes,
    );
  } catch (error) {
    if (error instanceof BaselineError) {
      throw new ReviewError(error.message);
    }
    throw error;
  }

  return {
    sources: {
      publicFixture: publicFixtureDoc,
      privateFixture: privateFixtureDoc,
      ...documents,
      matrix,
    },
    paths: {privateFixture: privatePath, ...paths},
    matrixFile,
  };
}

export function buildReviewReceipt(
  matrix,
  contract,
  {
    matrixFileSha256,
    acceptedMatrixSha256,
    acceptedSourceCommit,
    selectedCandidateId,
    acceptedReviewAcknowledgement,
  },
) {
  if (matrix.schemaVersion !== contract.matrixSchemaVersion) {
    throw new ReviewError('commitment-link matrix schema is inconsistent');
  }
  if (matrix.evaluationStatus !== contract.requiredMatrixEvaluationStatus) {
    throw new ReviewNotAdmissible('commitment-link matrix is not review-required');
  }
  if (matrix.selectionStatus !== contract.requiredMatrixSelectionStatus) {
    throw new ReviewNotAdmissible('commitment-link matrix already has a selection');
  }
  if (matrix.productDecision !== 'not-evaluated' || matrix.servingStatus !== 'not-approved') {
    throw new ReviewNotAdmissible('commitment-link matrix has product authority');
  }

  const checkedMatrixFileSha = validateSha256(matrixFileSha256, 'commitment-link matrix file digest');
  const checkedAcceptedSha = validateSha256(acceptedMatrixSha256, 'accepted commitment-link matrix digest');
  if (checkedMatrixFileSha !== checkedAcceptedSha) {
    throw new ReviewError('accepted commitment-link matrix digest is inconsistent');
  }
  const checkedCommit = validateCommit(acceptedSourceCommit, 'accepted source commit');
  if (matrix.sourceCommit !== checkedCommit) {
    throw new ReviewError('accepted source commit does not match the matrix');
  }
  const acknowledgement = validateReviewAcknowledgement(acceptedReviewAcknowledgement, contract);
  const candidateId = validateCandidateId(selectedCandidateId);
  const matches = matrix.candidates.filter(candidate => candidate.candidateID === candidateId);
  if (matches.length !== 1) {
    throw new ReviewNotAdmissible('selected commitment-link candidate is absent from the matrix');
  }
  const candidate = matches[0];
  if (candidate.public.admittedSuggestions < 1 || candidate.private.admittedSuggestions < 1) {
    throw new ReviewNotAdmissible('selected commitment-link candidate admits no suggestions');
  }

  return {
    schemaVersion: contract.receiptSchemaVersion,
    kind: REVIEW_KIND,
    reviewPolicyVersion: contract.reviewPolicyVersion,
    reviewAcknowledgement: acknowledgement,
    authority: contract.authority,
    sourceCommit: matrix.sourceCommit,
    build: matrix.build,
    embeddingProfileFingerprint: matrix.embeddingProfileFingerprint,
    matrixFileSHA256: checkedMatrixFileSha,
    matrixDocumentSHA256: quality.documentDigest(matrix),
    matrixAuthorities: {
      public: structuredClone(matrix.public),
      private: structuredClone(matrix.private),
    },
    selectedCandidateID: candidateId,
    minimumSimilarity: candidate.minimumSimilarity,
    acceptedQualityFloor: {
      public: structuredClone(candidate.public),
      private: structuredClone(candidate.private),
    },
    qualityFloorMeaning: contract.qualityFloorMeaning,
    selectionStatus: contract.selectionStatus,
    qualityFloorStatus: contract.qualityFloorStatus,
    productDecision: contract.productDecision,
    servingStatus: contract.servingStatus,
  };
}

export function validateReviewReceipt(document, matrix, contract, {matrixFileSha256}) {
  try {
    quality.exactObject(document, 'commitment-link review receipt', RECEIPT_KEYS);
  } catch (error) {
    if (error instanceof quality.CommitmentLinkQualityError) {
      throw new ReviewError(error.message);
    }
    throw error;
  }
  const expected = buildReviewReceipt(matrix, contract, {
    matrixFileSha256,
    acceptedMatrixSha256: document.matrixFileSHA256,
    acceptedSourceCommit: document.sourceCommit,
    selectedCandidateId: document.selectedCandidateID,
    acceptedReviewAcknowledgement: document.reviewAcknowledgement,
  });
  if (!deepEqual(document, expected)) {
    throw new ReviewError('commitment-link review does not match deterministic recomputation');
  }
  return document;
}

export function admitReview(
  bundlePath,
  privateFixturePath,
  outputPath,
  {
    acceptedMatrixSha256,
    acceptedSourceCommit,
    selectedCandidateId,
    acceptedReviewAcknowledgement,
    root = REPOSITORY,
    contractPath = DEFAULT_CONTRACT,
    runner = runCommand,
  },
) {
  const contract = loadContract(contractPath);
  const checkedMatrixSha = validateSha256(acceptedMatrixSha256, 'accepted commitment-link matrix digest');
  const checkedCommit = validateCommit(acceptedSourceCommit, 'accepted source commit');
  const checkedCandidate = validateCandidateId(selectedCandidateId);
  const checkedAck = validateReviewAcknowledgement(acceptedReviewAcknowledgement, contract);
  const resolvedRoot = resolvePathNonStrict(root);
  requireSourceCheckout(resolvedRoot, checkedCommit, runner);
  const {sources, paths, matrixFile} = loadReviewSources(bundlePath, privateFixturePath, contract);
  const matrixFileSha256 = sha256Bytes(matrixFile);
  const receipt = buildReviewReceipt(sources.matrix, contract, {
    matrixFileSha256,
    acceptedMatrixSha256: checkedMatrixSha,
    acceptedSourceCommit: checkedCommit,
    selectedCandidateId: checkedCandidate,
    acceptedReviewAcknowledgement: checkedAck,
  });
  validateReviewReceipt(receipt, sources.matrix, contract, {matrixFileSha256});
  const output = validateOutputDestination(outputPath, Object.values(paths), resolvedRoot, runner);
  requireSourceCheckout(resolvedRoot, checkedCommit, runner);
  writeOwnerOnly(output, receipt, contract.maximumReceiptBytes);
  try {
    requireSourceCheckout(resolvedRoot, checkedCommit, runner);
  } catch (error) {
    if (error instanceof BaselineError) {
      withdrawOutput(output);
    }
    throw error;
  }
  return {receipt, output};
}

export function validateRetainedReview(
  bundlePath,
  privateFixturePath,
  receiptPath,
  {contractPath = DEFAULT_CONTRACT} = {},
) {
  const contract = loadContract(contractPath);
  const {sources, matrixFile} = loadReviewSources(bundlePath, privateFixturePath, contract);
  let review;
  try {
    const reviewPath = quality.validateOwnerOnlyPrivatePath(receiptPath, 'commitment-link review receipt');
    review = quality.loadJson(
      reviewPath,
      'commitment-link review receipt',
      contract.maximumReceiptBytes,
    );
  } catch (error) {
    if (error instanceof quality.CommitmentLinkQualityError) {
      throw new ReviewError(error.message);
    }
    throw error;
  }
  return validateReviewReceipt(review, sources.matrix, contract, {
    matrixFileSha256: sha256Bytes(matrixFile),
  });
}

function parseArguments(argv) {
  if (argv.length === 0) {
    throw new ReviewError('command is required: admit or validate');
  }
  const command = argv[0];
  const rest = argv.slice(1);
  const options = {
    command,
    bundle: null,
    privateFixture: null,
    contract: DEFAULT_CONTRACT,
    output: null,
    acceptMatrixSha256: null,
    acceptSourceCommit: null,
    selectCandidate: null,
    acceptReviewAcknowledgement: null,
    receipt: null,
  };
  const flagMap = {
    '--bundle': 'bundle',
    '--private-fixture': 'privateFixture',
    '--contract': 'contract',
    '--output': 'output',
    '--accept-matrix-sha256': 'acceptMatrixSha256',
    '--accept-source-commit': 'acceptSourceCommit',
    '--select-candidate': 'selectCandidate',
    '--accept-review-acknowledgement': 'acceptReviewAcknowledgement',
    '--receipt': 'receipt',
  };
  for (let index = 0; index < rest.length; index += 1) {
    const token = rest[index];
    if (!Object.prototype.hasOwnProperty.call(flagMap, token)) {
      throw new ReviewError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= rest.length) {
      throw new ReviewError(`option ${token} requires a value`);
    }
    options[flagMap[token]] = rest[index + 1];
    index += 1;
  }
  const required = command === 'admit'
    ? [
      'bundle', 'privateFixture', 'output',
      'acceptMatrixSha256', 'acceptSourceCommit',
      'selectCandidate', 'acceptReviewAcknowledgement',
    ]
    : command === 'validate'
      ? ['bundle', 'privateFixture', 'receipt']
      : null;
  if (required === null) {
    throw new ReviewError(`unknown command: ${command}`);
  }
  for (const field of required) {
    if (options[field] === null) {
      throw new ReviewError(`missing required option for ${command}: ${field}`);
    }
  }
  return options;
}

export function main(
  argv = process.argv.slice(2),
  {root = REPOSITORY, runner = runCommand, stdout = process.stdout, stderr = process.stderr} = {},
) {
  try {
    const options = parseArguments(argv);
    if (options.command === 'admit') {
      const {output} = admitReview(options.bundle, options.privateFixture, options.output, {
        acceptedMatrixSha256: options.acceptMatrixSha256,
        acceptedSourceCommit: options.acceptSourceCommit,
        selectedCandidateId: options.selectCandidate,
        acceptedReviewAcknowledgement: options.acceptReviewAcknowledgement,
        root,
        contractPath: options.contract,
        runner,
      });
      stdout.write(`Retained commitment-link calibration review: ${output}\n`);
      return 0;
    }
    const review = validateRetainedReview(options.bundle, options.privateFixture, options.receipt, {
      contractPath: options.contract,
    });
    stdout.write(`Validated commitment-link calibration review: ${review.selectedCandidateID}\n`);
    return 0;
  } catch (error) {
    if (error instanceof ReviewNotAdmissible) {
      stderr.write(`commitment-link review not admitted: ${error.message}\n`);
      return 1;
    }
    if (error instanceof ReviewError || error instanceof BaselineError) {
      stderr.write(`commitment-link review error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
