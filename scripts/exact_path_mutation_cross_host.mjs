#!/usr/bin/env node
// Build a threshold-free cross-host review of exact-path mutation evidence.

import {readFileSync, realpathSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as hostMatrix from './exact_path_mutation_matrix.mjs';
import {canonicalJson, compareCodePoints} from './strict_json.mjs';

export {hostMatrix};
export const foundation = hostMatrix.foundation;

export const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(REPOSITORY, 'docs', 'evidence', 'exact-path-mutation-cross-host-matrix.json');

export const CROSS_HOST_CONTRACT_KEYS = new Set([
  'schemaVersion',
  'scorecardSchemaVersion',
  'hostReceiptContractSchemaVersion',
  'hostReceiptSchemaVersion',
  'hostReviewPolicyVersion',
  'crossHostReviewPolicyVersion',
  'requiredHostProfiles',
  'requiredOperatingSystemMajors',
]);

export const SCORECARD_KEYS = new Set([
  'schemaVersion',
  'kind',
  'generatedAt',
  'fixtureVersion',
  'measurementPolicyVersion',
  'hostReviewPolicyVersion',
  'crossHostReviewPolicyVersion',
  'buildConfiguration',
  'outcome',
  'coverage',
  'comparability',
  'profiles',
]);

export class CrossHostMutationError extends Error {
  constructor(message) {
    super(message);
    this.name = 'CrossHostMutationError';
  }
}

function arrayEquals(left, right) {
  return Array.isArray(left)
    && Array.isArray(right)
    && left.length === right.length
    && left.every((item, index) => item === right[index]);
}

function nowUtcSeconds() {
  return new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
}

export function parseReceipts(text) {
  const receipts = [];
  const lines = text.split(/\r\n|\n|\r/);
  for (let index = 0; index < lines.length; index += 1) {
    const rawLine = lines[index];
    if (!rawLine.trim()) {
      continue;
    }
    receipts.push(
      foundation.parseStrictJsonLine(rawLine, `mutation host receipt line ${index + 1}`, CrossHostMutationError),
    );
  }
  return receipts;
}

export function readReceipts(inputPath) {
  let text;
  try {
    const raw = String(inputPath) === '-' ? readFileSync(0) : readFileSync(inputPath);
    text = new TextDecoder('utf-8', {fatal: true}).decode(raw);
  } catch {
    throw new CrossHostMutationError('cannot read mutation host receipt stream');
  }
  return parseReceipts(text);
}

export function loadContract(filePath, hostContract) {
  let raw;
  try {
    raw = foundation.exactObject(
      foundation.readJson(filePath, 'mutation cross-host contract'),
      CROSS_HOST_CONTRACT_KEYS,
      'mutation cross-host contract',
    );
    for (const key of [
      'schemaVersion',
      'scorecardSchemaVersion',
      'hostReceiptContractSchemaVersion',
      'hostReceiptSchemaVersion',
    ]) {
      foundation.integer(raw[key], `mutation cross-host contract.${key}`, 1);
    }
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new CrossHostMutationError(error.message);
    }
    throw error;
  }

  if (raw.schemaVersion !== 1 || raw.scorecardSchemaVersion !== 1) {
    throw new CrossHostMutationError('mutation cross-host scorecard contract is not supported');
  }
  if (raw.hostReceiptContractSchemaVersion !== hostContract.schemaVersion) {
    throw new CrossHostMutationError('mutation host contract schema is inconsistent');
  }
  if (raw.hostReceiptSchemaVersion !== hostContract.hostReceiptSchemaVersion) {
    throw new CrossHostMutationError('mutation host receipt schema is inconsistent');
  }
  if (raw.hostReviewPolicyVersion !== hostContract.reviewPolicyVersion) {
    throw new CrossHostMutationError('mutation host review policy is inconsistent');
  }
  if (raw.crossHostReviewPolicyVersion !== 'human-threshold-free-mutation-cross-host-review-v1') {
    throw new CrossHostMutationError('mutation cross-host review policy is not supported');
  }
  if (!arrayEquals(raw.requiredHostProfiles, ['memory-8gb', 'memory-16gb', 'reference'])) {
    throw new CrossHostMutationError('mutation cross-host profiles are not supported');
  }
  const majors = raw.requiredOperatingSystemMajors;
  if (
    !Array.isArray(majors)
    || majors.some(value => typeof value !== 'number' || !Number.isInteger(value))
    || !arrayEquals(majors, hostContract.supportedOperatingSystemMajors)
  ) {
    throw new CrossHostMutationError('mutation cross-host operating-system coverage is inconsistent');
  }
  return raw;
}

export function operatingSystemMajor(receipt) {
  const match = foundation.OPERATING_SYSTEM.exec(receipt.host.operatingSystem);
  if (!match) {
    throw new CrossHostMutationError('validated mutation receipt lost its operating-system identity');
  }
  return Number(match[1]);
}

export function scaleRow(scale) {
  return {
    corpusSize: scale.corpusSize,
    state: scale.state,
    observationCount: scale.observationCount,
    rawEmbeddingBytes: scale.rawEmbeddingBytes,
    fixturePreparationMilliseconds: structuredClone(scale.fixturePreparationMilliseconds),
    engines: structuredClone(scale.engines),
    agreement: structuredClone(scale.agreement),
  };
}

export function profileRow(profile, receipt) {
  if (receipt === null || receipt === undefined) {
    return {
      profile,
      state: 'missing',
      receiptGeneratedAt: null,
      operatingSystemMajor: null,
      host: null,
      scales: [],
    };
  }
  return {
    profile,
    state: receipt.outcome,
    receiptGeneratedAt: receipt.generatedAt,
    operatingSystemMajor: operatingSystemMajor(receipt),
    host: structuredClone(receipt.host),
    scales: receipt.scales.map(scaleRow),
  };
}

export function canonicalDocument(value, label) {
  try {
    return canonicalJson(value, 0);
  } catch {
    throw new CrossHostMutationError(`${label} is not canonical JSON`);
  }
}

export function buildScorecard(
  rawReceipts,
  crossContract,
  hostContract,
  profiles,
  {generatedAt = null} = {},
) {
  const canonical = rawReceipts.map(value => canonicalDocument(value, 'mutation host receipt'));
  if (new Set(canonical).size !== canonical.length) {
    throw new CrossHostMutationError('mutation host receipt stream repeats an identical receipt');
  }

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
        throw new CrossHostMutationError(error.message);
      }
      throw error;
    }
  }

  const byProfile = new Map();
  for (const receipt of validated) {
    const profile = receipt.hostProfile;
    if (byProfile.has(profile)) {
      throw new CrossHostMutationError(`mutation host receipt stream repeats profile: ${profile}`);
    }
    byProfile.set(profile, receipt);
  }

  const requiredProfiles = [...crossContract.requiredHostProfiles];
  const presentProfiles = requiredProfiles.filter(profile => byProfile.has(profile));
  const missingProfiles = requiredProfiles.filter(profile => !byProfile.has(profile));
  const presentMajors = [...new Set(validated.map(operatingSystemMajor))].sort((left, right) => left - right);
  const requiredMajors = [...crossContract.requiredOperatingSystemMajors];
  const missingMajors = requiredMajors.filter(major => !presentMajors.includes(major));
  const sourceCommits = [...new Set(validated.map(receipt => receipt.sourceCommit))].sort(compareCodePoints);
  const toolchains = [...new Set(validated.map(receipt => receipt.toolchain))].sort(compareCodePoints);
  const rows = requiredProfiles.map(profile => profileRow(profile, byProfile.get(profile) ?? null));
  const comparable = sourceCommits.length === 1 && toolchains.length === 1;
  const complete = missingProfiles.length === 0 && missingMajors.length === 0;
  const outcome = complete && comparable && rows.every(row => row.state === 'review-required')
    ? 'review-required'
    : 'blocked';

  let timestamp;
  if (generatedAt === null || generatedAt === undefined) {
    timestamp = nowUtcSeconds();
  } else {
    try {
      timestamp = foundation.utcTimestamp(generatedAt, 'mutation cross-host scorecard.generatedAt');
    } catch (error) {
      if (error instanceof hostMatrix.MatrixError) {
        throw new CrossHostMutationError(error.message);
      }
      throw error;
    }
  }

  return {
    schemaVersion: crossContract.scorecardSchemaVersion,
    kind: 'exact-path-mutation-cross-host-review',
    generatedAt: timestamp,
    fixtureVersion: hostContract.fixtureVersion,
    measurementPolicyVersion: hostContract.measurementPolicyVersion,
    hostReviewPolicyVersion: crossContract.hostReviewPolicyVersion,
    crossHostReviewPolicyVersion: crossContract.crossHostReviewPolicyVersion,
    buildConfiguration: hostContract.buildConfiguration,
    outcome,
    coverage: {
      requiredHostProfiles: requiredProfiles,
      presentHostProfiles: presentProfiles,
      missingHostProfiles: missingProfiles,
      requiredOperatingSystemMajors: requiredMajors,
      presentOperatingSystemMajors: presentMajors,
      missingOperatingSystemMajors: missingMajors,
    },
    comparability: {
      sameSourceCommit: sourceCommits.length === 1,
      sourceCommits,
      sameToolchain: toolchains.length === 1,
      toolchains,
    },
    profiles: rows,
  };
}

export function validateScorecardAgainstReceipts(
  raw,
  rawReceipts,
  crossContract,
  hostContract,
  profiles,
  label = 'mutation cross-host scorecard',
) {
  let scorecard;
  let generatedAt;
  try {
    scorecard = foundation.exactObject(raw, SCORECARD_KEYS, label);
    generatedAt = foundation.utcTimestamp(scorecard.generatedAt, `${label}.generatedAt`);
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new CrossHostMutationError(error.message);
    }
    throw error;
  }
  const expected = buildScorecard(rawReceipts, crossContract, hostContract, profiles, {generatedAt});
  if (
    canonicalDocument(scorecard, label)
    !== canonicalDocument(expected, 'recomputed mutation cross-host scorecard')
  ) {
    throw new CrossHostMutationError(`${label} does not exactly match its receipts and active contracts`);
  }
  return scorecard;
}

function parseArguments(argv) {
  const options = {
    input: null,
    contract: DEFAULT_CONTRACT,
    hostContract: hostMatrix.DEFAULT_CONTRACT,
    resourceContract: hostMatrix.DEFAULT_RESOURCE_CONTRACT,
  };
  const flagMap = {
    '--input': 'input',
    '--contract': 'contract',
    '--host-contract': 'hostContract',
    '--resource-contract': 'resourceContract',
  };
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!Object.prototype.hasOwnProperty.call(flagMap, token)) {
      throw new CrossHostMutationError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= argv.length) {
      throw new CrossHostMutationError(`option ${token} requires a value`);
    }
    options[flagMap[token]] = argv[index + 1];
    index += 1;
  }
  if (options.input === null) {
    throw new CrossHostMutationError('missing required option: --input');
  }
  return options;
}

export function mainFromArgs(argv = process.argv.slice(2), {stdout = process.stdout} = {}) {
  const options = parseArguments(argv);
  let scorecard;
  try {
    const hostContract = hostMatrix.loadContract(options.hostContract);
    const profiles = foundation.loadProfiles(options.resourceContract);
    const crossContract = loadContract(options.contract, hostContract);
    const receipts = readReceipts(options.input);
    scorecard = buildScorecard(receipts, crossContract, hostContract, profiles);
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new CrossHostMutationError(error.message);
    }
    throw error;
  }
  stdout.write(`${canonicalJson(scorecard, 0)}\n`);
  return scorecard.outcome === 'review-required' ? 0 : 1;
}

export function main(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr} = {}) {
  try {
    return mainFromArgs(argv, {stdout});
  } catch (error) {
    if (error instanceof CrossHostMutationError) {
      stderr.write(`exact-path mutation cross-host error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
