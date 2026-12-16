#!/usr/bin/env node
// Explicitly review and retain one exact-path research baseline.

import {realpathSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as crossHost from './exact_path_cross_host.mjs';
import * as hostMatrix from './exact_path_matrix.mjs';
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

export const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(REPOSITORY, 'docs', 'evidence', 'exact-path-baseline-admission.json');

export const ADMISSION_CONTRACT_KEYS = new Set([
  'schemaVersion',
  'baselineSchemaVersion',
  'scorecardSchemaVersion',
  'hostReceiptSchemaVersion',
  'reviewPolicyVersion',
  'authority',
  'engineDecision',
  'maximumReceiptStreamBytes',
  'maximumScorecardBytes',
  'maximumBaselineBytes',
]);

export const BASELINE_KEYS = new Set([
  'schemaVersion',
  'kind',
  'retainedAt',
  'reviewPolicyVersion',
  'authority',
  'engineDecision',
  'sourceCommit',
  'scorecardFileSHA256',
  'hostReceiptSetSHA256',
  'scorecard',
  'hostReceipts',
]);

export function loadContract(filePath, crossContract, hostContract) {
  let raw;
  try {
    raw = hostMatrix.exactObject(
      hostMatrix.readJson(filePath, 'baseline admission contract'),
      ADMISSION_CONTRACT_KEYS,
      'baseline admission contract',
    );
    if (hostMatrix.integer(raw.schemaVersion, 'admission.schemaVersion', 1) !== 1) {
      throw new BaselineError('baseline admission schema is not supported');
    }
    if (hostMatrix.integer(raw.baselineSchemaVersion, 'admission.baselineSchemaVersion', 1) !== 1) {
      throw new BaselineError('baseline document schema is not supported');
    }
    if (
      hostMatrix.integer(raw.scorecardSchemaVersion, 'admission.scorecardSchemaVersion', 1)
      !== crossContract.scorecardSchemaVersion
    ) {
      throw new BaselineError('baseline scorecard schema is inconsistent');
    }
    if (
      hostMatrix.integer(raw.hostReceiptSchemaVersion, 'admission.hostReceiptSchemaVersion', 1)
      !== hostContract.hostReceiptSchemaVersion
    ) {
      throw new BaselineError('baseline host receipt schema is inconsistent');
    }
    if (raw.reviewPolicyVersion !== 'explicit-scorecard-digest-and-source-v1') {
      throw new BaselineError('baseline review policy is not supported');
    }
    if (raw.authority !== 'research-comparison-only') {
      throw new BaselineError('baseline authority cannot select a product engine');
    }
    if (raw.engineDecision !== 'not-evaluated') {
      throw new BaselineError('baseline contract cannot contain an engine decision');
    }
    for (const [key, expected] of [
      ['maximumReceiptStreamBytes', 1_048_576],
      ['maximumScorecardBytes', 524_288],
      ['maximumBaselineBytes', 2_097_152],
    ]) {
      if (hostMatrix.integer(raw[key], `admission.${key}`, 1) !== expected) {
        throw new BaselineError(`baseline ${key} is not supported`);
      }
    }
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new BaselineError(error.message);
    }
    throw error;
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
  return hostMatrix.parseStrictJsonLine(text, label, BaselineError);
}

export function readBoundedJson(filePath, label, maximumBytes) {
  const data = readBoundedBytes(filePath, label, maximumBytes);
  return {document: parseJsonBytes(data, label), data};
}

export function readBoundedReceipts(filePath, maximumBytes) {
  const data = readBoundedBytes(filePath, 'host receipt stream', maximumBytes);
  let text;
  try {
    text = new TextDecoder('utf-8', {fatal: true}).decode(data);
  } catch {
    throw new BaselineError('host receipt stream is not valid UTF-8 JSONL');
  }
  try {
    return crossHost.parseReceipts(text);
  } catch (error) {
    if (error instanceof crossHost.CrossHostError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
}

export function canonicalBytes(value, label) {
  try {
    return Buffer.from(crossHost.canonicalDocument(value, label), 'utf8');
  } catch (error) {
    if (error instanceof crossHost.CrossHostError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
}

export function canonicalScorecardFileBytes(value) {
  return Buffer.concat([canonicalBytes(value, 'cross-host scorecard'), Buffer.from('\n', 'utf8')]);
}

function retainedTimestamp(value = null) {
  const timestamp = value ?? new Date().toISOString();
  try {
    return hostMatrix.utcTimestamp(timestamp, 'baseline.retainedAt');
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
}

function validatedReceiptsInProfileOrder(rawReceipts, crossContract, hostContract, profiles) {
  const validated = rawReceipts.map((raw, index) => {
    try {
      return hostMatrix.validateHostReceipt(raw, hostContract, profiles, `host receipts[${index}]`);
    } catch (error) {
      if (error instanceof hostMatrix.MatrixError) {
        throw new BaselineError(error.message);
      }
      throw error;
    }
  });
  const byProfile = new Map(validated.map(receipt => [receipt.hostProfile, receipt]));
  const required = crossContract.requiredHostProfiles;
  if (validated.length !== required.length || required.some(profile => !byProfile.has(profile))) {
    throw new BaselineError('baseline host receipts lost canonical profile coverage');
  }
  return required.map(profile => byProfile.get(profile));
}

function scorecardSourceCommit(scorecard) {
  const commits = scorecard.comparability.sourceCommits;
  if (!Array.isArray(commits) || commits.length !== 1) {
    throw new BaselineNotAdmissible('cross-host scorecard does not identify one source commit');
  }
  return validateCommit(commits[0], 'scorecard source commit');
}

export function buildBaseline(
  rawScorecard,
  rawReceipts,
  admissionContract,
  crossContract,
  hostContract,
  profiles,
  {scorecardFileSha256, acceptedSourceCommit, retainedAt = null},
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
    if (error instanceof crossHost.CrossHostError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  if (scorecard.outcome !== 'pass') {
    throw new BaselineNotAdmissible('cross-host scorecard is blocked');
  }
  const sourceCommit = scorecardSourceCommit(scorecard);
  const checkedCommit = validateCommit(acceptedSourceCommit, 'accepted source commit');
  if (sourceCommit !== checkedCommit) {
    throw new BaselineError('accepted source commit does not match the scorecard');
  }
  const checkedScorecardSha = validateSha256(scorecardFileSha256, 'accepted scorecard digest');
  const expectedScorecardSha = sha256Bytes(canonicalScorecardFileBytes(scorecard));
  if (checkedScorecardSha !== expectedScorecardSha) {
    throw new BaselineError('accepted scorecard digest is inconsistent');
  }
  const receipts = validatedReceiptsInProfileOrder(rawReceipts, crossContract, hostContract, profiles);
  const baseline = {
    schemaVersion: admissionContract.baselineSchemaVersion,
    kind: 'exact-path-shadow-cross-host-research-baseline',
    retainedAt: retainedTimestamp(retainedAt),
    reviewPolicyVersion: admissionContract.reviewPolicyVersion,
    authority: admissionContract.authority,
    engineDecision: admissionContract.engineDecision,
    sourceCommit,
    scorecardFileSHA256: checkedScorecardSha,
    hostReceiptSetSHA256: sha256Bytes(canonicalBytes(receipts, 'host receipt set')),
    scorecard,
    hostReceipts: receipts,
  };
  if (canonicalBytes(baseline, 'baseline').length > admissionContract.maximumBaselineBytes) {
    throw new BaselineError('baseline exceeds its size limit');
  }
  return baseline;
}

export function validateBaseline(raw, admissionContract, crossContract, hostContract, profiles) {
  let baseline;
  try {
    baseline = hostMatrix.exactObject(raw, BASELINE_KEYS, 'baseline');
    if (hostMatrix.integer(baseline.schemaVersion, 'baseline.schemaVersion', 1) !== admissionContract.baselineSchemaVersion) {
      throw new BaselineError('baseline schema is not supported');
    }
    if (baseline.kind !== 'exact-path-shadow-cross-host-research-baseline') {
      throw new BaselineError('baseline kind is not supported');
    }
    hostMatrix.utcTimestamp(baseline.retainedAt, 'baseline.retainedAt');
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  for (const key of ['reviewPolicyVersion', 'authority', 'engineDecision']) {
    if (baseline[key] !== admissionContract[key]) {
      throw new BaselineError(`baseline ${key} is inconsistent`);
    }
  }
  const sourceCommit = validateCommit(baseline.sourceCommit, 'baseline sourceCommit');
  const receipts = baseline.hostReceipts;
  if (!Array.isArray(receipts)) {
    throw new BaselineError('baseline hostReceipts must be an array');
  }
  const canonicalReceipts = validatedReceiptsInProfileOrder(receipts, crossContract, hostContract, profiles);
  if (!canonicalBytes(receipts, 'baseline host receipts').equals(canonicalBytes(canonicalReceipts, 'canonical host receipts'))) {
    throw new BaselineError('baseline host receipts are not in canonical profile order');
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
    if (error instanceof crossHost.CrossHostError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  if (scorecard.outcome !== 'pass') {
    throw new BaselineNotAdmissible('baseline scorecard is blocked');
  }
  if (scorecardSourceCommit(scorecard) !== sourceCommit) {
    throw new BaselineError('baseline sourceCommit is inconsistent');
  }
  const expectedDigests = [
    ['scorecardFileSHA256', sha256Bytes(canonicalScorecardFileBytes(scorecard))],
    ['hostReceiptSetSHA256', sha256Bytes(canonicalBytes(receipts, 'baseline host receipt set'))],
  ];
  for (const [key, expected] of expectedDigests) {
    const value = validateSha256(baseline[key], `baseline ${key}`);
    if (value !== expected) {
      throw new BaselineError(`baseline ${key} is inconsistent`);
    }
  }
  if (canonicalBytes(baseline, 'baseline').length > admissionContract.maximumBaselineBytes) {
    throw new BaselineError('baseline exceeds its size limit');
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
    root = REPOSITORY,
    contractPath = DEFAULT_CONTRACT,
    crossContractPath = crossHost.DEFAULT_CONTRACT,
    hostContractPath = hostMatrix.DEFAULT_CONTRACT,
    resourceContractPath = hostMatrix.DEFAULT_RESOURCE_CONTRACT,
    runner = runCommand,
    retainedAt = null,
  },
) {
  const checkedScorecardSha = validateSha256(acceptedScorecardSha256, 'accepted scorecard digest');
  const checkedCommit = validateCommit(acceptedSourceCommit, 'accepted source commit');
  const resolvedRoot = resolvePathNonStrict(root);
  requireSourceCheckout(resolvedRoot, checkedCommit, runner);
  let hostContract;
  let profiles;
  let crossContract;
  try {
    hostContract = hostMatrix.loadContract(hostContractPath);
    profiles = hostMatrix.loadProfiles(resourceContractPath);
    crossContract = crossHost.loadContract(crossContractPath, hostContract);
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError || error instanceof crossHost.CrossHostError) {
      throw new BaselineError(error.message);
    }
    throw error;
  }
  const admissionContract = loadContract(contractPath, crossContract, hostContract);
  const receipts = readBoundedReceipts(receiptPath, admissionContract.maximumReceiptStreamBytes);
  const {document: scorecard, data: scorecardFile} = readBoundedJson(
    scorecardPath,
    'cross-host scorecard',
    admissionContract.maximumScorecardBytes,
  );
  if (!scorecardFile.equals(canonicalScorecardFileBytes(scorecard))) {
    throw new BaselineError('cross-host scorecard file is not canonical D216 stdout');
  }
  const actualScorecardSha = sha256Bytes(scorecardFile);
  if (actualScorecardSha !== checkedScorecardSha) {
    throw new BaselineError('accepted scorecard digest does not match the file');
  }
  const baseline = buildBaseline(scorecard, receipts, admissionContract, crossContract, hostContract, profiles, {
    scorecardFileSha256: actualScorecardSha,
    acceptedSourceCommit: checkedCommit,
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
  for (const field of ['receipts', 'scorecard', 'output', 'acceptScorecardSha256', 'acceptSourceCommit']) {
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
    root,
    contractPath: options.contract,
    crossContractPath: options.crossHostContract,
    hostContractPath: options.hostContract,
    resourceContractPath: options.resourceContract,
    runner,
  });
  stdout.write(`Retained exact-path research baseline: ${output}\n`);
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
      stderr.write(`exact-path baseline not admitted: ${error.message}\n`);
      return 1;
    }
    if (error instanceof BaselineError) {
      stderr.write(`exact-path baseline error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
