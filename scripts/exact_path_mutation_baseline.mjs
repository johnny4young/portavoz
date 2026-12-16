#!/usr/bin/env node
// Retain one explicitly reviewed exact-path mutation research baseline.

import {realpathSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as crossHost from './exact_path_mutation_cross_host.mjs';
import * as hostMatrix from './exact_path_mutation_matrix.mjs';
import {
  BaselineError,
  BaselineNotAdmissible,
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

export {BaselineError, BaselineNotAdmissible, crossHost, hostMatrix, sha256Bytes, validateOutputDestination};
export const foundation = hostMatrix.foundation;

export const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(REPOSITORY, 'docs', 'evidence', 'exact-path-mutation-baseline-admission.json');

export const ADMISSION_CONTRACT_KEYS = new Set([
  'schemaVersion',
  'baselineSchemaVersion',
  'scorecardSchemaVersion',
  'hostReceiptSchemaVersion',
  'reviewPolicyVersion',
  'requiredReviewAcknowledgement',
  'requiredScorecardOutcome',
  'authority',
  'engineDecision',
  'performanceDecision',
  'maximumReceiptStreamBytes',
  'maximumScorecardBytes',
  'maximumBaselineBytes',
]);

export const BASELINE_KEYS = new Set([
  'schemaVersion',
  'kind',
  'retainedAt',
  'reviewPolicyVersion',
  'reviewAcknowledgement',
  'authority',
  'engineDecision',
  'performanceDecision',
  'sourceCommit',
  'scorecardFileSHA256',
  'hostReceiptSetSHA256',
  'scorecard',
  'hostReceipts',
]);

export function loadContract(filePath, crossContract, hostContract) {
  let raw;
  try {
    raw = foundation.exactObject(
      foundation.readJson(filePath, 'mutation baseline admission contract'),
      ADMISSION_CONTRACT_KEYS,
      'mutation baseline admission contract',
    );
    for (const key of [
      'schemaVersion',
      'baselineSchemaVersion',
      'scorecardSchemaVersion',
      'hostReceiptSchemaVersion',
    ]) {
      foundation.integer(raw[key], `mutation admission.${key}`, 1);
    }
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  if (raw.schemaVersion !== 1 || raw.baselineSchemaVersion !== 1) {
    throw new BaselineError('mutation baseline admission schema is not supported');
  }
  if (raw.scorecardSchemaVersion !== crossContract.scorecardSchemaVersion) {
    throw new BaselineError('mutation baseline scorecard schema is inconsistent');
  }
  if (raw.hostReceiptSchemaVersion !== hostContract.hostReceiptSchemaVersion) {
    throw new BaselineError('mutation baseline host receipt schema is inconsistent');
  }
  const expectedValues = {
    reviewPolicyVersion: 'explicit-human-review-digest-and-source-v1',
    requiredReviewAcknowledgement: 'timings-reviewed-no-engine-decision-v1',
    requiredScorecardOutcome: 'review-required',
    authority: 'research-correction-cost-only',
    engineDecision: 'not-evaluated',
    performanceDecision: 'not-evaluated',
  };
  for (const [key, expected] of Object.entries(expectedValues)) {
    if (raw[key] !== expected) {
      throw new BaselineError(`mutation baseline ${key} is not supported`);
    }
  }
  for (const [key, expected] of [
    ['maximumReceiptStreamBytes', 1_048_576],
    ['maximumScorecardBytes', 524_288],
    ['maximumBaselineBytes', 2_097_152],
  ]) {
    let value;
    try {
      value = foundation.integer(raw[key], `mutation admission.${key}`, 1);
    } catch (error) {
      if (error instanceof hostMatrix.MatrixError) {
        throw new BaselineError(error.message);
      }
      throw error;
    }
    if (value !== expected) {
      throw new BaselineError(`mutation baseline ${key} is not supported`);
    }
  }
  return raw;
}

export function parseJsonBytes(data, label) {
  let text;
  try {
    text = new TextDecoder('utf-8', {fatal: true}).decode(data);
  } catch {
    throw new BaselineError(`${label} is not valid UTF-8 JSON`);
  }
  return foundation.parseStrictJsonLine(text, label, BaselineError);
}

export function readBoundedJson(filePath, label, maximumBytes) {
  const data = readBoundedBytes(filePath, label, maximumBytes);
  return {
    document: parseJsonBytes(data, label),
    data,
  };
}

export function readBoundedReceipts(filePath, maximumBytes) {
  const data = readBoundedBytes(filePath, 'mutation host receipt stream', maximumBytes);
  let text;
  try {
    text = new TextDecoder('utf-8', {fatal: true}).decode(data);
  } catch {
    throw new BaselineError('mutation host receipt stream is not valid UTF-8 JSONL');
  }
  try {
    return crossHost.parseReceipts(text);
  } catch (error) {
    if (error instanceof crossHost.CrossHostMutationError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
}

export function canonicalBytes(value, label) {
  try {
    return Buffer.from(crossHost.canonicalDocument(value, label), 'utf8');
  } catch (error) {
    if (error instanceof crossHost.CrossHostMutationError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
}

export function canonicalScorecardFileBytes(value) {
  return Buffer.concat([canonicalBytes(value, 'mutation cross-host scorecard'), Buffer.from('\n', 'utf8')]);
}

export function retainedTimestamp(value = null) {
  const timestamp = value || new Date().toISOString();
  try {
    return foundation.utcTimestamp(timestamp, 'mutation baseline.retainedAt');
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
}

export function validatedReceiptsInProfileOrder(rawReceipts, crossContract, hostContract, profiles) {
  const validated = [];
  for (let index = 0; index < rawReceipts.length; index += 1) {
    try {
      validated.push(
        hostMatrix.validateHostReceipt(
          rawReceipts[index],
          hostContract,
          profiles,
          `mutation host receipts[${index}]`,
        ),
      );
    } catch (error) {
      if (error instanceof hostMatrix.MatrixError) {
        throw new BaselineError(error.message);
      }
      throw error;
    }
  }
  const byProfile = new Map(validated.map(receipt => [receipt.hostProfile, receipt]));
  const required = crossContract.requiredHostProfiles;
  const requiredSet = new Set(required);
  const coverageMatches = validated.length === required.length
    && byProfile.size === requiredSet.size
    && required.every(profile => byProfile.has(profile));
  if (!coverageMatches) {
    throw new BaselineError('mutation baseline receipts lost canonical profile coverage');
  }
  return required.map(profile => structuredClone(byProfile.get(profile)));
}

export function scorecardSourceCommit(scorecard) {
  const commits = scorecard.comparability.sourceCommits;
  if (!Array.isArray(commits) || commits.length !== 1) {
    throw new BaselineNotAdmissible('mutation scorecard does not identify one source commit');
  }
  return validateCommit(commits[0], 'mutation scorecard source commit');
}

export function validateReviewAcknowledgement(value, admissionContract) {
  let acknowledgement;
  try {
    acknowledgement = foundation.boundedString(value, 'accepted mutation review acknowledgement', 96);
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  if (acknowledgement !== admissionContract.requiredReviewAcknowledgement) {
    throw new BaselineError('mutation review acknowledgement is inconsistent');
  }
  return acknowledgement;
}

export function buildBaseline(
  rawScorecard,
  rawReceipts,
  admissionContract,
  crossContract,
  hostContract,
  profiles,
  {
    scorecardFileSha256,
    acceptedSourceCommit,
    acceptedReviewAcknowledgement,
    retainedAt = null,
  },
) {
  let scorecard;
  try {
    scorecard = crossHost.validateScorecardAgainstReceipts(
      rawScorecard,
      rawReceipts,
      crossContract,
      hostContract,
      profiles,
    );
  } catch (error) {
    if (error instanceof crossHost.CrossHostMutationError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  if (scorecard.outcome !== admissionContract.requiredScorecardOutcome) {
    throw new BaselineNotAdmissible('mutation cross-host scorecard is blocked');
  }
  const acknowledgement = validateReviewAcknowledgement(acceptedReviewAcknowledgement, admissionContract);
  const sourceCommit = scorecardSourceCommit(scorecard);
  const checkedCommit = validateCommit(acceptedSourceCommit, 'accepted source commit');
  if (sourceCommit !== checkedCommit) {
    throw new BaselineError('accepted source commit does not match the scorecard');
  }
  const checkedScorecardSha = validateSha256(scorecardFileSha256, 'accepted mutation scorecard digest');
  const expectedScorecardSha = sha256Bytes(canonicalScorecardFileBytes(scorecard));
  if (checkedScorecardSha !== expectedScorecardSha) {
    throw new BaselineError('accepted mutation scorecard digest is inconsistent');
  }
  const receipts = validatedReceiptsInProfileOrder(rawReceipts, crossContract, hostContract, profiles);
  const baseline = {
    schemaVersion: admissionContract.baselineSchemaVersion,
    kind: 'exact-path-mutation-cross-host-research-baseline',
    retainedAt: retainedTimestamp(retainedAt),
    reviewPolicyVersion: admissionContract.reviewPolicyVersion,
    reviewAcknowledgement: acknowledgement,
    authority: admissionContract.authority,
    engineDecision: admissionContract.engineDecision,
    performanceDecision: admissionContract.performanceDecision,
    sourceCommit,
    scorecardFileSHA256: checkedScorecardSha,
    hostReceiptSetSHA256: sha256Bytes(canonicalBytes(receipts, 'mutation host receipt set')),
    scorecard: structuredClone(scorecard),
    hostReceipts: receipts,
  };
  if (canonicalBytes(baseline, 'mutation baseline').length > admissionContract.maximumBaselineBytes) {
    throw new BaselineError('mutation baseline exceeds its size limit');
  }
  return baseline;
}

export function validateBaseline(raw, admissionContract, crossContract, hostContract, profiles) {
  let baseline;
  try {
    baseline = foundation.exactObject(raw, BASELINE_KEYS, 'mutation baseline');
    const schema = foundation.integer(baseline.schemaVersion, 'mutation baseline.schemaVersion', 1);
    if (schema !== admissionContract.baselineSchemaVersion) {
      throw new BaselineError('mutation baseline schema is not supported');
    }
    if (baseline.kind !== 'exact-path-mutation-cross-host-research-baseline') {
      throw new BaselineError('mutation baseline kind is not supported');
    }
    foundation.utcTimestamp(baseline.retainedAt, 'mutation baseline.retainedAt');
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  for (const key of ['reviewPolicyVersion', 'authority', 'engineDecision', 'performanceDecision']) {
    if (baseline[key] !== admissionContract[key]) {
      throw new BaselineError(`mutation baseline ${key} is inconsistent`);
    }
  }
  validateReviewAcknowledgement(baseline.reviewAcknowledgement, admissionContract);
  const sourceCommit = validateCommit(baseline.sourceCommit, 'mutation baseline sourceCommit');
  const receipts = baseline.hostReceipts;
  if (!Array.isArray(receipts)) {
    throw new BaselineError('mutation baseline hostReceipts must be an array');
  }
  const canonicalReceipts = validatedReceiptsInProfileOrder(receipts, crossContract, hostContract, profiles);
  if (
    !canonicalBytes(receipts, 'mutation baseline host receipts').equals(
      canonicalBytes(canonicalReceipts, 'canonical mutation host receipts'),
    )
  ) {
    throw new BaselineError('mutation baseline host receipts are not in canonical profile order');
  }
  let scorecard;
  try {
    scorecard = crossHost.validateScorecardAgainstReceipts(
      baseline.scorecard,
      receipts,
      crossContract,
      hostContract,
      profiles,
    );
  } catch (error) {
    if (error instanceof crossHost.CrossHostMutationError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  if (scorecard.outcome !== admissionContract.requiredScorecardOutcome) {
    throw new BaselineNotAdmissible('mutation baseline scorecard is blocked');
  }
  if (scorecardSourceCommit(scorecard) !== sourceCommit) {
    throw new BaselineError('mutation baseline sourceCommit is inconsistent');
  }
  const expectedDigests = [
    ['scorecardFileSHA256', sha256Bytes(canonicalScorecardFileBytes(scorecard))],
    ['hostReceiptSetSHA256', sha256Bytes(canonicalBytes(receipts, 'mutation baseline host receipt set'))],
  ];
  for (const [key, expected] of expectedDigests) {
    const value = validateSha256(baseline[key], `mutation baseline ${key}`);
    if (value !== expected) {
      throw new BaselineError(`mutation baseline ${key} is inconsistent`);
    }
  }
  if (canonicalBytes(baseline, 'mutation baseline').length > admissionContract.maximumBaselineBytes) {
    throw new BaselineError('mutation baseline exceeds its size limit');
  }
  return baseline;
}

export function admitBaseline(
  receiptPath,
  scorecardPath,
  outputPath,
  {
    acceptedScorecardSha256,
    acceptedSourceCommit,
    acceptedReviewAcknowledgement,
    root = REPOSITORY,
    contractPath = DEFAULT_CONTRACT,
    crossContractPath = crossHost.DEFAULT_CONTRACT,
    hostContractPath = hostMatrix.DEFAULT_CONTRACT,
    resourceContractPath = hostMatrix.DEFAULT_RESOURCE_CONTRACT,
    runner = runCommand,
    retainedAt = null,
  },
) {
  const checkedScorecardSha = validateSha256(acceptedScorecardSha256, 'accepted mutation scorecard digest');
  const checkedCommit = validateCommit(acceptedSourceCommit, 'accepted source commit');
  const resolvedRoot = resolvePathNonStrict(root);
  let hostContract;
  let profiles;
  let crossContract;
  try {
    hostContract = hostMatrix.loadContract(hostContractPath);
    profiles = foundation.loadProfiles(resourceContractPath);
    crossContract = crossHost.loadContract(crossContractPath, hostContract);
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError || error instanceof crossHost.CrossHostMutationError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  const admissionContract = loadContract(contractPath, crossContract, hostContract);
  const checkedAcknowledgement = validateReviewAcknowledgement(acceptedReviewAcknowledgement, admissionContract);
  requireSourceCheckout(resolvedRoot, checkedCommit, runner);
  const receipts = readBoundedReceipts(receiptPath, admissionContract.maximumReceiptStreamBytes);
  const {document: scorecard, data: scorecardFile} = readBoundedJson(
    scorecardPath,
    'mutation cross-host scorecard',
    admissionContract.maximumScorecardBytes,
  );
  if (!scorecardFile.equals(canonicalScorecardFileBytes(scorecard))) {
    throw new BaselineError('mutation scorecard file is not canonical cross-host stdout');
  }
  const actualScorecardSha = sha256Bytes(scorecardFile);
  if (actualScorecardSha !== checkedScorecardSha) {
    throw new BaselineError('accepted mutation scorecard digest does not match the file');
  }
  const baseline = buildBaseline(scorecard, receipts, admissionContract, crossContract, hostContract, profiles, {
    scorecardFileSha256: actualScorecardSha,
    acceptedSourceCommit: checkedCommit,
    acceptedReviewAcknowledgement: checkedAcknowledgement,
    retainedAt,
  });
  validateBaseline(baseline, admissionContract, crossContract, hostContract, profiles);
  const output = validateOutputDestination(outputPath, [receiptPath, scorecardPath], resolvedRoot, runner);
  requireSourceCheckout(resolvedRoot, checkedCommit, runner);
  writeOwnerOnly(output, baseline, admissionContract.maximumBaselineBytes);
  try {
    requireSourceCheckout(resolvedRoot, checkedCommit, runner);
  } catch (error) {
    if (error instanceof BaselineError) {
      withdrawOutput(output);
    }
    throw error;
  }
  return {baseline, output};
}

function parseArguments(argv) {
  const options = {
    receipts: null,
    scorecard: null,
    output: null,
    acceptScorecardSha256: null,
    acceptSourceCommit: null,
    acceptReviewAcknowledgement: null,
    contract: DEFAULT_CONTRACT,
    crossHostContract: crossHost.DEFAULT_CONTRACT,
    hostContract: hostMatrix.DEFAULT_CONTRACT,
    resourceContract: hostMatrix.DEFAULT_RESOURCE_CONTRACT,
  };
  const flagMap = {
    '--receipts': 'receipts',
    '--scorecard': 'scorecard',
    '--output': 'output',
    '--accept-scorecard-sha256': 'acceptScorecardSha256',
    '--accept-source-commit': 'acceptSourceCommit',
    '--accept-review-acknowledgement': 'acceptReviewAcknowledgement',
    '--contract': 'contract',
    '--cross-host-contract': 'crossHostContract',
    '--host-contract': 'hostContract',
    '--resource-contract': 'resourceContract',
  };
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!Object.prototype.hasOwnProperty.call(flagMap, token)) {
      throw new BaselineError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= argv.length) {
      throw new BaselineError(`option ${token} requires a value`);
    }
    options[flagMap[token]] = argv[index + 1];
    index += 1;
  }
  for (const field of [
    'receipts',
    'scorecard',
    'output',
    'acceptScorecardSha256',
    'acceptSourceCommit',
    'acceptReviewAcknowledgement',
  ]) {
    if (options[field] === null) {
      throw new BaselineError(`missing required option: ${field}`);
    }
  }
  return options;
}

export function mainFromArgs(
  argv = process.argv.slice(2),
  {root = REPOSITORY, runner = runCommand, stdout = process.stdout} = {},
) {
  const options = parseArguments(argv);
  const {output} = admitBaseline(options.receipts, options.scorecard, options.output, {
    acceptedScorecardSha256: options.acceptScorecardSha256,
    acceptedSourceCommit: options.acceptSourceCommit,
    acceptedReviewAcknowledgement: options.acceptReviewAcknowledgement,
    root,
    contractPath: options.contract,
    crossContractPath: options.crossHostContract,
    hostContractPath: options.hostContract,
    resourceContractPath: options.resourceContract,
    runner,
  });
  stdout.write(`Retained exact-path mutation research baseline: ${output}\n`);
  return 0;
}

export function main(
  argv = process.argv.slice(2),
  {root = REPOSITORY, runner = runCommand, stdout = process.stdout, stderr = process.stderr} = {},
) {
  try {
    return mainFromArgs(argv, {root, runner, stdout});
  } catch (error) {
    if (error instanceof BaselineNotAdmissible) {
      stderr.write(`mutation baseline not admitted: ${error.message}\n`);
      return 1;
    }
    if (error instanceof BaselineError) {
      stderr.write(`mutation baseline error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
