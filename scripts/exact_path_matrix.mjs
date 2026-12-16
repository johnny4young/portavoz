#!/usr/bin/env node
// Validate and aggregate content-free exact-path benchmark observations.

import {readFileSync, realpathSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as resourceContract from './resource_baseline_contract.mjs';
import {canonicalJson, compareCodePoints, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(REPOSITORY, 'docs', 'evidence', 'exact-path-shadow-matrix.json');
export const DEFAULT_RESOURCE_CONTRACT = join(REPOSITORY, 'docs', 'evidence', 'resource-baseline-matrix.json');

export const COMMIT = /^[0-9a-f]{40}$/;
export const TOOLCHAIN = /^Apple Swift version [0-9A-Za-z.+-]+ \(swiftlang-[0-9A-Za-z.+-]+ clang-[0-9A-Za-z.+-]+\)$/;
export const OPERATING_SYSTEM = /^Version ([0-9]+)\.[0-9]+(?:\.[0-9]+)? \(Build [0-9A-Za-z]+\)$/;
export const PROFILE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const UTC_ISO_Z = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?Z$/;

export const CONTRACT_KEYS = new Set([
  'schemaVersion',
  'hostReceiptSchemaVersion',
  'fixtureVersion',
  'measurementPolicyVersion',
  'stabilityPolicyVersion',
  'buildConfiguration',
  'canonicalScales',
  'dimension',
  'queryCount',
  'runsPerQuery',
  'resultLimit',
  'minimumStableObservations',
  'maximumTimingP95ToP50Ratio',
  'supportedOperatingSystemMajors',
]);
export const OBSERVATION_KEYS = new Set([
  'schemaVersion',
  'fixtureVersion',
  'measurementPolicyVersion',
  'buildConfiguration',
  'host',
  'configuration',
  'engines',
  'agreement',
]);
export const HOST_KEYS = new Set([
  'operatingSystem',
  'architecture',
  'processorCount',
  'physicalMemoryBytes',
]);
export const CONFIGURATION_KEYS = new Set([
  'corpusSize',
  'dimension',
  'queryCount',
  'runsPerQuery',
  'resultLimit',
  'rawEmbeddingBytes',
  'controlDatabaseBytes',
  'fixturePreparationMilliseconds',
  'buildOrder',
]);
export const ENGINE_KEYS = new Set([
  'engine',
  'buildMilliseconds',
  'queryWallMilliseconds',
  'resultCount',
]);
export const DISTRIBUTION_KEYS = new Set([
  'sampleCount',
  'p50Milliseconds',
  'p95Milliseconds',
  'maximumMilliseconds',
]);
export const AGREEMENT_KEYS = new Set([
  'comparisonCount',
  'expectedTopHitCount',
  'topHitMatchCount',
  'exactRankMatchCount',
  'overlapAtKCount',
]);
export const HOST_RECEIPT_KEYS = new Set([
  'schemaVersion',
  'kind',
  'generatedAt',
  'sourceCommit',
  'toolchain',
  'fixtureVersion',
  'measurementPolicyVersion',
  'stabilityPolicyVersion',
  'buildConfiguration',
  'hostProfile',
  'host',
  'configuration',
  'outcome',
  'scales',
]);
export const HOST_RECEIPT_CONFIGURATION_KEYS = new Set([
  'dimension',
  'queryCount',
  'runsPerQuery',
  'resultLimit',
  'minimumStableObservations',
  'maximumTimingP95ToP50Ratio',
  'buildOrder',
]);
export const HOST_RECEIPT_SCALE_KEYS = new Set([
  'corpusSize',
  'state',
  'observationCount',
  'rawEmbeddingBytes',
  'controlDatabaseBytes',
  'fixturePreparationMilliseconds',
  'engines',
  'agreement',
]);
export const HOST_RECEIPT_ENGINE_KEYS = new Set([
  'engine',
  'buildMilliseconds',
  'queryWallMilliseconds',
  'maximumWithinObservationTimingP95ToP50Ratio',
  'resultCount',
]);
export const HOST_RECEIPT_QUERY_KEYS = new Set([
  'p50Observation',
  'p95Observation',
  'maximumObservation',
]);
export const NEAREST_RANK_KEYS = new Set(['sampleCount', 'p50', 'p95', 'maximum']);
export const HOST_RECEIPT_SCALE_STATES = new Set([
  'pass',
  'incomplete',
  'unstable',
  'agreement-failed',
]);
export const ENGINE_ORDER = Object.freeze(['accelerateExact', 'sqliteVecExact']);
export const BUILD_ORDER = 'accelerate-control-then-sqlite-vec-v1';

export class MatrixError extends Error {
  constructor(message) {
    super(message);
    this.name = 'MatrixError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function arrayEquals(left, right) {
  return Array.isArray(left)
    && Array.isArray(right)
    && left.length === right.length
    && left.every((item, index) => item === right[index]);
}

export function parseStrictJsonLine(text, label, ErrorClass = MatrixError) {
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new ErrorClass(`duplicate JSON key: ${error.key}`);
    }
    const posMatch = /at position (\d+)/.exec(error.message);
    if (posMatch) {
      const slice = text.slice(Number(posMatch[1]));
      if (/^(?:-?Infinity|NaN)\b/.test(slice)) {
        throw new ErrorClass(`${label} contains non-finite JSON`);
      }
    }
    if (/Non-finite JSON number/.test(error.message)) {
      throw new ErrorClass(`${label} contains non-finite JSON`);
    }
    throw new ErrorClass(`${label} is not valid JSON`);
  }
}

export function readJson(filePath, label) {
  let text;
  try {
    text = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(filePath));
  } catch {
    throw new MatrixError(`cannot read ${label}`);
  }
  return parseStrictJsonLine(text, label, MatrixError);
}

export function readObservations(inputPath) {
  let text;
  try {
    const raw = String(inputPath) === '-' ? readFileSync(0) : readFileSync(inputPath);
    text = new TextDecoder('utf-8', {fatal: true}).decode(raw);
  } catch {
    throw new MatrixError('cannot read observation stream');
  }
  const observations = [];
  const lines = text.split(/\r\n|\n|\r/);
  for (let index = 0; index < lines.length; index += 1) {
    const rawLine = lines[index];
    if (!rawLine.trim()) {
      continue;
    }
    observations.push(parseStrictJsonLine(rawLine, `observation line ${index + 1}`, MatrixError));
  }
  if (observations.length === 0) {
    throw new MatrixError('observation stream is empty');
  }
  return observations;
}

export function exactObject(value, keys, label) {
  if (!isPlainObject(value)) {
    throw new MatrixError(`${label} must be an object`);
  }
  const expected = keys instanceof Set ? keys : new Set(keys);
  const actual = new Set(Object.keys(value));
  const missing = [...expected].filter(key => !actual.has(key)).sort(compareCodePoints);
  const extra = [...actual].filter(key => !expected.has(key)).sort(compareCodePoints);
  if (missing.length > 0 || extra.length > 0) {
    const details = [];
    if (missing.length > 0) {
      details.push(`missing ${missing.join(', ')}`);
    }
    if (extra.length > 0) {
      details.push(`forbidden ${extra.join(', ')}`);
    }
    throw new MatrixError(`${label} has an invalid shape: ${details.join('; ')}`);
  }
  return value;
}

export function integer(value, label, minimum = 0) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < minimum) {
    throw new MatrixError(`${label} must be an integer >= ${minimum}`);
  }
  return value;
}

export function finite(value, label, minimum = 0) {
  if (typeof value !== 'number') {
    throw new MatrixError(`${label} must be numeric`);
  }
  if (!Number.isFinite(value) || value < minimum) {
    throw new MatrixError(`${label} must be finite and >= ${minimum}`);
  }
  return value;
}

export function boundedString(value, label, maximum = 256) {
  if (typeof value !== 'string' || value.length === 0 || value.length > maximum) {
    throw new MatrixError(`${label} must be a nonempty bounded string`);
  }
  return value;
}

export function utcTimestamp(value, label) {
  const timestamp = boundedString(value, label, 40);
  const match = UTC_ISO_Z.exec(timestamp);
  if (!match) {
    throw new MatrixError(`${label} must be a UTC timestamp`);
  }
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6]);
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) {
    throw new MatrixError(`${label} must be a UTC timestamp`);
  }
  const probe = new Date(Date.UTC(year, month - 1, day, hour, minute, second));
  if (
    probe.getUTCFullYear() !== year
    || probe.getUTCMonth() !== month - 1
    || probe.getUTCDate() !== day
  ) {
    throw new MatrixError(`${label} must be a UTC timestamp`);
  }
  return timestamp;
}

export function loadContract(filePath = DEFAULT_CONTRACT) {
  const raw = exactObject(readJson(filePath, 'matrix contract'), CONTRACT_KEYS, 'contract');
  if (integer(raw.schemaVersion, 'contract.schemaVersion', 1) !== 1) {
    throw new MatrixError('contract.schemaVersion must be 1');
  }
  if (raw.fixtureVersion !== 'synthetic-exact-path-v1') {
    throw new MatrixError('contract fixture is not supported');
  }
  if (integer(raw.hostReceiptSchemaVersion, 'contract.hostReceiptSchemaVersion', 1) !== 2) {
    throw new MatrixError('contract host receipt schema is not supported');
  }
  if (raw.measurementPolicyVersion !== 'alternating-query-order-v1') {
    throw new MatrixError('contract measurement policy is not supported');
  }
  if (raw.stabilityPolicyVersion !== 'nearest-rank-p95-p50-v1') {
    throw new MatrixError('contract stability policy is not supported');
  }
  if (raw.buildConfiguration !== 'release') {
    throw new MatrixError('contract must require a Release build');
  }
  const scales = raw.canonicalScales;
  if (
    !Array.isArray(scales)
    || scales.some(value => typeof value !== 'number' || !Number.isInteger(value))
    || !arrayEquals(scales, [1_000, 10_000, 50_000, 100_000])
  ) {
    throw new MatrixError('contract canonical scales are not supported');
  }
  if (integer(raw.dimension, 'contract.dimension', 1) !== 512 || integer(raw.queryCount, 'contract.queryCount', 1) !== 8) {
    throw new MatrixError('contract query profile is not supported');
  }
  if (integer(raw.runsPerQuery, 'contract.runsPerQuery', 1) !== 5 || integer(raw.resultLimit, 'contract.resultLimit', 1) !== 10) {
    throw new MatrixError('contract run profile is not supported');
  }
  if (integer(raw.minimumStableObservations, 'contract.minimumStableObservations', 1) !== 3) {
    throw new MatrixError('contract must require three observations per scale');
  }
  if (finite(raw.maximumTimingP95ToP50Ratio, 'contract.maximumTimingP95ToP50Ratio', 1) !== 1.25) {
    throw new MatrixError('contract stability ratio is not supported');
  }
  const majors = raw.supportedOperatingSystemMajors;
  if (
    !Array.isArray(majors)
    || majors.some(value => typeof value !== 'number' || !Number.isInteger(value))
    || !arrayEquals(majors, [26])
  ) {
    throw new MatrixError('contract operating-system matrix is not supported');
  }
  return raw;
}

export function loadProfiles(filePath = DEFAULT_RESOURCE_CONTRACT) {
  let contract;
  try {
    contract = resourceContract.validateContract(resourceContract.loadJson(filePath, 'resource contract'));
  } catch (error) {
    if (error instanceof resourceContract.ResourceBaselineError) {
      throw new MatrixError(`resource contract is invalid: ${error.message}`);
    }
    throw error;
  }
  const profiles = {};
  for (const [identifier, limits] of Object.entries(contract.profiles)) {
    profiles[identifier] = [limits.minimum, limits.maximum];
  }
  return profiles;
}

export function validateHost(raw, contract, profiles, profileId, label) {
  const host = exactObject(raw, HOST_KEYS, label);
  const operatingSystem = boundedString(host.operatingSystem, `${label}.operatingSystem`);
  const match = OPERATING_SYSTEM.exec(operatingSystem);
  if (!match || !contract.supportedOperatingSystemMajors.includes(Number.parseInt(match[1], 10))) {
    throw new MatrixError(`${label} is not a supported Tahoe host`);
  }
  if (host.architecture !== 'arm64') {
    throw new MatrixError(`${label}.architecture must be arm64`);
  }
  integer(host.processorCount, `${label}.processorCount`, 1);
  const memory = integer(host.physicalMemoryBytes, `${label}.physicalMemoryBytes`, 1);
  if (!Object.prototype.hasOwnProperty.call(profiles, profileId)) {
    throw new MatrixError(`unknown host profile: ${profileId}`);
  }
  const [minimum, maximum] = profiles[profileId];
  if (memory < minimum || (maximum !== null && memory > maximum)) {
    throw new MatrixError(`${label} does not match host profile ${profileId}`);
  }
  return host;
}

export function validateDistribution(raw, expectedCount, label) {
  const distribution = exactObject(raw, DISTRIBUTION_KEYS, label);
  if (integer(distribution.sampleCount, `${label}.sampleCount`, 1) !== expectedCount) {
    throw new MatrixError(`${label}.sampleCount is inconsistent`);
  }
  const p50 = finite(distribution.p50Milliseconds, `${label}.p50Milliseconds`);
  const p95 = finite(distribution.p95Milliseconds, `${label}.p95Milliseconds`);
  const maximum = finite(distribution.maximumMilliseconds, `${label}.maximumMilliseconds`);
  if (!(p50 <= p95 && p95 <= maximum)) {
    throw new MatrixError(`${label} percentiles are not monotonic`);
  }
  return {
    sampleCount: expectedCount,
    p50Milliseconds: p50,
    p95Milliseconds: p95,
    maximumMilliseconds: maximum,
  };
}

export function validateObservation(raw, contract, profiles, profileId, label) {
  const observation = exactObject(raw, OBSERVATION_KEYS, label);
  if (integer(observation.schemaVersion, `${label}.schemaVersion`, 1) !== 1) {
    throw new MatrixError(`${label}.schemaVersion must be 1`);
  }
  for (const key of ['fixtureVersion', 'measurementPolicyVersion', 'buildConfiguration']) {
    if (observation[key] !== contract[key]) {
      throw new MatrixError(`${label}.${key} does not match the contract`);
    }
  }
  const host = validateHost(observation.host, contract, profiles, profileId, `${label}.host`);
  const configuration = exactObject(observation.configuration, CONFIGURATION_KEYS, `${label}.configuration`);
  const corpusSize = integer(configuration.corpusSize, `${label}.configuration.corpusSize`, 1);
  if (!contract.canonicalScales.includes(corpusSize)) {
    throw new MatrixError(`${label} uses a noncanonical corpus size`);
  }
  for (const key of ['dimension', 'queryCount', 'runsPerQuery', 'resultLimit']) {
    const configured = integer(configuration[key], `${label}.configuration.${key}`, 1);
    if (configured !== contract[key]) {
      throw new MatrixError(`${label}.configuration.${key} does not match the contract`);
    }
  }
  const expectedRawBytes = corpusSize * contract.dimension * 4;
  if (integer(configuration.rawEmbeddingBytes, `${label}.configuration.rawEmbeddingBytes`, 1) !== expectedRawBytes) {
    throw new MatrixError(`${label}.configuration.rawEmbeddingBytes is inconsistent`);
  }
  integer(configuration.controlDatabaseBytes, `${label}.configuration.controlDatabaseBytes`, 1);
  finite(configuration.fixturePreparationMilliseconds, `${label}.configuration.fixturePreparationMilliseconds`);
  if (configuration.buildOrder !== BUILD_ORDER) {
    throw new MatrixError(`${label}.configuration.buildOrder is not supported`);
  }

  const {engines} = observation;
  if (!Array.isArray(engines) || engines.length !== ENGINE_ORDER.length) {
    throw new MatrixError(`${label}.engines must contain the two exact engines`);
  }
  const parsedEngines = [];
  const sampleCount = contract.queryCount * contract.runsPerQuery;
  for (let index = 0; index < ENGINE_ORDER.length; index += 1) {
    const expectedEngine = ENGINE_ORDER[index];
    const engine = exactObject(engines[index], ENGINE_KEYS, `${label}.engines[${index}]`);
    if (engine.engine !== expectedEngine) {
      throw new MatrixError(`${label}.engines must use canonical order`);
    }
    if (integer(engine.resultCount, `${label}.${expectedEngine}.resultCount`, 1) !== contract.resultLimit) {
      throw new MatrixError(`${label}.${expectedEngine}.resultCount is incomplete`);
    }
    parsedEngines.push({
      engine: expectedEngine,
      buildMilliseconds: finite(engine.buildMilliseconds, `${label}.${expectedEngine}.buildMilliseconds`),
      queryWallMilliseconds: validateDistribution(
        engine.queryWallMilliseconds,
        sampleCount,
        `${label}.${expectedEngine}.queryWallMilliseconds`,
      ),
      resultCount: contract.resultLimit,
    });
  }

  const agreement = exactObject(observation.agreement, AGREEMENT_KEYS, `${label}.agreement`);
  const comparisonCount = sampleCount;
  const expectedOverlap = comparisonCount * contract.resultLimit;
  if (integer(agreement.comparisonCount, `${label}.agreement.comparisonCount`, 1) !== comparisonCount) {
    throw new MatrixError(`${label}.agreement.comparisonCount is inconsistent`);
  }
  if (integer(agreement.expectedTopHitCount, `${label}.agreement.expectedTopHitCount`, 1) !== comparisonCount) {
    throw new MatrixError(`${label}.agreement.expectedTopHitCount is inconsistent`);
  }
  for (const [key, maximum] of [
    ['topHitMatchCount', comparisonCount],
    ['exactRankMatchCount', comparisonCount],
    ['overlapAtKCount', expectedOverlap],
  ]) {
    const count = integer(agreement[key], `${label}.agreement.${key}`);
    if (count > maximum) {
      throw new MatrixError(`${label}.agreement.${key} exceeds its bound`);
    }
  }

  return {
    host,
    configuration,
    engines: parsedEngines,
    agreement,
  };
}

export function nearestRank(values) {
  if (!values || values.length === 0) {
    throw new MatrixError('cannot summarize an empty measurement set');
  }
  const ordered = [...values].sort((left, right) => left - right);
  const percentile = fraction => {
    const index = Math.min(ordered.length - 1, Math.max(0, Math.ceil(ordered.length * fraction) - 1));
    return ordered[index];
  };
  return {
    sampleCount: ordered.length,
    p50: percentile(0.50),
    p95: percentile(0.95),
    maximum: ordered[ordered.length - 1],
  };
}

export function stable(distribution, maximumRatio) {
  const {p50, p95} = distribution;
  if (p50 === 0) {
    return p95 === 0;
  }
  return p95 / p50 <= maximumRatio;
}

export function queryObservationIsStable(distribution, maximumRatio) {
  const p50 = distribution.p50Milliseconds;
  const p95 = distribution.p95Milliseconds;
  if (p50 === 0) {
    return p95 === 0;
  }
  return p95 / p50 <= maximumRatio;
}

export function timingRatio(p50, p95) {
  if (p50 === 0) {
    return p95 === 0 ? 1.0 : null;
  }
  return p95 / p50;
}

function aggregateScale(corpusSize, observations, contract) {
  const required = contract.minimumStableObservations;
  if (observations.length > required) {
    throw new MatrixError(`scale ${corpusSize} has excess or duplicate observations`);
  }
  if (observations.length < required) {
    return {
      corpusSize,
      state: 'incomplete',
      observationCount: observations.length,
      rawEmbeddingBytes: corpusSize * contract.dimension * 4,
      controlDatabaseBytes: null,
      fixturePreparationMilliseconds: null,
      engines: [],
      agreement: null,
    };
  }

  const fixture = nearestRank(observations.map(item => item.configuration.fixturePreparationMilliseconds));
  const databaseBytes = nearestRank(observations.map(item => item.configuration.controlDatabaseBytes));
  const maximumRatio = contract.maximumTimingP95ToP50Ratio;
  let timingStable = stable(fixture, maximumRatio);
  const engineRows = [];
  for (let engineIndex = 0; engineIndex < ENGINE_ORDER.length; engineIndex += 1) {
    const engineName = ENGINE_ORDER[engineIndex];
    const engineObservations = observations.map(item => item.engines[engineIndex]);
    const build = nearestRank(engineObservations.map(item => item.buildMilliseconds));
    const p50 = nearestRank(engineObservations.map(item => item.queryWallMilliseconds.p50Milliseconds));
    const p95 = nearestRank(engineObservations.map(item => item.queryWallMilliseconds.p95Milliseconds));
    const maximum = nearestRank(engineObservations.map(item => item.queryWallMilliseconds.maximumMilliseconds));
    const internallyStable = engineObservations.every(
      item => queryObservationIsStable(item.queryWallMilliseconds, maximumRatio),
    );
    const withinObservationRatios = engineObservations.map(item => timingRatio(
      item.queryWallMilliseconds.p50Milliseconds,
      item.queryWallMilliseconds.p95Milliseconds,
    ));
    const maximumWithinObservationRatio = withinObservationRatios.some(value => value === null)
      ? null
      : Math.max(...withinObservationRatios);
    timingStable = timingStable
      && stable(build, maximumRatio)
      && stable(p50, maximumRatio)
      && stable(p95, maximumRatio)
      && internallyStable;
    engineRows.push({
      engine: engineName,
      buildMilliseconds: build,
      queryWallMilliseconds: {
        p50Observation: p50,
        p95Observation: p95,
        maximumObservation: maximum,
      },
      maximumWithinObservationTimingP95ToP50Ratio: maximumWithinObservationRatio,
      resultCount: contract.resultLimit,
    });
  }

  const agreement = {};
  for (const key of AGREEMENT_KEYS) {
    agreement[key] = observations.reduce((acc, item) => acc + item.agreement[key], 0);
  }
  const expectedComparisons = required * contract.queryCount * contract.runsPerQuery;
  const expectedOverlap = expectedComparisons * contract.resultLimit;
  const resultAgreement = agreement.comparisonCount === expectedComparisons
    && agreement.expectedTopHitCount === expectedComparisons
    && agreement.topHitMatchCount === expectedComparisons
    && agreement.overlapAtKCount === expectedOverlap;
  const state = timingStable && resultAgreement
    ? 'pass'
    : !timingStable
      ? 'unstable'
      : 'agreement-failed';

  return {
    corpusSize,
    state,
    observationCount: required,
    rawEmbeddingBytes: corpusSize * contract.dimension * 4,
    controlDatabaseBytes: databaseBytes,
    fixturePreparationMilliseconds: fixture,
    engines: engineRows,
    agreement,
  };
}

export function buildReceipt(
  rawObservations,
  contract,
  profiles,
  profileId,
  sourceCommit,
  toolchain,
  generatedAt = null,
) {
  if (typeof sourceCommit !== 'string' || !COMMIT.test(sourceCommit)) {
    throw new MatrixError('source commit must be a lowercase 40-character SHA');
  }
  if (typeof toolchain !== 'string' || !TOOLCHAIN.test(toolchain) || toolchain.length > 160) {
    throw new MatrixError('toolchain must be one bounded Apple Swift version line');
  }
  const parsed = rawObservations.map(
    (value, index) => validateObservation(value, contract, profiles, profileId, `observations[${index}]`),
  );
  if (parsed.length === 0) {
    throw new MatrixError('observation stream is empty');
  }
  const canonical = rawObservations.map(value => canonicalJson(value, 0));
  if (new Set(canonical).size !== canonical.length) {
    throw new MatrixError('observation stream repeats an identical observation');
  }
  const hosts = new Set(parsed.map(item => canonicalJson(item.host, 0)));
  if (hosts.size !== 1) {
    throw new MatrixError('observations came from different hosts');
  }
  const {host} = parsed[0];
  const byScale = new Map(contract.canonicalScales.map(scale => [scale, []]));
  for (const item of parsed) {
    byScale.get(item.configuration.corpusSize).push(item);
  }
  const scales = contract.canonicalScales.map(scale => aggregateScale(scale, byScale.get(scale), contract));
  const outcome = scales.every(scale => scale.state === 'pass') ? 'pass' : 'blocked';
  const timestamp = utcTimestamp(generatedAt ?? new Date().toISOString(), 'receipt.generatedAt');
  return {
    schemaVersion: contract.hostReceiptSchemaVersion,
    kind: 'exact-path-shadow-host-receipt',
    generatedAt: timestamp,
    sourceCommit,
    toolchain,
    fixtureVersion: contract.fixtureVersion,
    measurementPolicyVersion: contract.measurementPolicyVersion,
    stabilityPolicyVersion: contract.stabilityPolicyVersion,
    buildConfiguration: contract.buildConfiguration,
    hostProfile: profileId,
    host,
    configuration: {
      dimension: contract.dimension,
      queryCount: contract.queryCount,
      runsPerQuery: contract.runsPerQuery,
      resultLimit: contract.resultLimit,
      minimumStableObservations: contract.minimumStableObservations,
      maximumTimingP95ToP50Ratio: contract.maximumTimingP95ToP50Ratio,
      buildOrder: BUILD_ORDER,
    },
    outcome,
    scales,
  };
}

export function validateNearestRankDistribution(raw, expectedCount, label, {integral = false} = {}) {
  const distribution = exactObject(raw, NEAREST_RANK_KEYS, label);
  if (integer(distribution.sampleCount, `${label}.sampleCount`, 1) !== expectedCount) {
    throw new MatrixError(`${label}.sampleCount is inconsistent`);
  }
  const parse = key => (integral ? integer(distribution[key], `${label}.${key}`) : finite(distribution[key], `${label}.${key}`));
  const p50 = parse('p50');
  const p95 = parse('p95');
  const maximum = parse('maximum');
  if (!(p50 <= p95 && p95 <= maximum)) {
    throw new MatrixError(`${label} percentiles are not monotonic`);
  }
  return {sampleCount: expectedCount, p50, p95, maximum};
}

function validateHostReceiptScale(raw, expectedCorpusSize, contract, label) {
  const scale = exactObject(raw, HOST_RECEIPT_SCALE_KEYS, label);
  const corpusSize = integer(scale.corpusSize, `${label}.corpusSize`, 1);
  if (corpusSize !== expectedCorpusSize) {
    throw new MatrixError(`${label}.corpusSize is not in canonical order`);
  }
  const state = boundedString(scale.state, `${label}.state`, 32);
  if (!HOST_RECEIPT_SCALE_STATES.has(state)) {
    throw new MatrixError(`${label}.state is not supported`);
  }
  const observationCount = integer(scale.observationCount, `${label}.observationCount`);
  const required = contract.minimumStableObservations;
  if (observationCount > required) {
    throw new MatrixError(`${label}.observationCount exceeds the contract`);
  }
  const expectedRawBytes = corpusSize * contract.dimension * 4;
  if (integer(scale.rawEmbeddingBytes, `${label}.rawEmbeddingBytes`, 1) !== expectedRawBytes) {
    throw new MatrixError(`${label}.rawEmbeddingBytes is inconsistent`);
  }
  if (observationCount < required) {
    if (
      state !== 'incomplete'
      || scale.controlDatabaseBytes !== null
      || scale.fixturePreparationMilliseconds !== null
      || !Array.isArray(scale.engines)
      || scale.engines.length !== 0
      || scale.agreement !== null
    ) {
      throw new MatrixError(`${label} has an inconsistent incomplete shape`);
    }
    return scale;
  }

  const fixture = validateNearestRankDistribution(
    scale.fixturePreparationMilliseconds,
    required,
    `${label}.fixturePreparationMilliseconds`,
  );
  validateNearestRankDistribution(scale.controlDatabaseBytes, required, `${label}.controlDatabaseBytes`, {
    integral: true,
  });
  let timingStable = stable(fixture, contract.maximumTimingP95ToP50Ratio);

  const {engines} = scale;
  if (!Array.isArray(engines) || engines.length !== ENGINE_ORDER.length) {
    throw new MatrixError(`${label}.engines must contain the two exact engines`);
  }
  for (let index = 0; index < ENGINE_ORDER.length; index += 1) {
    const expectedEngine = ENGINE_ORDER[index];
    const engineLabel = `${label}.engines[${index}]`;
    const engine = exactObject(engines[index], HOST_RECEIPT_ENGINE_KEYS, engineLabel);
    if (engine.engine !== expectedEngine) {
      throw new MatrixError(`${label}.engines must use canonical order`);
    }
    const build = validateNearestRankDistribution(
      engine.buildMilliseconds,
      required,
      `${engineLabel}.buildMilliseconds`,
    );
    const query = exactObject(engine.queryWallMilliseconds, HOST_RECEIPT_QUERY_KEYS, `${engineLabel}.queryWallMilliseconds`);
    const p50 = validateNearestRankDistribution(
      query.p50Observation,
      required,
      `${engineLabel}.queryWallMilliseconds.p50Observation`,
    );
    const p95 = validateNearestRankDistribution(
      query.p95Observation,
      required,
      `${engineLabel}.queryWallMilliseconds.p95Observation`,
    );
    const maximum = validateNearestRankDistribution(
      query.maximumObservation,
      required,
      `${engineLabel}.queryWallMilliseconds.maximumObservation`,
    );
    for (const percentile of ['p50', 'p95', 'maximum']) {
      if (!(p50[percentile] <= p95[percentile] && p95[percentile] <= maximum[percentile])) {
        throw new MatrixError(`${engineLabel}.queryWallMilliseconds distributions are not monotonic`);
      }
    }
    const withinRatioRaw = engine.maximumWithinObservationTimingP95ToP50Ratio;
    const withinRatio = withinRatioRaw === null
      ? null
      : finite(withinRatioRaw, `${engineLabel}.maximumWithinObservationTimingP95ToP50Ratio`, 1);
    const maximumP50 = p50.maximum;
    const maximumP95 = p95.maximum;
    if (maximumP50 === 0) {
      const expectedZeroRatio = maximumP95 === 0 ? 1.0 : null;
      if (withinRatio !== expectedZeroRatio) {
        throw new MatrixError(
          `${engineLabel}.maximumWithinObservationTimingP95ToP50Ratio is inconsistent with zero-median evidence`,
        );
      }
    } else if (withinRatio !== null && withinRatio + 1e-12 < maximumP95 / maximumP50) {
      throw new MatrixError(
        `${engineLabel}.maximumWithinObservationTimingP95ToP50Ratio is below its aggregate lower bound`,
      );
    }
    timingStable = timingStable
      && stable(build, contract.maximumTimingP95ToP50Ratio)
      && stable(p50, contract.maximumTimingP95ToP50Ratio)
      && stable(p95, contract.maximumTimingP95ToP50Ratio)
      && withinRatio !== null
      && withinRatio <= contract.maximumTimingP95ToP50Ratio;
    if (integer(engine.resultCount, `${engineLabel}.resultCount`, 1) !== contract.resultLimit) {
      throw new MatrixError(`${engineLabel}.resultCount is inconsistent`);
    }
  }

  const agreement = exactObject(scale.agreement, AGREEMENT_KEYS, `${label}.agreement`);
  const expectedComparisons = required * contract.queryCount * contract.runsPerQuery;
  const expectedOverlap = expectedComparisons * contract.resultLimit;
  if (integer(agreement.comparisonCount, `${label}.agreement.comparisonCount`, 1) !== expectedComparisons) {
    throw new MatrixError(`${label}.agreement.comparisonCount is inconsistent`);
  }
  if (integer(agreement.expectedTopHitCount, `${label}.agreement.expectedTopHitCount`, 1) !== expectedComparisons) {
    throw new MatrixError(`${label}.agreement.expectedTopHitCount is inconsistent`);
  }
  for (const [key, maximum] of [
    ['topHitMatchCount', expectedComparisons],
    ['exactRankMatchCount', expectedComparisons],
    ['overlapAtKCount', expectedOverlap],
  ]) {
    const count = integer(agreement[key], `${label}.agreement.${key}`);
    if (count > maximum) {
      throw new MatrixError(`${label}.agreement.${key} exceeds its bound`);
    }
  }
  const resultAgreement = agreement.topHitMatchCount === expectedComparisons
    && agreement.overlapAtKCount === expectedOverlap;
  const expectedState = timingStable && resultAgreement
    ? 'pass'
    : !timingStable
      ? 'unstable'
      : 'agreement-failed';
  if (state !== expectedState) {
    throw new MatrixError(`${label}.state is inconsistent with its aggregate evidence`);
  }
  return scale;
}

export function validateHostReceipt(raw, contract, profiles, label = 'host receipt') {
  const receipt = exactObject(raw, HOST_RECEIPT_KEYS, label);
  if (integer(receipt.schemaVersion, `${label}.schemaVersion`, 1) !== contract.hostReceiptSchemaVersion) {
    throw new MatrixError(`${label}.schemaVersion is not supported`);
  }
  if (receipt.kind !== 'exact-path-shadow-host-receipt') {
    throw new MatrixError(`${label}.kind is not supported`);
  }
  utcTimestamp(receipt.generatedAt, `${label}.generatedAt`);
  if (typeof receipt.sourceCommit !== 'string' || !COMMIT.test(receipt.sourceCommit)) {
    throw new MatrixError(`${label}.sourceCommit is invalid`);
  }
  if (typeof receipt.toolchain !== 'string' || !TOOLCHAIN.test(receipt.toolchain)) {
    throw new MatrixError(`${label}.toolchain is invalid`);
  }
  for (const key of ['fixtureVersion', 'measurementPolicyVersion', 'stabilityPolicyVersion', 'buildConfiguration']) {
    if (receipt[key] !== contract[key]) {
      throw new MatrixError(`${label}.${key} does not match the contract`);
    }
  }
  const profile = boundedString(receipt.hostProfile, `${label}.hostProfile`, 64);
  validateHost(receipt.host, contract, profiles, profile, `${label}.host`);

  const configuration = exactObject(receipt.configuration, HOST_RECEIPT_CONFIGURATION_KEYS, `${label}.configuration`);
  for (const key of ['dimension', 'queryCount', 'runsPerQuery', 'resultLimit', 'minimumStableObservations']) {
    if (integer(configuration[key], `${label}.configuration.${key}`, 1) !== contract[key]) {
      throw new MatrixError(`${label}.configuration.${key} is inconsistent`);
    }
  }
  if (
    finite(configuration.maximumTimingP95ToP50Ratio, `${label}.configuration.maximumTimingP95ToP50Ratio`, 1)
    !== contract.maximumTimingP95ToP50Ratio
  ) {
    throw new MatrixError(`${label}.configuration.maximumTimingP95ToP50Ratio is inconsistent`);
  }
  if (configuration.buildOrder !== BUILD_ORDER) {
    throw new MatrixError(`${label}.configuration.buildOrder is inconsistent`);
  }

  const {scales} = receipt;
  if (!Array.isArray(scales) || scales.length !== contract.canonicalScales.length) {
    throw new MatrixError(`${label}.scales must cover every canonical scale`);
  }
  const validatedScales = contract.canonicalScales.map((corpusSize, index) => validateHostReceiptScale(
    scales[index],
    corpusSize,
    contract,
    `${label}.scales[${index}]`,
  ));
  const expectedOutcome = validatedScales.every(scale => scale.state === 'pass') ? 'pass' : 'blocked';
  if (receipt.outcome !== expectedOutcome) {
    throw new MatrixError(`${label}.outcome is inconsistent with its scales`);
  }
  return receipt;
}

function parseArguments(argv) {
  const options = {
    input: null,
    profile: null,
    commit: null,
    toolchain: null,
    contract: DEFAULT_CONTRACT,
    resourceContract: DEFAULT_RESOURCE_CONTRACT,
  };
  const flagMap = {
    '--input': 'input',
    '--profile': 'profile',
    '--commit': 'commit',
    '--toolchain': 'toolchain',
    '--contract': 'contract',
    '--resource-contract': 'resourceContract',
  };
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!Object.prototype.hasOwnProperty.call(flagMap, token)) {
      throw new MatrixError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= argv.length) {
      throw new MatrixError(`option ${token} requires a value`);
    }
    options[flagMap[token]] = argv[index + 1];
    index += 1;
  }
  for (const field of ['input', 'profile', 'commit', 'toolchain']) {
    if (options[field] === null) {
      throw new MatrixError(`missing required option: --${field}`);
    }
  }
  return options;
}

export function mainFromArgs(argv = process.argv.slice(2), {stdout = process.stdout} = {}) {
  const options = parseArguments(argv);
  const contract = loadContract(options.contract);
  const profiles = loadProfiles(options.resourceContract);
  const observations = readObservations(options.input);
  const receipt = buildReceipt(
    observations,
    contract,
    profiles,
    options.profile,
    options.commit,
    options.toolchain,
  );
  stdout.write(`${canonicalJson(receipt, 0)}\n`);
  return receipt.outcome === 'pass' ? 0 : 1;
}

export function main(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr} = {}) {
  try {
    return mainFromArgs(argv, {stdout});
  } catch (error) {
    if (error instanceof MatrixError) {
      stderr.write(`exact-path matrix error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
