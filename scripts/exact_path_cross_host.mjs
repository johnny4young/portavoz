#!/usr/bin/env node
// Validate comparable content-free exact-path receipts across supported Macs.

import {readFileSync, realpathSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as hostMatrix from './exact_path_matrix.mjs';
import {canonicalJson, compareCodePoints} from './strict_json.mjs';

export const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(REPOSITORY, 'docs', 'evidence', 'exact-path-cross-host-matrix.json');

export const CROSS_HOST_CONTRACT_KEYS = new Set([
  'schemaVersion',
  'scorecardSchemaVersion',
  'hostReceiptContractSchemaVersion',
  'hostReceiptSchemaVersion',
  'comparisonPolicyVersion',
  'requiredHostProfiles',
  'requiredOperatingSystemMajors',
]);

export const SCORECARD_KEYS = new Set([
  'schemaVersion',
  'kind',
  'generatedAt',
  'comparisonPolicyVersion',
  'outcome',
  'coverage',
  'comparability',
  'profiles',
]);

export class CrossHostError extends Error {
  constructor(message) {
    super(message);
    this.name = 'CrossHostError';
  }
}

function arrayEquals(left, right) {
  return Array.isArray(left)
    && Array.isArray(right)
    && left.length === right.length
    && left.every((item, index) => item === right[index]);
}

export function parseReceipts(text) {
  const receipts = [];
  const lines = text.split(/\r\n|\n|\r/);
  for (let index = 0; index < lines.length; index += 1) {
    const rawLine = lines[index];
    if (!rawLine.trim()) {
      continue;
    }
    receipts.push(hostMatrix.parseStrictJsonLine(rawLine, `host receipt line ${index + 1}`, CrossHostError));
  }
  return receipts;
}

export function readReceipts(inputPath) {
  let text;
  try {
    const raw = String(inputPath) === '-' ? readFileSync(0) : readFileSync(inputPath);
    text = new TextDecoder('utf-8', {fatal: true}).decode(raw);
  } catch {
    throw new CrossHostError('cannot read host receipt stream');
  }
  return parseReceipts(text);
}

export function loadContract(filePath, hostContract) {
  let raw;
  try {
    raw = hostMatrix.exactObject(
      hostMatrix.readJson(filePath, 'cross-host contract'),
      CROSS_HOST_CONTRACT_KEYS,
      'cross-host contract',
    );
    if (hostMatrix.integer(raw.schemaVersion, 'cross-host schemaVersion', 1) !== 1) {
      throw new CrossHostError('cross-host schemaVersion must be 1');
    }
    if (hostMatrix.integer(raw.scorecardSchemaVersion, 'cross-host scorecardSchemaVersion', 1) !== 1) {
      throw new CrossHostError('cross-host scorecard schema is not supported');
    }
    if (
      hostMatrix.integer(raw.hostReceiptContractSchemaVersion, 'cross-host hostReceiptContractSchemaVersion', 1)
      !== hostContract.schemaVersion
    ) {
      throw new CrossHostError('cross-host host contract schema is inconsistent');
    }
    if (
      hostMatrix.integer(raw.hostReceiptSchemaVersion, 'cross-host hostReceiptSchemaVersion', 1)
      !== hostContract.hostReceiptSchemaVersion
    ) {
      throw new CrossHostError('cross-host host receipt schema is inconsistent');
    }
    if (raw.comparisonPolicyVersion !== 'within-host-query-p50-p95-ratio-v1') {
      throw new CrossHostError('cross-host comparison policy is not supported');
    }
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new CrossHostError(error.message);
    }
    throw error;
  }

  if (!arrayEquals(raw.requiredHostProfiles, ['memory-8gb', 'memory-16gb', 'reference'])) {
    throw new CrossHostError('cross-host profiles are not supported');
  }
  const majors = raw.requiredOperatingSystemMajors;
  if (
    !Array.isArray(majors)
    || majors.some(value => typeof value !== 'number' || !Number.isInteger(value))
    || !arrayEquals(majors, hostContract.supportedOperatingSystemMajors)
  ) {
    throw new CrossHostError('cross-host operating-system coverage is inconsistent');
  }
  return raw;
}

function operatingSystemMajor(receipt) {
  const match = hostMatrix.OPERATING_SYSTEM.exec(receipt.host.operatingSystem);
  if (!match) {
    throw new CrossHostError('validated host receipt lost its operating-system identity');
  }
  return Number.parseInt(match[1], 10);
}

function queryRatio(candidate, control) {
  if (control === 0) {
    return null;
  }
  const ratio = candidate / control;
  return Number.isFinite(ratio) ? ratio : null;
}

function scaleRow(scale) {
  if (scale.state === 'incomplete') {
    return {
      corpusSize: scale.corpusSize,
      state: scale.state,
      rawEmbeddingBytes: scale.rawEmbeddingBytes,
      controlDatabaseBytes: scale.controlDatabaseBytes,
      engines: [],
      candidateToControlQueryP50Ratio: null,
      candidateToControlQueryP95Ratio: null,
      exactRankAgreementRate: null,
    };
  }
  const engines = scale.engines.map(engine => ({
    engine: engine.engine,
    buildP50Milliseconds: engine.buildMilliseconds.p50,
    queryP50Milliseconds: engine.queryWallMilliseconds.p50Observation.p50,
    queryP95Milliseconds: engine.queryWallMilliseconds.p95Observation.p95,
  }));
  const {agreement} = scale;
  const p50Ratio = queryRatio(engines[1].queryP50Milliseconds, engines[0].queryP50Milliseconds);
  const p95Ratio = queryRatio(engines[1].queryP95Milliseconds, engines[0].queryP95Milliseconds);
  let {state} = scale;
  if (state === 'pass' && (p50Ratio === null || p95Ratio === null)) {
    state = 'not-comparable';
  }
  return {
    corpusSize: scale.corpusSize,
    state,
    rawEmbeddingBytes: scale.rawEmbeddingBytes,
    controlDatabaseBytes: scale.controlDatabaseBytes,
    engines,
    candidateToControlQueryP50Ratio: p50Ratio,
    candidateToControlQueryP95Ratio: p95Ratio,
    exactRankAgreementRate: agreement.exactRankMatchCount / agreement.comparisonCount,
  };
}

function profileRow(profile, receipt) {
  if (!receipt) {
    return {
      profile,
      state: 'missing',
      operatingSystemMajor: null,
      host: null,
      scales: [],
    };
  }
  const scales = receipt.scales.map(scaleRow);
  let state = receipt.outcome;
  if (state === 'pass' && scales.some(scale => scale.state !== 'pass')) {
    state = 'not-comparable';
  }
  return {
    profile,
    state,
    operatingSystemMajor: operatingSystemMajor(receipt),
    host: receipt.host,
    scales,
  };
}

export function buildScorecard(rawReceipts, crossContract, hostContract, profiles, generatedAt = null) {
  const canonical = rawReceipts.map(value => canonicalJson(value, 0));
  if (new Set(canonical).size !== canonical.length) {
    throw new CrossHostError('host receipt stream repeats an identical receipt');
  }
  const validated = rawReceipts.map((raw, index) => {
    try {
      return hostMatrix.validateHostReceipt(raw, hostContract, profiles, `host receipts[${index}]`);
    } catch (error) {
      if (error instanceof hostMatrix.MatrixError) {
        throw new CrossHostError(error.message);
      }
      throw error;
    }
  });

  const byProfile = new Map();
  for (const receipt of validated) {
    const profile = receipt.hostProfile;
    if (byProfile.has(profile)) {
      throw new CrossHostError(`host receipt stream repeats profile: ${profile}`);
    }
    byProfile.set(profile, receipt);
  }

  const requiredProfiles = crossContract.requiredHostProfiles;
  const presentProfiles = requiredProfiles.filter(profile => byProfile.has(profile));
  const missingProfiles = requiredProfiles.filter(profile => !byProfile.has(profile));
  const presentMajors = [...new Set(validated.map(operatingSystemMajor))].sort((left, right) => left - right);
  const requiredMajors = crossContract.requiredOperatingSystemMajors;
  const missingMajors = requiredMajors.filter(major => !presentMajors.includes(major));
  const sourceCommits = [...new Set(validated.map(receipt => receipt.sourceCommit))].sort(compareCodePoints);
  const toolchains = [...new Set(validated.map(receipt => receipt.toolchain))].sort(compareCodePoints);
  const rows = requiredProfiles.map(profile => profileRow(profile, byProfile.get(profile) ?? null));
  const comparable = sourceCommits.length === 1 && toolchains.length === 1;
  const complete = missingProfiles.length === 0 && missingMajors.length === 0;
  const outcome = complete && comparable && rows.every(row => row.state === 'pass') ? 'pass' : 'blocked';

  let timestamp;
  if (generatedAt === null) {
    timestamp = new Date().toISOString();
  } else {
    try {
      timestamp = hostMatrix.utcTimestamp(generatedAt, 'scorecard.generatedAt');
    } catch (error) {
      if (error instanceof hostMatrix.MatrixError) {
        throw new CrossHostError(error.message);
      }
      throw error;
    }
  }

  return {
    schemaVersion: crossContract.scorecardSchemaVersion,
    kind: 'exact-path-shadow-cross-host-scorecard',
    generatedAt: timestamp,
    comparisonPolicyVersion: crossContract.comparisonPolicyVersion,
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

function hasNonFiniteNumber(value) {
  if (typeof value === 'number') {
    return !Number.isFinite(value);
  }
  if (Array.isArray(value)) {
    return value.some(hasNonFiniteNumber);
  }
  if (value !== null && typeof value === 'object') {
    return Object.values(value).some(hasNonFiniteNumber);
  }
  return false;
}

export function canonicalDocument(value, label) {
  if (hasNonFiniteNumber(value)) {
    throw new CrossHostError(`${label} is not canonical JSON`);
  }
  try {
    return canonicalJson(value, 0);
  } catch {
    throw new CrossHostError(`${label} is not canonical JSON`);
  }
}

export function validateScorecardAgainstReceipts(
  raw,
  rawReceipts,
  crossContract,
  hostContract,
  profiles,
  label = 'cross-host scorecard',
) {
  let scorecard;
  let generatedAt;
  try {
    scorecard = hostMatrix.exactObject(raw, SCORECARD_KEYS, label);
    generatedAt = hostMatrix.utcTimestamp(scorecard.generatedAt, `${label}.generatedAt`);
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new CrossHostError(error.message);
    }
    throw error;
  }
  const expected = buildScorecard(rawReceipts, crossContract, hostContract, profiles, generatedAt);
  if (canonicalDocument(scorecard, label) !== canonicalDocument(expected, 'recomputed cross-host scorecard')) {
    throw new CrossHostError(`${label} does not exactly match its receipts and active contracts`);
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
      throw new CrossHostError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= argv.length) {
      throw new CrossHostError(`option ${token} requires a value`);
    }
    options[flagMap[token]] = argv[index + 1];
    index += 1;
  }
  if (options.input === null) {
    throw new CrossHostError('missing required option: --input');
  }
  return options;
}

export function mainFromArgs(argv = process.argv.slice(2), {stdout = process.stdout} = {}) {
  const options = parseArguments(argv);
  let scorecard;
  try {
    const hostContract = hostMatrix.loadContract(options.hostContract);
    const profiles = hostMatrix.loadProfiles(options.resourceContract);
    const crossContract = loadContract(options.contract, hostContract);
    const receipts = readReceipts(options.input);
    scorecard = buildScorecard(receipts, crossContract, hostContract, profiles);
  } catch (error) {
    if (error instanceof hostMatrix.MatrixError) {
      throw new CrossHostError(error.message);
    }
    throw error;
  }
  stdout.write(`${canonicalJson(scorecard, 0)}\n`);
  return scorecard.outcome === 'pass' ? 0 : 1;
}

export function main(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr} = {}) {
  try {
    return mainFromArgs(argv, {stdout});
  } catch (error) {
    if (error instanceof CrossHostError) {
      stderr.write(`exact-path cross-host error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
