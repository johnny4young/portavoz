#!/usr/bin/env node
// Build, compare, and retain content-free semantic-scale Release evidence.

import {spawnSync} from 'node:child_process';
import {createHash, randomBytes} from 'node:crypto';
import {
  closeSync,
  constants,
  fchmodSync,
  fstatSync,
  fsyncSync,
  lstatSync,
  mkdirSync,
  openSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  readSync,
  realpathSync,
  renameSync,
  statSync,
  unlinkSync,
  writeSync,
} from 'node:fs';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {compareCodePoints, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export const SCHEMA_VERSION = 2;
export const MANIFEST_KIND = 'semantic-scale-run-manifest';
export const COMPARISON_KIND = 'semantic-scale-comparison';
export const CONTROL_BASELINE_KIND = 'semantic-scale-control-baseline';
export const CROSS_HOST_MATRIX_KIND = 'semantic-scale-cross-host-matrix';
export const CANONICAL_SCALES = Object.freeze([1_000, 10_000, 50_000, 100_000]);
export const CONTROL_OBSERVATION_COUNT = 3;
export const MAXIMUM_TIMING_RATIO = 1.25;
export const HUNDRED_THOUSAND_BUDGET_MILLISECONDS = 100.0;
export const GIBIBYTE = 1_073_741_824;

export const CROSS_HOST_PROFILE_SPECS = Object.freeze([
  Object.freeze({
    id: 'memory-8gb',
    minimumPhysicalMemoryBytes: 7 * GIBIBYTE,
    maximumPhysicalMemoryBytes: 10 * GIBIBYTE,
  }),
  Object.freeze({
    id: 'memory-16gb',
    minimumPhysicalMemoryBytes: 14 * GIBIBYTE,
    maximumPhysicalMemoryBytes: 18 * GIBIBYTE,
  }),
  Object.freeze({
    id: 'reference',
    minimumPhysicalMemoryBytes: 32 * GIBIBYTE,
    maximumPhysicalMemoryBytes: null,
  }),
]);

export const CROSS_HOST_OPERATING_SYSTEMS = Object.freeze([
  Object.freeze({family: 'tahoe', majorVersion: 26}),
]);

export const CANONICAL_CONFIGURATION = Object.freeze({
  measurementRuns: 20,
  warmupRuns: 2,
  embeddingDimension: 512,
  resultLimit: 12,
  segmentsPerMeeting: 200,
  queryVariants: 1,
});

const HEX_40 = /^[0-9a-f]{40}$/;
const HEX_64 = /^[0-9a-f]{64}$/;
export const EMPTY_SHA256 = createHash('sha256').update(Buffer.alloc(0)).digest('hex');
const TIMESTAMP = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?Z$/;
const OS_DESCRIPTION = /^Version (?<version>\d+\.\d+(?:\.\d+)?) \(Build (?<build>[0-9A-Za-z]+)\)$/;
const SWIFT_TARGET = /^(?<architecture>[A-Za-z0-9_]+)-apple-macosx(?<major>\d+)\.\d+(?:\.\d+)?$/;

const REPORT_KEYS = new Set([
  'schemaVersion',
  'generatedAt',
  'buildConfiguration',
  'host',
  'configuration',
  'semanticProfile',
  'semanticAssets',
  'fixture',
  'queryPack',
  'checkpoint',
]);
const HOST_KEYS = new Set([
  'operatingSystem',
  'architecture',
  'processorCount',
  'physicalMemoryBytes',
]);
const SNAPSHOT_HOST_KEYS = new Set([...HOST_KEYS, 'hardwareModel', 'operatingSystemBuild']);
const CONFIGURATION_KEYS = new Set(Object.keys(CANONICAL_CONFIGURATION));
const PROFILE_KEYS = new Set([
  'modelIdentifier',
  'modelRevision',
  'vectorDimension',
  'pipelineIdentifier',
  'pipelineRevision',
  'vectorSchemaVersion',
  'fingerprint',
]);
const ASSET_KEYS = new Set([
  'provider',
  'script',
  'availability',
  'downloadPolicy',
  'usedByMeasuredVectors',
]);
const FIXTURE_KEYS = new Set([
  'version',
  'contentSource',
  'userLibraryAccess',
  'vectorGenerator',
  'transcriptGenerator',
  'ephemeralIdentityPolicy',
]);
const REPORT_QUERY_PACK_KEYS = new Set(['version', 'selectionPolicy', 'firstQueryIndex']);
const MANIFEST_QUERY_PACK_KEYS = new Set([
  'version',
  'selectionPolicy',
  'queryVariants',
  'resultLimit',
]);
const CHECKPOINT_KEYS = new Set([
  'totalSegments',
  'meetingCount',
  'seedMilliseconds',
  'databaseBytes',
  'rawEmbeddingBytes',
  'resultCount',
  'stageTimings',
  'wallTime',
  'processCPUTime',
  'baselinePhysicalFootprint',
  'peakPhysicalFootprint',
  'incrementalPeakPhysicalFootprint',
  'endingPhysicalFootprint',
]);
const MANIFEST_CHECKPOINT_KEYS = new Set([...CHECKPOINT_KEYS, 'firstQueryIndex']);
const STAGE_TIMINGS_KEYS = new Set([
  'storeOpen',
  'corpusSeed',
  'warmupQueries',
  'measuredQueries',
]);
const STAGE_KEYS = new Set(['wallTime', 'processCPUTime']);
const MILLISECOND_DISTRIBUTION_KEYS = new Set([
  'sampleCount',
  'p50Milliseconds',
  'p95Milliseconds',
  'maximumMilliseconds',
]);
const BYTE_DISTRIBUTION_KEYS = new Set([
  'sampleCount',
  'p50Bytes',
  'p95Bytes',
  'maximumBytes',
]);
const SNAPSHOT_KEYS = new Set([
  'schemaVersion',
  'source',
  'binary',
  'toolchain',
  'host',
  'releaseBuild',
]);
const SOURCE_KEYS = new Set(['commit', 'worktreeClean', 'worktreeStateSHA256']);
const BINARY_KEYS = new Set(['sha256', 'sizeBytes']);
const TOOLCHAIN_KEYS = new Set(['swift', 'target', 'xcode', 'xcodeBuild']);
const RELEASE_BUILD_KEYS = new Set(['wallMilliseconds']);
const STAGE_POLICY_KEYS = new Set(['version', 'wallClock', 'processCPU', 'percentile']);
const COMPARABILITY_KEYS = new Set([
  'identitySHA256',
  'measurementScope',
  'retentionEligible',
  'reasons',
]);
const MANIFEST_KEYS = new Set([
  'schemaVersion',
  'kind',
  'generatedAt',
  'source',
  'binary',
  'toolchain',
  'host',
  'releaseBuild',
  'buildConfiguration',
  'configuration',
  'semanticProfile',
  'semanticAssets',
  'fixture',
  'queryPack',
  'stagePolicy',
  'comparability',
  'checkpoints',
]);
const OBSERVATION_SUMMARY_KEYS = new Set(['sampleCount', 'p50', 'p95', 'minimum', 'maximum']);
const TIMING_AGGREGATE_KEYS = new Set([
  'sampleCountPerObservation',
  'observations',
  'p50Milliseconds',
  'p95Milliseconds',
  'maximumMilliseconds',
  'p95ToP50Ratio',
  'acrossObservationP95MaximumToMinimumRatio',
]);
const BYTE_AGGREGATE_KEYS = new Set([
  'sampleCountPerObservation',
  'observations',
  'p50Bytes',
  'p95Bytes',
  'maximumBytes',
]);
const CONTROL_CHECKPOINT_KEYS = new Set([
  'totalSegments',
  'meetingCount',
  'rawEmbeddingBytes',
  'resultCount',
  'firstQueryIndex',
  'databaseBytes',
  'stageTimings',
  'footprint',
  'measuredQueryStability',
  'budget',
]);
const CONTROL_BASELINE_KEYS = new Set([
  'schemaVersion',
  'kind',
  'generatedAt',
  'identity',
  'collection',
  'scope',
  'policy',
  'authority',
  'checkpoints',
  'outcome',
  'reasons',
  'receiptSHA256',
]);
const CROSS_HOST_MATRIX_KEYS = new Set([
  'schemaVersion',
  'kind',
  'generatedAt',
  'policy',
  'coverage',
  'comparability',
  'receipts',
  'outcome',
  'reasons',
  'authority',
  'matrixSHA256',
]);

// Float-valued schema keys serialized with a trailing ".0" when integral so
// SHA-256 receipts match existing checked-in evidence byte-for-byte.
const ALWAYS_FLOAT_KEYS = new Set([
  'budgetMaximumMilliseconds',
  'maximumTimingRatio',
  'maximumAllowedRatio',
  'wallMaximumWithinObservationRatio',
  'cpuMaximumWithinObservationRatio',
  'wallAcrossObservationRatio',
  'cpuAcrossObservationRatio',
  'acrossObservationP95MaximumToMinimumRatio',
  'wallMilliseconds',
  'seedMilliseconds',
  'p50Milliseconds',
  'p95Milliseconds',
  'maximumMilliseconds',
  'wallP95Milliseconds',
  'cpuP95Milliseconds',
  'p50Observation',
  'p95Observation',
  'minimumObservation',
  'maximumObservation',
]);

const FLOAT_SUMMARY_PARENTS = new Set([
  'p50Milliseconds',
  'p95Milliseconds',
  'maximumMilliseconds',
  'p95ToP50Ratio',
]);

const SUMMARY_VALUE_KEYS = new Set(['minimum', 'p50', 'p95', 'maximum']);

export class ManifestError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ManifestError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function sha256Hex(buffer) {
  return createHash('sha256').update(buffer).digest('hex');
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

function formatFloat(value) {
  if (!Number.isFinite(value)) {
    throw new ManifestError('cannot serialize non-finite JSON number');
  }
  if (Object.is(value, -0)) {
    return '-0.0';
  }
  const text = String(value);
  return text.includes('.') || text.includes('e') || text.includes('E') ? text : `${text}.0`;
}

function serializeCanonical(value, space = 0) {
  const indent = ' '.repeat(space);
  const write = (item, depth, currentKey, parentKey) => {
    if (typeof item === 'number') {
      const asFloat = ALWAYS_FLOAT_KEYS.has(currentKey)
        || (SUMMARY_VALUE_KEYS.has(currentKey) && FLOAT_SUMMARY_PARENTS.has(parentKey));
      return asFloat ? formatFloat(item) : JSON.stringify(item);
    }
    if (item === null || typeof item !== 'object') {
      return JSON.stringify(item);
    }
    const inner = space ? `\n${indent.repeat(depth + 1)}` : '';
    const close = space ? `\n${indent.repeat(depth)}` : '';
    const separator = space ? ': ' : ':';
    const parts = Array.isArray(item)
      ? item.map(element => write(element, depth + 1, null, currentKey))
      : Object.keys(item)
        .sort(compareCodePoints)
        .map(key => `${JSON.stringify(key)}${separator}${write(item[key], depth + 1, key, currentKey)}`);
    const [open, end] = Array.isArray(item) ? ['[', ']'] : ['{', '}'];
    return parts.length === 0 ? open + end : `${open}${inner}${parts.join(`,${inner}`)}${close}${end}`;
  };
  return write(value, 0, null, null);
}

export function canonicalJson(value) {
  return Buffer.from(serializeCanonical(value, 0), 'utf8');
}

export function readJson(filePath, label) {
  let text;
  try {
    text = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(filePath));
  } catch {
    throw new ManifestError(`cannot read ${label}`);
  }
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new ManifestError(`duplicate JSON key: ${error.key}`);
    }
    const posMatch = /at position (\d+)/.exec(error.message);
    if (posMatch) {
      const slice = text.slice(Number(posMatch[1]));
      if (/^(?:-?Infinity|NaN)\b/.test(slice)) {
        throw new ManifestError(`${label} contains non-finite JSON`);
      }
    }
    if (/Non-finite JSON number/.test(error.message)) {
      throw new ManifestError(`${label} contains non-finite JSON`);
    }
    throw new ManifestError(`${label} is not valid JSON`);
  }
}

export function exactObject(value, keys, label) {
  if (!isPlainObject(value)) {
    throw new ManifestError(`${label} must be an object`);
  }
  const actual = new Set(Object.keys(value));
  const missing = [...keys].filter(key => !actual.has(key)).sort(compareCodePoints);
  const extra = [...actual].filter(key => !keys.has(key)).sort(compareCodePoints);
  if (missing.length > 0 || extra.length > 0) {
    const details = [];
    if (missing.length > 0) {
      details.push(`missing ${missing.join(', ')}`);
    }
    if (extra.length > 0) {
      details.push(`forbidden ${extra.join(', ')}`);
    }
    throw new ManifestError(`${label} has an invalid shape: ${details.join('; ')}`);
  }
  return value;
}

export function exactInt(value, label, {minimum = 0} = {}) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < minimum) {
    throw new ManifestError(`${label} must be an integer >= ${minimum}`);
  }
  return value;
}

export function finiteNumber(value, label, {minimum = 0} = {}) {
  if (typeof value !== 'number') {
    throw new ManifestError(`${label} must be a finite number`);
  }
  if (!Number.isFinite(value) || value < minimum) {
    throw new ManifestError(`${label} must be a finite number >= ${minimum}`);
  }
  return value;
}

export function boundedString(value, label, {pattern = null, maximum = 200} = {}) {
  if (typeof value !== 'string' || value.length === 0 || value.length > maximum) {
    throw new ManifestError(`${label} must be a non-empty bounded string`);
  }
  if (pattern !== null && !pattern.test(value)) {
    throw new ManifestError(`${label} has an invalid format`);
  }
  return value;
}

export function exactBool(value, label) {
  if (typeof value !== 'boolean') {
    throw new ManifestError(`${label} must be a boolean`);
  }
  return value;
}

function parseUtcTimestampNanos(value, label) {
  const text = boundedString(value, label, {pattern: TIMESTAMP, maximum: 40});
  const match = TIMESTAMP.exec(text);
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6]);
  const fracRaw = (match[7] ?? '').slice(0, 9);
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) {
    throw new ManifestError(`${label} is not a valid UTC timestamp`);
  }
  const probe = new Date(Date.UTC(year, month - 1, day, hour, minute, second));
  if (
    probe.getUTCFullYear() !== year
    || probe.getUTCMonth() !== month - 1
    || probe.getUTCDate() !== day
  ) {
    throw new ManifestError(`${label} is not a valid UTC timestamp`);
  }
  const epochSeconds = BigInt(Math.trunc(probe.getTime() / 1000));
  return epochSeconds * 1_000_000_000n + BigInt(fracRaw.padEnd(9, '0'));
}

export function validateTimestamp(value, label) {
  parseUtcTimestampNanos(value, label);
  return value;
}

export function validateDistribution(value, label, {expectedCount, byteDistribution = false}) {
  const keys = byteDistribution ? BYTE_DISTRIBUTION_KEYS : MILLISECOND_DISTRIBUTION_KEYS;
  const distribution = exactObject(value, keys, label);
  const count = exactInt(distribution.sampleCount, `${label}.sampleCount`, {minimum: 1});
  if (count !== expectedCount) {
    throw new ManifestError(`${label}.sampleCount ${count} does not match ${expectedCount}`);
  }
  const suffix = byteDistribution ? 'Bytes' : 'Milliseconds';
  const parse = byteDistribution
    ? (item, itemLabel) => exactInt(item, itemLabel)
    : (item, itemLabel) => finiteNumber(item, itemLabel);
  const p50 = parse(distribution[`p50${suffix}`], `${label}.p50${suffix}`);
  const p95 = parse(distribution[`p95${suffix}`], `${label}.p95${suffix}`);
  const maximum = parse(distribution[`maximum${suffix}`], `${label}.maximum${suffix}`);
  if (!(p50 <= p95 && p95 <= maximum)) {
    throw new ManifestError(`${label} percentiles are not monotonic`);
  }
  return distribution;
}

export function validateHost(value, label, {snapshot = false} = {}) {
  const keys = snapshot ? SNAPSHOT_HOST_KEYS : HOST_KEYS;
  const host = exactObject(value, keys, label);
  boundedString(host.operatingSystem, `${label}.operatingSystem`);
  boundedString(host.architecture, `${label}.architecture`, {
    pattern: /^[A-Za-z0-9_-]+$/,
    maximum: 32,
  });
  exactInt(host.processorCount, `${label}.processorCount`, {minimum: 1});
  exactInt(host.physicalMemoryBytes, `${label}.physicalMemoryBytes`, {minimum: 1});
  if (snapshot) {
    boundedString(host.hardwareModel, `${label}.hardwareModel`, {
      pattern: /^[A-Za-z0-9,._-]+$/,
      maximum: 80,
    });
    boundedString(host.operatingSystemBuild, `${label}.operatingSystemBuild`, {
      pattern: /^[0-9A-Za-z]+$/,
      maximum: 32,
    });
    const match = OS_DESCRIPTION.exec(host.operatingSystem);
    if (!match || match.groups.build !== host.operatingSystemBuild) {
      throw new ManifestError(`${label} operating-system identity is inconsistent`);
    }
  }
  return host;
}

export function validateConfiguration(value, label) {
  const configuration = exactObject(value, CONFIGURATION_KEYS, label);
  for (const key of CONFIGURATION_KEYS) {
    exactInt(configuration[key], `${label}.${key}`, {minimum: 1});
  }
  if (configuration.queryVariants < 1 || configuration.queryVariants > 8) {
    throw new ManifestError(`${label}.queryVariants is outside 1...8`);
  }
  return configuration;
}

export function operationFingerprint(version, components) {
  const canonical = [version, ...components]
    .map(component => `${Buffer.byteLength(component, 'utf8')}:${component}`)
    .join('|');
  return sha256Hex(Buffer.from(canonical, 'utf8'));
}

export function semanticProfileFingerprint(profile) {
  return operationFingerprint('semantic-embedding-profile-v1', [
    profile.modelIdentifier,
    String(profile.modelRevision),
    String(profile.vectorDimension),
    profile.pipelineIdentifier,
    String(profile.pipelineRevision),
    String(profile.vectorSchemaVersion),
  ]);
}

export function validateProfile(value, label) {
  const profile = exactObject(value, PROFILE_KEYS, label);
  const modelIdentifier = boundedString(profile.modelIdentifier, `${label}.modelIdentifier`);
  if (!modelIdentifier.trim()) {
    throw new ManifestError(`${label}.modelIdentifier must not be blank`);
  }
  exactInt(profile.modelRevision, `${label}.modelRevision`);
  exactInt(profile.vectorDimension, `${label}.vectorDimension`, {minimum: 1});
  const pipelineIdentifier = boundedString(profile.pipelineIdentifier, `${label}.pipelineIdentifier`);
  if (!pipelineIdentifier.trim()) {
    throw new ManifestError(`${label}.pipelineIdentifier must not be blank`);
  }
  exactInt(profile.pipelineRevision, `${label}.pipelineRevision`, {minimum: 1});
  exactInt(profile.vectorSchemaVersion, `${label}.vectorSchemaVersion`, {minimum: 1});
  const fingerprint = boundedString(profile.fingerprint, `${label}.fingerprint`, {
    pattern: HEX_64,
    maximum: 64,
  });
  if (fingerprint !== semanticProfileFingerprint(profile)) {
    throw new ManifestError(`${label}.fingerprint is inconsistent`);
  }
  return profile;
}

export function validateAssets(value, label) {
  const assets = exactObject(value, ASSET_KEYS, label);
  if (assets.provider !== 'apple-natural-language') {
    throw new ManifestError(`${label}.provider is not canonical`);
  }
  if (assets.script !== 'latin') {
    throw new ManifestError(`${label}.script is not canonical`);
  }
  if (assets.availability !== 'installed' && assets.availability !== 'missing') {
    throw new ManifestError(`${label}.availability is invalid`);
  }
  if (assets.downloadPolicy !== 'never') {
    throw new ManifestError(`${label}.downloadPolicy must be never`);
  }
  if (exactBool(assets.usedByMeasuredVectors, `${label}.usedByMeasuredVectors`)) {
    throw new ManifestError(`${label} must disclose synthetic measured vectors`);
  }
  return assets;
}

export function validateFixture(value, label) {
  const fixture = exactObject(value, FIXTURE_KEYS, label);
  const expected = {
    version: 'semantic-scale-synthetic-v1',
    contentSource: 'synthetic-only',
    userLibraryAccess: 'none',
    vectorGenerator: 'lcg-normalized-float32-v1',
    transcriptGenerator: 'ordinal-placeholder-v1',
    ephemeralIdentityPolicy: 'excluded-from-comparison-v1',
  };
  if (!deepEqual(fixture, expected)) {
    throw new ManifestError(`${label} is not the canonical public fixture`);
  }
  return fixture;
}

export function validateStage(value, label, {expectedCount}) {
  const stage = exactObject(value, STAGE_KEYS, label);
  validateDistribution(stage.wallTime, `${label}.wallTime`, {expectedCount});
  validateDistribution(stage.processCPUTime, `${label}.processCPUTime`, {expectedCount});
  return stage;
}

export function validateCheckpoint(value, configuration, {label, manifestShape = false}) {
  const keys = manifestShape ? MANIFEST_CHECKPOINT_KEYS : CHECKPOINT_KEYS;
  const checkpoint = exactObject(value, keys, label);
  const totalSegments = exactInt(checkpoint.totalSegments, `${label}.totalSegments`, {minimum: 1});
  const expectedMeetings = Math.ceil(totalSegments / configuration.segmentsPerMeeting);
  const meetingCount = exactInt(checkpoint.meetingCount, `${label}.meetingCount`, {minimum: 1});
  if (meetingCount !== expectedMeetings) {
    throw new ManifestError(`${label}.meetingCount is inconsistent`);
  }
  finiteNumber(checkpoint.seedMilliseconds, `${label}.seedMilliseconds`);
  exactInt(checkpoint.databaseBytes, `${label}.databaseBytes`, {minimum: 1});
  const expectedRawBytes = totalSegments * configuration.embeddingDimension * 4;
  const rawEmbeddingBytes = exactInt(checkpoint.rawEmbeddingBytes, `${label}.rawEmbeddingBytes`, {minimum: 1});
  if (rawEmbeddingBytes !== expectedRawBytes) {
    throw new ManifestError(`${label}.rawEmbeddingBytes is inconsistent`);
  }
  const expectedResults = Math.min(totalSegments, configuration.resultLimit);
  const resultCount = exactInt(checkpoint.resultCount, `${label}.resultCount`, {minimum: 1});
  if (resultCount !== expectedResults) {
    throw new ManifestError(`${label}.resultCount is incomplete`);
  }
  if (manifestShape) {
    const expectedIndex = Math.floor(totalSegments / 2);
    const firstQueryIndex = exactInt(checkpoint.firstQueryIndex, `${label}.firstQueryIndex`);
    if (firstQueryIndex !== expectedIndex) {
      throw new ManifestError(`${label}.firstQueryIndex is inconsistent`);
    }
  }

  const stages = exactObject(checkpoint.stageTimings, STAGE_TIMINGS_KEYS, `${label}.stageTimings`);
  validateStage(stages.storeOpen, `${label}.stageTimings.storeOpen`, {expectedCount: 1});
  const seed = validateStage(stages.corpusSeed, `${label}.stageTimings.corpusSeed`, {expectedCount: 1});
  validateStage(stages.warmupQueries, `${label}.stageTimings.warmupQueries`, {
    expectedCount: configuration.warmupRuns,
  });
  const measured = validateStage(stages.measuredQueries, `${label}.stageTimings.measuredQueries`, {
    expectedCount: configuration.measurementRuns,
  });
  if (checkpoint.seedMilliseconds !== seed.wallTime.p50Milliseconds) {
    throw new ManifestError(`${label}.seedMilliseconds disagrees with corpusSeed`);
  }

  const wall = validateDistribution(checkpoint.wallTime, `${label}.wallTime`, {
    expectedCount: configuration.measurementRuns,
  });
  const cpu = validateDistribution(checkpoint.processCPUTime, `${label}.processCPUTime`, {
    expectedCount: configuration.measurementRuns,
  });
  if (!deepEqual(wall, measured.wallTime) || !deepEqual(cpu, measured.processCPUTime)) {
    throw new ManifestError(`${label} measured-query timing disagrees`);
  }
  for (const key of [
    'baselinePhysicalFootprint',
    'peakPhysicalFootprint',
    'incrementalPeakPhysicalFootprint',
    'endingPhysicalFootprint',
  ]) {
    validateDistribution(checkpoint[key], `${label}.${key}`, {
      expectedCount: configuration.measurementRuns,
      byteDistribution: true,
    });
  }
  return checkpoint;
}

export function validateReport(value, label) {
  const report = exactObject(value, REPORT_KEYS, label);
  const schemaVersion = exactInt(report.schemaVersion, `${label}.schemaVersion`, {minimum: 1});
  if (schemaVersion !== SCHEMA_VERSION) {
    throw new ManifestError(`${label}.schemaVersion is not ${SCHEMA_VERSION}`);
  }
  validateTimestamp(report.generatedAt, `${label}.generatedAt`);
  if (report.buildConfiguration !== 'release') {
    throw new ManifestError(`${label} did not come from a Release binary`);
  }
  validateHost(report.host, `${label}.host`);
  const configuration = validateConfiguration(report.configuration, `${label}.configuration`);
  const profile = validateProfile(report.semanticProfile, `${label}.semanticProfile`);
  if (profile.vectorDimension !== configuration.embeddingDimension) {
    throw new ManifestError(`${label} profile and configuration dimensions differ`);
  }
  validateAssets(report.semanticAssets, `${label}.semanticAssets`);
  validateFixture(report.fixture, `${label}.fixture`);
  const queryPack = exactObject(report.queryPack, REPORT_QUERY_PACK_KEYS, `${label}.queryPack`);
  if (queryPack.version !== 'semantic-present-vector-queries-v1') {
    throw new ManifestError(`${label}.queryPack.version is not canonical`);
  }
  if (queryPack.selectionPolicy !== 'midpoint-consecutive-wrap-v1') {
    throw new ManifestError(`${label}.queryPack.selectionPolicy is not canonical`);
  }
  const checkpoint = validateCheckpoint(report.checkpoint, configuration, {label: `${label}.checkpoint`});
  if (queryPack.firstQueryIndex !== Math.floor(checkpoint.totalSegments / 2)) {
    throw new ManifestError(`${label}.queryPack.firstQueryIndex is inconsistent`);
  }
  return report;
}

function runCommand(args, label, {cwd}) {
  const result = spawnSync(args[0], args.slice(1), {
    cwd,
    timeout: 10_000,
    maxBuffer: 64 * 1024 * 1024,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  if (result.error || result.status !== 0) {
    throw new ManifestError(`cannot inspect ${label}`);
  }
  return result.stdout ?? Buffer.alloc(0);
}

function splitLines(text) {
  if (text.length === 0) {
    return [];
  }
  const normalized = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const trimmed = normalized.endsWith('\n') ? normalized.slice(0, -1) : normalized;
  return trimmed.split('\n');
}

function oneLine(args, label, {cwd}) {
  const output = runCommand(args, label, {cwd});
  let text;
  try {
    text = new TextDecoder('utf-8', {fatal: true}).decode(output);
  } catch {
    throw new ManifestError(`${label} is not UTF-8`);
  }
  const lines = splitLines(text);
  if (lines.length !== 1 || !lines[0].trim()) {
    throw new ManifestError(`${label} is not one non-empty line`);
  }
  return lines[0].trim();
}

function sha256File(filePath) {
  const digest = createHash('sha256');
  const buffer = Buffer.allocUnsafe(1024 * 1024);
  let fd = null;
  try {
    fd = openSync(filePath, 'r');
    while (true) {
      const bytesRead = readSync(fd, buffer, 0, buffer.length, null);
      if (bytesRead === 0) {
        break;
      }
      digest.update(buffer.subarray(0, bytesRead));
    }
  } catch {
    throw new ManifestError('cannot read Release benchmark binary');
  } finally {
    if (fd !== null) {
      closeSync(fd);
    }
  }
  return digest.digest('hex');
}

function uint64BE(value) {
  const buffer = Buffer.allocUnsafe(8);
  buffer.writeBigUInt64BE(BigInt(value));
  return buffer;
}

function updateDigestRecord(digest, labelBytes, payloadBytes) {
  digest.update(uint64BE(labelBytes.length));
  digest.update(labelBytes);
  digest.update(uint64BE(payloadBytes.length));
  digest.update(payloadBytes);
}

function splitBufferNull(buffer) {
  const parts = [];
  let start = 0;
  for (let index = 0; index < buffer.length; index += 1) {
    if (buffer[index] === 0) {
      parts.push(buffer.subarray(start, index));
      start = index + 1;
    }
  }
  parts.push(buffer.subarray(start));
  return parts;
}

function containsParentSegment(relative) {
  let start = 0;
  for (let index = 0; index <= relative.length; index += 1) {
    if (index === relative.length || relative[index] === 0x2f) {
      if (index - start === 2 && relative[start] === 0x2e && relative[start + 1] === 0x2e) {
        return true;
      }
      start = index + 1;
    }
  }
  return false;
}

function updateUntrackedFileDigest(digest, root, relative) {
  if (relative.length === 0 || relative[0] === 0x2f || containsParentSegment(relative)) {
    throw new ManifestError('worktree contains an invalid untracked path');
  }
  const rootBytes = Buffer.from(root, 'utf8');
  const sep = rootBytes[rootBytes.length - 1] === 0x2f ? Buffer.alloc(0) : Buffer.from('/');
  const pathBytes = Buffer.concat([rootBytes, sep, relative]);

  let metadata;
  try {
    metadata = lstatSync(pathBytes, {bigint: true});
  } catch {
    throw new ManifestError('cannot inspect untracked worktree content');
  }

  const mode = Number(metadata.mode);
  updateDigestRecord(digest, Buffer.from('untracked-path'), relative);
  updateDigestRecord(digest, Buffer.from('untracked-mode'), Buffer.from(mode.toString(8), 'ascii'));
  if (metadata.isSymbolicLink()) {
    let target;
    try {
      target = readlinkSync(pathBytes, {encoding: 'buffer'});
    } catch {
      throw new ManifestError('cannot inspect untracked symlink');
    }
    updateDigestRecord(digest, Buffer.from('untracked-symlink'), target);
    return;
  }
  if (!metadata.isFile()) {
    throw new ManifestError('worktree contains an unsupported untracked file type');
  }

  updateDigestRecord(digest, Buffer.from('untracked-size'), Buffer.from(metadata.size.toString(), 'ascii'));
  const contentDigest = createHash('sha256');
  const chunk = Buffer.allocUnsafe(1024 * 1024);
  let fd = null;
  let finalMetadata;
  try {
    fd = openSync(pathBytes, 'r');
    while (true) {
      const bytesRead = readSync(fd, chunk, 0, chunk.length, null);
      if (bytesRead === 0) {
        break;
      }
      contentDigest.update(chunk.subarray(0, bytesRead));
    }
    finalMetadata = fstatSync(fd, {bigint: true});
  } catch {
    throw new ManifestError('cannot read untracked worktree content');
  } finally {
    if (fd !== null) {
      closeSync(fd);
    }
  }

  if (
    metadata.dev !== finalMetadata.dev
    || metadata.ino !== finalMetadata.ino
    || metadata.mode !== finalMetadata.mode
    || metadata.size !== finalMetadata.size
    || metadata.mtimeNs !== finalMetadata.mtimeNs
  ) {
    throw new ManifestError('untracked worktree content changed during inspection');
  }
  updateDigestRecord(digest, Buffer.from('untracked-content-sha256'), contentDigest.digest());
}

function collectWorktreeState(root) {
  const status = runCommand(
    ['/usr/bin/git', 'status', '--porcelain=v1', '-z', '--untracked-files=all'],
    'worktree state',
    {cwd: root},
  );
  if (status.length === 0) {
    return {status, digest: EMPTY_SHA256};
  }

  const tracked = runCommand(
    ['/usr/bin/git', 'diff', '--binary', '--full-index', '--no-ext-diff', 'HEAD', '--'],
    'tracked worktree content',
    {cwd: root},
  );
  const untracked = runCommand(
    ['/usr/bin/git', 'ls-files', '--others', '--exclude-standard', '-z'],
    'untracked worktree paths',
    {cwd: root},
  );
  const paths = splitBufferNull(untracked);
  if (paths.length === 0 || paths[paths.length - 1].length !== 0) {
    throw new ManifestError('untracked worktree paths are not NUL-terminated');
  }

  const digest = createHash('sha256');
  updateDigestRecord(digest, Buffer.from('git-status-v1'), status);
  updateDigestRecord(digest, Buffer.from('git-diff-head-v1'), tracked);
  for (let index = 0; index < paths.length - 1; index += 1) {
    updateUntrackedFileDigest(digest, root, paths[index]);
  }
  return {status, digest: digest.digest('hex')};
}

export function collectSource(rootPath) {
  const root = realpathSync(rootPath);
  const commit = oneLine(['/usr/bin/git', 'rev-parse', 'HEAD'], 'source commit', {cwd: root});
  boundedString(commit, 'source commit', {pattern: HEX_40, maximum: 40});
  const first = collectWorktreeState(root);
  const second = collectWorktreeState(root);
  if (!first.status.equals(second.status) || first.digest !== second.digest) {
    throw new ManifestError('worktree changed during source inspection');
  }
  const source = {
    commit,
    worktreeClean: first.status.length === 0,
    worktreeStateSHA256: first.digest,
  };
  validateSource(source, 'collected source');
  return source;
}

export function validateSource(value, label) {
  const source = exactObject(value, SOURCE_KEYS, label);
  boundedString(source.commit, `${label}.commit`, {pattern: HEX_40, maximum: 40});
  const clean = exactBool(source.worktreeClean, `${label}.worktreeClean`);
  const stateDigest = boundedString(source.worktreeStateSHA256, `${label}.worktreeStateSHA256`, {
    pattern: HEX_64,
    maximum: 64,
  });
  if (clean !== (stateDigest === EMPTY_SHA256)) {
    throw new ManifestError(`${label} clean state and digest are inconsistent`);
  }
  return source;
}

export function collectSnapshot(rootPath, binaryPath, buildWallMs, {expectedSource = null} = {}) {
  const root = realpathSync(rootPath);
  const binary = realpathSync(binaryPath);
  const source = collectSource(root);
  if (expectedSource !== null) {
    validateSource(expectedSource, 'expected source');
    if (!deepEqual(source, expectedSource)) {
      throw new ManifestError('source checkout changed during Release build');
    }
  }
  let binarySize;
  try {
    binarySize = statSync(binary).size;
  } catch {
    throw new ManifestError('cannot stat Release benchmark binary');
  }
  if (binarySize < 1) {
    throw new ManifestError('Release benchmark binary is empty');
  }

  const swiftOutput = runCommand(['/usr/bin/swift', '--version'], 'Swift toolchain', {cwd: root});
  let decodedSwift;
  try {
    decodedSwift = splitLines(new TextDecoder('utf-8', {fatal: true}).decode(swiftOutput));
  } catch {
    throw new ManifestError('Swift toolchain output is not UTF-8');
  }
  if (decodedSwift.length < 2 || !decodedSwift[0].startsWith('Apple Swift version ')) {
    throw new ManifestError('Swift toolchain identity is incomplete');
  }
  const targetLines = decodedSwift
    .filter(line => line.startsWith('Target:'))
    .map(line => line.slice('Target:'.length).trim());
  if (targetLines.length !== 1 || !targetLines[0]) {
    throw new ManifestError('Swift target identity is incomplete');
  }

  const xcodeOutput = runCommand(['/usr/bin/xcodebuild', '-version'], 'Xcode toolchain', {cwd: root});
  let decodedXcode;
  try {
    decodedXcode = splitLines(new TextDecoder('utf-8', {fatal: true}).decode(xcodeOutput));
  } catch {
    throw new ManifestError('Xcode toolchain output is not UTF-8');
  }
  if (decodedXcode.length !== 2 || !decodedXcode[1].startsWith('Build version ')) {
    throw new ManifestError('Xcode toolchain identity is incomplete');
  }

  const operatingSystemVersion = oneLine(
    ['/usr/bin/sw_vers', '-productVersion'],
    'operating system version',
    {cwd: root},
  );
  const operatingSystemBuild = oneLine(
    ['/usr/bin/sw_vers', '-buildVersion'],
    'operating system build',
    {cwd: root},
  );
  const architecture = oneLine(['/usr/bin/uname', '-m'], 'architecture', {cwd: root});
  const hardwareModel = oneLine(['/usr/sbin/sysctl', '-n', 'hw.model'], 'hardware model', {cwd: root});
  const ncpuRaw = oneLine(['/usr/sbin/sysctl', '-n', 'hw.ncpu'], 'processor count', {cwd: root});
  const memRaw = oneLine(['/usr/sbin/sysctl', '-n', 'hw.memsize'], 'physical memory', {cwd: root});
  if (!/^\d+$/.test(ncpuRaw) || !/^\d+$/.test(memRaw)) {
    throw new ManifestError('host numeric identity is invalid');
  }
  const processorCount = Number.parseInt(ncpuRaw, 10);
  const physicalMemory = Number.parseInt(memRaw, 10);

  const snapshot = {
    schemaVersion: 1,
    source,
    binary: {
      sha256: sha256File(binary),
      sizeBytes: binarySize,
    },
    toolchain: {
      swift: decodedSwift[0].slice('Apple Swift version '.length).trim(),
      target: targetLines[0],
      xcode: decodedXcode[0].trim(),
      xcodeBuild: decodedXcode[1].slice('Build version '.length).trim(),
    },
    host: {
      operatingSystem: `Version ${operatingSystemVersion} (Build ${operatingSystemBuild})`,
      operatingSystemBuild,
      architecture,
      hardwareModel,
      processorCount,
      physicalMemoryBytes: physicalMemory,
    },
    releaseBuild: {wallMilliseconds: buildWallMs},
  };
  validateSnapshot(snapshot, 'collected snapshot');
  return snapshot;
}

export function validateSnapshot(value, label) {
  const snapshot = exactObject(value, SNAPSHOT_KEYS, label);
  if (exactInt(snapshot.schemaVersion, `${label}.schemaVersion`, {minimum: 1}) !== 1) {
    throw new ManifestError(`${label}.schemaVersion is not 1`);
  }
  validateSource(snapshot.source, `${label}.source`);
  const binary = exactObject(snapshot.binary, BINARY_KEYS, `${label}.binary`);
  boundedString(binary.sha256, `${label}.binary.sha256`, {pattern: HEX_64, maximum: 64});
  exactInt(binary.sizeBytes, `${label}.binary.sizeBytes`, {minimum: 1});
  const toolchain = exactObject(snapshot.toolchain, TOOLCHAIN_KEYS, `${label}.toolchain`);
  for (const key of TOOLCHAIN_KEYS) {
    boundedString(toolchain[key], `${label}.toolchain.${key}`);
  }
  validateHost(snapshot.host, `${label}.host`, {snapshot: true});
  const build = exactObject(snapshot.releaseBuild, RELEASE_BUILD_KEYS, `${label}.releaseBuild`);
  finiteNumber(build.wallMilliseconds, `${label}.releaseBuild.wallMilliseconds`);
  return snapshot;
}

export function identityPayload(manifest) {
  return {
    source: manifest.source,
    binary: manifest.binary,
    toolchain: manifest.toolchain,
    host: manifest.host,
    buildConfiguration: manifest.buildConfiguration,
    configuration: manifest.configuration,
    semanticProfile: manifest.semanticProfile,
    semanticAssets: manifest.semanticAssets,
    fixture: manifest.fixture,
    queryPack: manifest.queryPack,
    stagePolicy: manifest.stagePolicy,
    scales: manifest.checkpoints.map(item => item.totalSegments),
  };
}

export function comparabilityFor(manifest) {
  const reasons = [];
  const scales = manifest.checkpoints.map(item => item.totalSegments);
  if (!deepEqual(scales, [...CANONICAL_SCALES])) {
    reasons.push('noncanonical-scales');
  }
  if (!deepEqual(manifest.configuration, CANONICAL_CONFIGURATION)) {
    reasons.push('noncanonical-configuration');
  }
  if (!manifest.source.worktreeClean) {
    reasons.push('dirty-worktree');
  }
  const hasNonCanonical = reasons.some(
    reason => reason === 'noncanonical-scales' || reason === 'noncanonical-configuration',
  );
  const measurementScope = hasNonCanonical ? 'custom' : 'canonical';
  const identity = sha256Hex(canonicalJson(identityPayload(manifest)));
  return {
    identitySHA256: identity,
    measurementScope,
    retentionEligible: measurementScope === 'canonical' && reasons.length === 0,
    reasons,
  };
}

export function assembleManifest(snapshot, reports, generatedAt) {
  validateSnapshot(snapshot, 'snapshot');
  if (!reports || reports.length === 0) {
    throw new ManifestError('semantic benchmark produced no checkpoints');
  }
  const validated = reports.map((report, index) => validateReport(report, `checkpoint report ${index}`));
  validated.sort((left, right) => left.checkpoint.totalSegments - right.checkpoint.totalSegments);
  const scales = validated.map(report => report.checkpoint.totalSegments);
  if (scales.length !== new Set(scales).size) {
    throw new ManifestError('semantic benchmark repeated a checkpoint scale');
  }

  const first = validated[0];
  const commonKeys = [
    'buildConfiguration',
    'host',
    'configuration',
    'semanticProfile',
    'semanticAssets',
    'fixture',
  ];
  for (let index = 1; index < validated.length; index += 1) {
    const report = validated[index];
    for (const key of commonKeys) {
      if (!deepEqual(report[key], first[key])) {
        throw new ManifestError(`checkpoint report ${index} changed ${key}`);
      }
    }
    for (const key of ['version', 'selectionPolicy']) {
      if (report.queryPack[key] !== first.queryPack[key]) {
        throw new ManifestError(`checkpoint report ${index} changed queryPack.${key}`);
      }
    }
  }

  const expectedHost = {
    operatingSystem: snapshot.host.operatingSystem,
    architecture: snapshot.host.architecture,
    processorCount: snapshot.host.processorCount,
    physicalMemoryBytes: snapshot.host.physicalMemoryBytes,
  };
  if (!deepEqual(first.host, expectedHost)) {
    throw new ManifestError('checkpoint host disagrees with wrapper snapshot');
  }

  const checkpoints = validated.map(report => ({
    ...report.checkpoint,
    firstQueryIndex: report.queryPack.firstQueryIndex,
  }));

  const manifest = {
    schemaVersion: SCHEMA_VERSION,
    kind: MANIFEST_KIND,
    generatedAt: validateTimestamp(generatedAt, 'generatedAt'),
    source: snapshot.source,
    binary: snapshot.binary,
    toolchain: snapshot.toolchain,
    host: snapshot.host,
    releaseBuild: snapshot.releaseBuild,
    buildConfiguration: first.buildConfiguration,
    configuration: first.configuration,
    semanticProfile: first.semanticProfile,
    semanticAssets: first.semanticAssets,
    fixture: first.fixture,
    queryPack: {
      version: first.queryPack.version,
      selectionPolicy: first.queryPack.selectionPolicy,
      queryVariants: first.configuration.queryVariants,
      resultLimit: first.configuration.resultLimit,
    },
    stagePolicy: {
      version: 'semantic-scale-stages-v1',
      wallClock: 'continuous-clock',
      processCPU: 'rusage-user-plus-system',
      percentile: 'nearest-rank-v1',
    },
    comparability: {},
    checkpoints,
  };
  manifest.comparability = comparabilityFor(manifest);
  validateManifest(manifest, 'assembled manifest');
  return manifest;
}

export function validateManifest(value, label) {
  const manifest = exactObject(value, MANIFEST_KEYS, label);
  const schemaVersion = exactInt(manifest.schemaVersion, `${label}.schemaVersion`, {minimum: 1});
  if (schemaVersion !== SCHEMA_VERSION || manifest.kind !== MANIFEST_KIND) {
    throw new ManifestError(`${label} is not a schema-${SCHEMA_VERSION} semantic manifest`);
  }
  validateTimestamp(manifest.generatedAt, `${label}.generatedAt`);
  const snapshot = {
    schemaVersion: 1,
    source: manifest.source,
    binary: manifest.binary,
    toolchain: manifest.toolchain,
    host: manifest.host,
    releaseBuild: manifest.releaseBuild,
  };
  validateSnapshot(snapshot, `${label}.identity`);
  if (manifest.buildConfiguration !== 'release') {
    throw new ManifestError(`${label}.buildConfiguration is not release`);
  }
  const configuration = validateConfiguration(manifest.configuration, `${label}.configuration`);
  const profile = validateProfile(manifest.semanticProfile, `${label}.semanticProfile`);
  if (profile.vectorDimension !== configuration.embeddingDimension) {
    throw new ManifestError(`${label} profile and configuration dimensions differ`);
  }
  validateAssets(manifest.semanticAssets, `${label}.semanticAssets`);
  validateFixture(manifest.fixture, `${label}.fixture`);
  const queryPack = exactObject(manifest.queryPack, MANIFEST_QUERY_PACK_KEYS, `${label}.queryPack`);
  if (!deepEqual(queryPack, {
    version: 'semantic-present-vector-queries-v1',
    selectionPolicy: 'midpoint-consecutive-wrap-v1',
    queryVariants: configuration.queryVariants,
    resultLimit: configuration.resultLimit,
  })) {
    throw new ManifestError(`${label}.queryPack is inconsistent`);
  }
  const stagePolicy = exactObject(manifest.stagePolicy, STAGE_POLICY_KEYS, `${label}.stagePolicy`);
  if (!deepEqual(stagePolicy, {
    version: 'semantic-scale-stages-v1',
    wallClock: 'continuous-clock',
    processCPU: 'rusage-user-plus-system',
    percentile: 'nearest-rank-v1',
  })) {
    throw new ManifestError(`${label}.stagePolicy is not canonical`);
  }
  const {checkpoints} = manifest;
  if (!Array.isArray(checkpoints) || checkpoints.length === 0) {
    throw new ManifestError(`${label}.checkpoints must be a non-empty array`);
  }
  let previous = 0;
  for (let index = 0; index < checkpoints.length; index += 1) {
    const validated = validateCheckpoint(checkpoints[index], configuration, {
      label: `${label}.checkpoints[${index}]`,
      manifestShape: true,
    });
    if (validated.totalSegments <= previous) {
      throw new ManifestError(`${label}.checkpoints are not strictly ordered`);
    }
    previous = validated.totalSegments;
  }
  const comparability = exactObject(manifest.comparability, COMPARABILITY_KEYS, `${label}.comparability`);
  const expected = comparabilityFor(manifest);
  if (!deepEqual(comparability, expected)) {
    throw new ManifestError(`${label}.comparability is not recomputable`);
  }
  return manifest;
}

export function legacyObservation(value, label) {
  if (!isPlainObject(value)) {
    throw new ManifestError(`${label} is neither a current nor legacy semantic report`);
  }
  const schemaVersion = exactInt(value.schemaVersion, `${label}.schemaVersion`, {minimum: 1});
  if (schemaVersion !== 1) {
    throw new ManifestError(`${label} is neither a current nor legacy semantic report`);
  }
  const {configuration, host, checkpoints} = value;
  if (!isPlainObject(configuration) || !isPlainObject(host)) {
    throw new ManifestError(`${label} legacy identity is malformed`);
  }
  if (!Array.isArray(checkpoints)) {
    throw new ManifestError(`${label} legacy checkpoints are malformed`);
  }
  const hundredThousand = checkpoints.filter(
    item => isPlainObject(item) && item.totalSegments === 100_000,
  );
  if (hundredThousand.length !== 1) {
    throw new ManifestError(`${label} has no unique 100k checkpoint`);
  }
  const checkpoint = hundredThousand[0];
  const wall = checkpoint.wallTime;
  const cpu = checkpoint.processCPUTime;
  if (!isPlainObject(wall) || !isPlainObject(cpu)) {
    throw new ManifestError(`${label} legacy timing is malformed`);
  }
  const wallP95 = finiteNumber(wall.p95Milliseconds, `${label}.wallP95`);
  const cpuP95 = finiteNumber(cpu.p95Milliseconds, `${label}.cpuP95`);
  const missing = [
    'source',
    'binary',
    'semanticProfile',
    'semanticAssets',
    'fixture',
    'queryPack',
    'stagePolicy',
    'checkpoints[].stageTimings',
  ];
  if (!Object.prototype.hasOwnProperty.call(configuration, 'queryVariants')) {
    missing.push('configuration.queryVariants');
  }
  if (!isPlainObject(value.toolchain)) {
    missing.push('toolchain');
  }
  return {
    schemaVersion: 1,
    totalSegments: 100_000,
    wallP95Milliseconds: wallP95,
    cpuP95Milliseconds: cpuP95,
    missingComparabilityFields: missing.sort(compareCodePoints),
  };
}

export function nearestRank(values, percentile) {
  const ordered = [...values].sort((left, right) => left - right);
  const index = Math.min(ordered.length - 1, Math.max(0, Math.ceil(ordered.length * percentile) - 1));
  return ordered[index];
}

function comparisonRow(manifest) {
  const checkpoint = manifest.checkpoints.find(item => item.totalSegments === 100_000)
    ?? manifest.checkpoints[manifest.checkpoints.length - 1];
  return {
    schemaVersion: manifest.schemaVersion,
    totalSegments: checkpoint.totalSegments,
    wallP95Milliseconds: checkpoint.wallTime.p95Milliseconds,
    cpuP95Milliseconds: checkpoint.processCPUTime.p95Milliseconds,
    missingComparabilityFields: [],
  };
}

export function compareDocuments(documents, generatedAt) {
  if (documents.length < 2) {
    throw new ManifestError('comparison requires at least two manifests');
  }
  const manifests = [];
  const observations = [];
  let legacy = false;
  for (let index = 0; index < documents.length; index += 1) {
    const document = documents[index];
    if (
      isPlainObject(document)
      && document.schemaVersion === SCHEMA_VERSION
      && document.kind === MANIFEST_KIND
    ) {
      const manifest = validateManifest(document, `comparison input ${index}`);
      manifests.push(manifest);
      observations.push(comparisonRow(manifest));
    } else {
      legacy = true;
      observations.push(legacyObservation(document, `comparison input ${index}`));
    }
  }

  let reasons = [];
  let outcome = 'not-comparable';
  let identity = null;
  let p95Summary = null;
  if (legacy) {
    reasons.push('legacy-schema-lacks-comparability-identity');
  } else if (manifests.length === documents.length) {
    const identities = new Set(manifests.map(item => item.comparability.identitySHA256));
    if (identities.size !== 1) {
      reasons.push('comparability-identity-mismatch');
    } else {
      [identity] = identities;
      reasons = [...new Set(manifests.flatMap(item => item.comparability.reasons))].sort(compareCodePoints);
      const scales = new Set(observations.map(item => item.totalSegments));
      if (scales.size !== 1) {
        outcome = 'not-comparable';
        reasons = [...new Set([...reasons, 'comparison-scale-mismatch'])].sort(compareCodePoints);
      } else {
        const retention = manifests.every(item => item.comparability.retentionEligible);
        outcome = retention ? 'comparable-retainable' : 'comparable-development';
        const walls = observations.map(item => item.wallP95Milliseconds);
        const cpus = observations.map(item => item.cpuP95Milliseconds);
        p95Summary = {
          sampleCount: observations.length,
          wallMilliseconds: {
            p50Observation: nearestRank(walls, 0.50),
            p95Observation: nearestRank(walls, 0.95),
            minimumObservation: Math.min(...walls),
            maximumObservation: Math.max(...walls),
          },
          processCPUMilliseconds: {
            p50Observation: nearestRank(cpus, 0.50),
            p95Observation: nearestRank(cpus, 0.95),
            minimumObservation: Math.min(...cpus),
            maximumObservation: Math.max(...cpus),
          },
        };
      }
    }
  }

  return {
    schemaVersion: 1,
    kind: COMPARISON_KIND,
    generatedAt: validateTimestamp(generatedAt, 'generatedAt'),
    outcome,
    identitySHA256: identity,
    reasons,
    observations,
    p95AcrossObservations: p95Summary,
    decisionAuthority: 'none',
  };
}

export function observationSummary(values) {
  if (values.length !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError(`control baseline requires exactly ${CONTROL_OBSERVATION_COUNT} observations`);
  }
  return {
    sampleCount: values.length,
    p50: nearestRank(values, 0.50),
    p95: nearestRank(values, 0.95),
    minimum: Math.min(...values),
    maximum: Math.max(...values),
  };
}

function positiveRatio(numerator, denominator, label) {
  if (denominator <= 0) {
    throw new ManifestError(`${label} cannot establish a positive timing ratio`);
  }
  return numerator / denominator;
}

function aggregateTiming(distributions, label) {
  if (distributions.length !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError(`${label} does not have three observations`);
  }
  const counts = new Set(distributions.map(distribution => distribution.sampleCount));
  if (counts.size !== 1) {
    throw new ManifestError(`${label} changed sample count`);
  }
  const observations = distributions.map(item => ({
    p50Milliseconds: item.p50Milliseconds,
    p95Milliseconds: item.p95Milliseconds,
    maximumMilliseconds: item.maximumMilliseconds,
  }));
  const medians = observations.map(item => item.p50Milliseconds);
  const p95Values = observations.map(item => item.p95Milliseconds);
  const maxima = observations.map(item => item.maximumMilliseconds);
  const within = medians.map((median, index) => positiveRatio(
    p95Values[index],
    median,
    `${label} within-observation`,
  ));
  const across = positiveRatio(Math.max(...p95Values), Math.min(...p95Values), `${label} across-observation`);
  return {
    sampleCountPerObservation: [...counts][0],
    observations,
    p50Milliseconds: observationSummary(medians),
    p95Milliseconds: observationSummary(p95Values),
    maximumMilliseconds: observationSummary(maxima),
    p95ToP50Ratio: observationSummary(within),
    acrossObservationP95MaximumToMinimumRatio: across,
  };
}

function aggregateBytes(distributions, label) {
  if (distributions.length !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError(`${label} does not have three observations`);
  }
  const counts = new Set(distributions.map(distribution => distribution.sampleCount));
  if (counts.size !== 1) {
    throw new ManifestError(`${label} changed sample count`);
  }
  const observations = distributions.map(item => ({
    p50Bytes: item.p50Bytes,
    p95Bytes: item.p95Bytes,
    maximumBytes: item.maximumBytes,
  }));
  return {
    sampleCountPerObservation: [...counts][0],
    observations,
    p50Bytes: observationSummary(observations.map(item => item.p50Bytes)),
    p95Bytes: observationSummary(observations.map(item => item.p95Bytes)),
    maximumBytes: observationSummary(observations.map(item => item.maximumBytes)),
  };
}

export function baselineScope(configuration) {
  const variants = configuration.queryVariants;
  const expected = {...CANONICAL_CONFIGURATION, queryVariants: variants};
  if (!deepEqual(configuration, expected) || (variants !== 1 && variants !== 3)) {
    throw new ManifestError('control baseline configuration is unsupported');
  }
  return variants === 1 ? 'canonical-current-control' : 'three-variant-diagnostic';
}

function aggregateControlCheckpoint(checkpoints, scope) {
  const first = checkpoints[0];
  const scalarKeys = [
    'totalSegments',
    'meetingCount',
    'rawEmbeddingBytes',
    'resultCount',
    'firstQueryIndex',
  ];
  for (const key of scalarKeys) {
    if (new Set(checkpoints.map(item => item[key])).size !== 1) {
      throw new ManifestError(`control checkpoint changed ${key}`);
    }
  }

  const stages = {};
  for (const stageName of [...STAGE_TIMINGS_KEYS].sort(compareCodePoints)) {
    stages[stageName] = {
      wallTime: aggregateTiming(
        checkpoints.map(item => item.stageTimings[stageName].wallTime),
        `${first.totalSegments} ${stageName} wall`,
      ),
      processCPUTime: aggregateTiming(
        checkpoints.map(item => item.stageTimings[stageName].processCPUTime),
        `${first.totalSegments} ${stageName} CPU`,
      ),
    };
  }

  const measured = stages.measuredQueries;
  const wall = measured.wallTime;
  const cpu = measured.processCPUTime;
  const stability = {
    state: 'stable',
    maximumAllowedRatio: MAXIMUM_TIMING_RATIO,
    wallMaximumWithinObservationRatio: wall.p95ToP50Ratio.maximum,
    cpuMaximumWithinObservationRatio: cpu.p95ToP50Ratio.maximum,
    wallAcrossObservationRatio: wall.acrossObservationP95MaximumToMinimumRatio,
    cpuAcrossObservationRatio: cpu.acrossObservationP95MaximumToMinimumRatio,
  };
  const ratios = Object.entries(stability)
    .filter(([key]) => key.endsWith('Ratio'))
    .map(([, value]) => value);
  if (ratios.some(value => value > MAXIMUM_TIMING_RATIO)) {
    throw new ManifestError(`measured-query timing is unstable at ${first.totalSegments} segments`);
  }

  const applicable = first.totalSegments === 100_000;
  const wallP95 = applicable ? wall.p95Milliseconds.p95 : null;
  const cpuP95 = applicable ? cpu.p95Milliseconds.p95 : null;
  const underBudget = Boolean(
    applicable
    && wallP95 <= HUNDRED_THOUSAND_BUDGET_MILLISECONDS
    && cpuP95 <= HUNDRED_THOUSAND_BUDGET_MILLISECONDS,
  );
  let budgetStatus;
  if (!applicable) {
    budgetStatus = 'not-applicable';
  } else if (scope === 'canonical-current-control') {
    budgetStatus = underBudget ? 'pass' : 'fail';
  } else {
    budgetStatus = underBudget ? 'diagnostic-under-target' : 'diagnostic-over-target';
  }

  const footprint = {};
  for (const key of [
    'baselinePhysicalFootprint',
    'peakPhysicalFootprint',
    'incrementalPeakPhysicalFootprint',
    'endingPhysicalFootprint',
  ]) {
    footprint[key] = aggregateBytes(
      checkpoints.map(item => item[key]),
      `${first.totalSegments} ${key}`,
    );
  }

  const result = {};
  for (const key of scalarKeys) {
    result[key] = first[key];
  }
  result.databaseBytes = observationSummary(checkpoints.map(item => item.databaseBytes));
  result.stageTimings = stages;
  result.footprint = footprint;
  result.measuredQueryStability = stability;
  result.budget = {
    maximumMilliseconds: applicable ? HUNDRED_THOUSAND_BUDGET_MILLISECONDS : null,
    wallP95Milliseconds: wallP95,
    cpuP95Milliseconds: cpuP95,
    status: budgetStatus,
  };
  return result;
}

export function controlReceiptSha256(value) {
  const payload = {};
  for (const [key, item] of Object.entries(value)) {
    if (key !== 'receiptSHA256') {
      payload[key] = item;
    }
  }
  return sha256Hex(canonicalJson(payload));
}

export function buildControlBaseline(documents, generatedAt) {
  if (documents.length !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError(`control baseline requires exactly ${CONTROL_OBSERVATION_COUNT} manifests`);
  }
  const manifests = documents.map((document, index) => validateManifest(document, `control input ${index}`));
  manifests.sort((left, right) => compareCodePoints(left.generatedAt, right.generatedAt));
  if (new Set(manifests.map(item => item.generatedAt)).size !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError('control baseline requires unique observation timestamps');
  }
  const digests = manifests.map(item => sha256Hex(canonicalJson(item)));
  if (new Set(digests).size !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError('control baseline contains a copied observation');
  }
  const measurementDigests = manifests.map(item => sha256Hex(canonicalJson(item.checkpoints)));
  if (new Set(measurementDigests).size !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError('control baseline requires distinct measurement payloads');
  }
  const identities = new Set(manifests.map(item => item.comparability.identitySHA256));
  if (identities.size !== 1) {
    throw new ManifestError('control baseline comparability identity changed');
  }
  if (manifests.some(item => !item.source.worktreeClean)) {
    throw new ManifestError('control baseline requires clean source observations');
  }

  const first = manifests[0];
  const scope = baselineScope(first.configuration);
  const scales = first.checkpoints.map(item => item.totalSegments);
  if (!deepEqual(scales, [...CANONICAL_SCALES])) {
    throw new ManifestError('control baseline requires canonical scales');
  }
  const expectedReasons = scope === 'canonical-current-control' ? [] : ['noncanonical-configuration'];
  const expectedScope = scope === 'canonical-current-control' ? 'canonical' : 'custom';
  const expectedEligible = scope === 'canonical-current-control';
  for (const item of manifests) {
    if (!deepEqual(item.configuration, first.configuration)) {
      throw new ManifestError('control baseline configuration changed');
    }
    if (!deepEqual(item.comparability.reasons, expectedReasons)) {
      throw new ManifestError('control baseline comparability scope is inconsistent');
    }
    if (
      item.comparability.measurementScope !== expectedScope
      || item.comparability.retentionEligible !== expectedEligible
    ) {
      throw new ManifestError('control baseline retention state is inconsistent');
    }
  }

  const checkpoints = [];
  for (let index = 0; index < CANONICAL_SCALES.length; index += 1) {
    const scale = CANONICAL_SCALES[index];
    const selected = manifests.map(item => item.checkpoints[index]);
    if (selected.some(item => item.totalSegments !== scale)) {
      throw new ManifestError('control baseline scale order changed');
    }
    checkpoints.push(aggregateControlCheckpoint(selected, scope));
  }

  const budgetStatus = checkpoints[checkpoints.length - 1].budget.status;
  let outcome;
  let reasons;
  let budgetAuthority;
  if (scope === 'canonical-current-control') {
    outcome = budgetStatus === 'pass' ? 'current-control-budget-pass' : 'current-control-budget-fail';
    reasons = budgetStatus === 'pass' ? [] : ['hundred-thousand-budget-miss'];
    budgetAuthority = 'one-host-current-control';
  } else {
    outcome = 'stable-three-variant-diagnostic';
    reasons = ['three-query-variant-diagnostic-only'];
    budgetAuthority = 'none';
  }

  const [identitySha] = identities;
  const baseline = {
    schemaVersion: 1,
    kind: CONTROL_BASELINE_KIND,
    generatedAt: validateTimestamp(generatedAt, 'generatedAt'),
    identity: {
      sha256: identitySha,
      payload: identityPayload(first),
    },
    collection: {
      observationCount: CONTROL_OBSERVATION_COUNT,
      observationSHA256: digests,
      measurementSHA256: measurementDigests,
      startedAt: manifests[0].generatedAt,
      finishedAt: manifests[manifests.length - 1].generatedAt,
    },
    scope,
    policy: {
      version: 'semantic-measured-query-stability-v1',
      requiredObservations: CONTROL_OBSERVATION_COUNT,
      maximumTimingRatio: MAXIMUM_TIMING_RATIO,
      evaluatedStage: 'measuredQueries',
      diagnosticStages: ['storeOpen', 'corpusSeed', 'warmupQueries'],
      budgetSegments: 100_000,
      budgetMaximumMilliseconds: HUNDRED_THOUSAND_BUDGET_MILLISECONDS,
    },
    authority: {
      currentControlBudget: budgetAuthority,
      crossHost: 'none',
      retrievalQuality: 'none',
      answerQuality: 'none',
      engineSelection: 'none',
    },
    checkpoints,
    outcome,
    reasons,
  };
  baseline.receiptSHA256 = controlReceiptSha256(baseline);
  validateControlBaseline(baseline, 'built control baseline');
  return baseline;
}

function validateObservationSummary(value, label, {integer = false} = {}) {
  const summary = exactObject(value, OBSERVATION_SUMMARY_KEYS, label);
  if (exactInt(summary.sampleCount, `${label}.sampleCount`, {minimum: 1}) !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError(`${label}.sampleCount is not three`);
  }
  const parse = integer ? exactInt : finiteNumber;
  const parsed = ['minimum', 'p50', 'p95', 'maximum'].map(key => parse(summary[key], `${label}.${key}`));
  if (!(parsed[0] <= parsed[1] && parsed[1] <= parsed[2] && parsed[2] <= parsed[3])) {
    throw new ManifestError(`${label} is not monotonic`);
  }
  if (summary.p95 !== summary.maximum) {
    throw new ManifestError(`${label}.p95 is not the nearest-rank maximum`);
  }
  return summary;
}

function validateTimingAggregate(value, label) {
  const aggregate = exactObject(value, TIMING_AGGREGATE_KEYS, label);
  exactInt(aggregate.sampleCountPerObservation, `${label}.sampleCountPerObservation`, {minimum: 1});
  const {observations} = aggregate;
  if (!Array.isArray(observations) || observations.length !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError(`${label}.observations are incomplete`);
  }
  const medians = [];
  const p95Values = [];
  const maxima = [];
  const ratios = [];
  const observationKeys = new Set(['p50Milliseconds', 'p95Milliseconds', 'maximumMilliseconds']);
  for (let index = 0; index < observations.length; index += 1) {
    const observation = exactObject(observations[index], observationKeys, `${label}.observations[${index}]`);
    const median = finiteNumber(observation.p50Milliseconds, `${label}.observations[${index}].p50Milliseconds`);
    const p95 = finiteNumber(observation.p95Milliseconds, `${label}.observations[${index}].p95Milliseconds`);
    const maximum = finiteNumber(observation.maximumMilliseconds, `${label}.observations[${index}].maximumMilliseconds`);
    if (!(median <= p95 && p95 <= maximum)) {
      throw new ManifestError(`${label}.observations[${index}] is not monotonic`);
    }
    medians.push(median);
    p95Values.push(p95);
    maxima.push(maximum);
    ratios.push(positiveRatio(p95, median, `${label}.observations[${index}]`));
  }
  const expectedSummaries = {
    p50Milliseconds: observationSummary(medians),
    p95Milliseconds: observationSummary(p95Values),
    maximumMilliseconds: observationSummary(maxima),
    p95ToP50Ratio: observationSummary(ratios),
  };
  for (const [key, expected] of Object.entries(expectedSummaries)) {
    validateObservationSummary(aggregate[key], `${label}.${key}`);
    if (!deepEqual(aggregate[key], expected)) {
      throw new ManifestError(`${label}.${key} is not recomputable`);
    }
  }
  const expectedAcross = positiveRatio(Math.max(...p95Values), Math.min(...p95Values), `${label} aggregate`);
  if (aggregate.acrossObservationP95MaximumToMinimumRatio !== expectedAcross) {
    throw new ManifestError(`${label} across-observation ratio is inconsistent`);
  }
  return aggregate;
}

function validateByteAggregate(value, label) {
  const aggregate = exactObject(value, BYTE_AGGREGATE_KEYS, label);
  exactInt(aggregate.sampleCountPerObservation, `${label}.sampleCountPerObservation`, {minimum: 1});
  const {observations} = aggregate;
  if (!Array.isArray(observations) || observations.length !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError(`${label}.observations are incomplete`);
  }
  const values = {p50Bytes: [], p95Bytes: [], maximumBytes: []};
  const keys = ['p50Bytes', 'p95Bytes', 'maximumBytes'];
  const keySet = new Set(keys);
  for (let index = 0; index < observations.length; index += 1) {
    const observation = exactObject(observations[index], keySet, `${label}.observations[${index}]`);
    const parsed = keys.map(key => exactInt(observation[key], `${label}.observations[${index}].${key}`));
    if (!(parsed[0] <= parsed[1] && parsed[1] <= parsed[2])) {
      throw new ManifestError(`${label}.observations[${index}] is not monotonic`);
    }
    for (let k = 0; k < keys.length; k += 1) {
      values[keys[k]].push(parsed[k]);
    }
  }
  for (const [key, items] of Object.entries(values)) {
    const expected = observationSummary(items);
    validateObservationSummary(aggregate[key], `${label}.${key}`, {integer: true});
    if (!deepEqual(aggregate[key], expected)) {
      throw new ManifestError(`${label}.${key} is not recomputable`);
    }
  }
  return aggregate;
}

export function validateControlBaseline(value, label) {
  const baseline = exactObject(value, CONTROL_BASELINE_KEYS, label);
  if (exactInt(baseline.schemaVersion, `${label}.schemaVersion`, {minimum: 1}) !== 1) {
    throw new ManifestError(`${label}.schemaVersion is not one`);
  }
  if (baseline.kind !== CONTROL_BASELINE_KIND) {
    throw new ManifestError(`${label}.kind is invalid`);
  }
  const generated = validateTimestamp(baseline.generatedAt, `${label}.generatedAt`);
  boundedString(baseline.receiptSHA256, `${label}.receiptSHA256`, {pattern: HEX_64, maximum: 64});
  const identity = exactObject(baseline.identity, new Set(['sha256', 'payload']), `${label}.identity`);
  boundedString(identity.sha256, `${label}.identity.sha256`, {pattern: HEX_64, maximum: 64});
  const payload = exactObject(
    identity.payload,
    new Set([
      'source',
      'binary',
      'toolchain',
      'host',
      'buildConfiguration',
      'configuration',
      'semanticProfile',
      'semanticAssets',
      'fixture',
      'queryPack',
      'stagePolicy',
      'scales',
    ]),
    `${label}.identity.payload`,
  );
  validateSource(payload.source, `${label}.identity.payload.source`);
  if (!payload.source.worktreeClean) {
    throw new ManifestError(`${label} source is not clean`);
  }
  const binary = exactObject(payload.binary, BINARY_KEYS, `${label}.identity.payload.binary`);
  boundedString(binary.sha256, `${label}.identity.payload.binary.sha256`, {pattern: HEX_64, maximum: 64});
  exactInt(binary.sizeBytes, `${label}.identity.payload.binary.sizeBytes`, {minimum: 1});
  const toolchain = exactObject(payload.toolchain, TOOLCHAIN_KEYS, `${label}.identity.payload.toolchain`);
  for (const key of TOOLCHAIN_KEYS) {
    boundedString(toolchain[key], `${label}.identity.payload.toolchain.${key}`);
  }
  validateHost(payload.host, `${label}.identity.payload.host`, {snapshot: true});
  if (payload.buildConfiguration !== 'release') {
    throw new ManifestError(`${label}.identity.payload is not Release`);
  }
  const configuration = validateConfiguration(payload.configuration, `${label}.identity.payload.configuration`);
  const profile = validateProfile(payload.semanticProfile, `${label}.identity.payload.semanticProfile`);
  if (profile.vectorDimension !== configuration.embeddingDimension) {
    throw new ManifestError(`${label}.identity.payload dimensions differ`);
  }
  validateAssets(payload.semanticAssets, `${label}.identity.payload.semanticAssets`);
  validateFixture(payload.fixture, `${label}.identity.payload.fixture`);
  const queryPack = exactObject(
    payload.queryPack,
    MANIFEST_QUERY_PACK_KEYS,
    `${label}.identity.payload.queryPack`,
  );
  if (!deepEqual(queryPack, {
    version: 'semantic-present-vector-queries-v1',
    selectionPolicy: 'midpoint-consecutive-wrap-v1',
    queryVariants: configuration.queryVariants,
    resultLimit: configuration.resultLimit,
  })) {
    throw new ManifestError(`${label}.identity.payload.queryPack is inconsistent`);
  }
  const stagePolicy = exactObject(
    payload.stagePolicy,
    STAGE_POLICY_KEYS,
    `${label}.identity.payload.stagePolicy`,
  );
  if (!deepEqual(stagePolicy, {
    version: 'semantic-scale-stages-v1',
    wallClock: 'continuous-clock',
    processCPU: 'rusage-user-plus-system',
    percentile: 'nearest-rank-v1',
  })) {
    throw new ManifestError(`${label}.identity.payload.stagePolicy is inconsistent`);
  }
  const scope = baselineScope(payload.configuration);
  if (baseline.scope !== scope) {
    throw new ManifestError(`${label}.scope is inconsistent`);
  }
  if (!deepEqual(payload.scales, [...CANONICAL_SCALES])) {
    throw new ManifestError(`${label} scales are not canonical`);
  }
  if (identity.sha256 !== sha256Hex(canonicalJson(payload))) {
    throw new ManifestError(`${label}.identity.sha256 is not recomputable`);
  }

  const collection = exactObject(
    baseline.collection,
    new Set([
      'observationCount',
      'observationSHA256',
      'measurementSHA256',
      'startedAt',
      'finishedAt',
    ]),
    `${label}.collection`,
  );
  if (exactInt(collection.observationCount, `${label}.collection.observationCount`, {minimum: 1}) !== CONTROL_OBSERVATION_COUNT) {
    throw new ManifestError(`${label}.collection count is not three`);
  }
  for (const digestKey of ['observationSHA256', 'measurementSHA256']) {
    const digests = collection[digestKey];
    if (!Array.isArray(digests) || digests.length !== CONTROL_OBSERVATION_COUNT) {
      throw new ManifestError(`${label}.collection.${digestKey} is incomplete`);
    }
    for (let index = 0; index < digests.length; index += 1) {
      boundedString(digests[index], `${label}.collection.${digestKey}[${index}]`, {
        pattern: HEX_64,
        maximum: 64,
      });
    }
    if (new Set(digests).size !== CONTROL_OBSERVATION_COUNT) {
      throw new ManifestError(`${label}.collection.${digestKey} is not unique`);
    }
  }
  const startedAt = parseUtcTimestampNanos(collection.startedAt, `${label}.collection.startedAt`);
  const finishedAt = parseUtcTimestampNanos(collection.finishedAt, `${label}.collection.finishedAt`);
  const generatedAt = parseUtcTimestampNanos(generated, `${label}.generatedAt`);
  if (startedAt >= finishedAt) {
    throw new ManifestError(`${label}.collection timestamps are not ordered`);
  }
  if (generatedAt < finishedAt) {
    throw new ManifestError(`${label}.generatedAt predates collection completion`);
  }

  const expectedPolicy = {
    version: 'semantic-measured-query-stability-v1',
    requiredObservations: CONTROL_OBSERVATION_COUNT,
    maximumTimingRatio: MAXIMUM_TIMING_RATIO,
    evaluatedStage: 'measuredQueries',
    diagnosticStages: ['storeOpen', 'corpusSeed', 'warmupQueries'],
    budgetSegments: 100_000,
    budgetMaximumMilliseconds: HUNDRED_THOUSAND_BUDGET_MILLISECONDS,
  };
  if (!deepEqual(baseline.policy, expectedPolicy)) {
    throw new ManifestError(`${label}.policy is not canonical`);
  }
  const expectedBudgetAuthority = scope === 'canonical-current-control' ? 'one-host-current-control' : 'none';
  const expectedAuthority = {
    currentControlBudget: expectedBudgetAuthority,
    crossHost: 'none',
    retrievalQuality: 'none',
    answerQuality: 'none',
    engineSelection: 'none',
  };
  if (!deepEqual(baseline.authority, expectedAuthority)) {
    throw new ManifestError(`${label}.authority is inconsistent`);
  }

  const {checkpoints} = baseline;
  if (!Array.isArray(checkpoints) || checkpoints.length !== CANONICAL_SCALES.length) {
    throw new ManifestError(`${label}.checkpoints are incomplete`);
  }
  for (let index = 0; index < CANONICAL_SCALES.length; index += 1) {
    const scale = CANONICAL_SCALES[index];
    const itemLabel = `${label}.checkpoints[${index}]`;
    const item = exactObject(checkpoints[index], CONTROL_CHECKPOINT_KEYS, itemLabel);
    if (exactInt(item.totalSegments, `${itemLabel}.totalSegments`, {minimum: 1}) !== scale) {
      throw new ManifestError(`${itemLabel}.totalSegments is inconsistent`);
    }
    const expectedScalars = {
      meetingCount: Math.ceil(scale / configuration.segmentsPerMeeting),
      rawEmbeddingBytes: scale * configuration.embeddingDimension * 4,
      resultCount: Math.min(scale, configuration.resultLimit),
      firstQueryIndex: Math.floor(scale / 2),
    };
    for (const [key, expected] of Object.entries(expectedScalars)) {
      if (exactInt(item[key], `${itemLabel}.${key}`, {minimum: 0}) !== expected) {
        throw new ManifestError(`${itemLabel}.${key} is inconsistent`);
      }
    }
    validateObservationSummary(item.databaseBytes, `${itemLabel}.databaseBytes`, {integer: true});
    const stages = exactObject(item.stageTimings, STAGE_TIMINGS_KEYS, `${itemLabel}.stageTimings`);
    const stageCounts = {
      storeOpen: 1,
      corpusSeed: 1,
      warmupQueries: configuration.warmupRuns,
      measuredQueries: configuration.measurementRuns,
    };
    for (const stageName of STAGE_TIMINGS_KEYS) {
      const stage = exactObject(stages[stageName], STAGE_KEYS, `${itemLabel}.${stageName}`);
      for (const clock of ['wallTime', 'processCPUTime']) {
        const aggregate = validateTimingAggregate(stage[clock], `${itemLabel}.${stageName}.${clock}`);
        if (aggregate.sampleCountPerObservation !== stageCounts[stageName]) {
          throw new ManifestError(`${itemLabel}.${stageName}.${clock} sample count changed`);
        }
      }
    }
    const measured = stages.measuredQueries;
    const stability = exactObject(
      item.measuredQueryStability,
      new Set([
        'state',
        'maximumAllowedRatio',
        'wallMaximumWithinObservationRatio',
        'cpuMaximumWithinObservationRatio',
        'wallAcrossObservationRatio',
        'cpuAcrossObservationRatio',
      ]),
      `${itemLabel}.measuredQueryStability`,
    );
    if (stability.state !== 'stable' || stability.maximumAllowedRatio !== MAXIMUM_TIMING_RATIO) {
      throw new ManifestError(`${itemLabel} is not stably measured`);
    }
    const expectedRatios = {
      wallMaximumWithinObservationRatio: measured.wallTime.p95ToP50Ratio.maximum,
      cpuMaximumWithinObservationRatio: measured.processCPUTime.p95ToP50Ratio.maximum,
      wallAcrossObservationRatio: measured.wallTime.acrossObservationP95MaximumToMinimumRatio,
      cpuAcrossObservationRatio: measured.processCPUTime.acrossObservationP95MaximumToMinimumRatio,
    };
    for (const [key, expected] of Object.entries(expectedRatios)) {
      if (stability[key] !== expected || expected > MAXIMUM_TIMING_RATIO) {
        throw new ManifestError(`${itemLabel}.${key} is inconsistent`);
      }
    }
    const footprint = exactObject(
      item.footprint,
      new Set([
        'baselinePhysicalFootprint',
        'peakPhysicalFootprint',
        'incrementalPeakPhysicalFootprint',
        'endingPhysicalFootprint',
      ]),
      `${itemLabel}.footprint`,
    );
    for (const [key, aggregate] of Object.entries(footprint)) {
      const byteSummary = validateByteAggregate(aggregate, `${itemLabel}.${key}`);
      if (exactInt(byteSummary.sampleCountPerObservation, `${itemLabel}.${key}.sampleCount`, {minimum: 1}) !== configuration.measurementRuns) {
        throw new ManifestError(`${itemLabel}.${key} sample count changed`);
      }
    }
    const budget = exactObject(
      item.budget,
      new Set(['maximumMilliseconds', 'wallP95Milliseconds', 'cpuP95Milliseconds', 'status']),
      `${itemLabel}.budget`,
    );
    if (scale !== 100_000) {
      if (!deepEqual(budget, {
        maximumMilliseconds: null,
        wallP95Milliseconds: null,
        cpuP95Milliseconds: null,
        status: 'not-applicable',
      })) {
        throw new ManifestError(`${itemLabel}.budget must be not-applicable`);
      }
    } else {
      const wallP95 = measured.wallTime.p95Milliseconds.p95;
      const cpuP95 = measured.processCPUTime.p95Milliseconds.p95;
      const under = wallP95 <= HUNDRED_THOUSAND_BUDGET_MILLISECONDS
        && cpuP95 <= HUNDRED_THOUSAND_BUDGET_MILLISECONDS;
      const expectedStatus = scope === 'canonical-current-control'
        ? (under ? 'pass' : 'fail')
        : (under ? 'diagnostic-under-target' : 'diagnostic-over-target');
      if (!deepEqual(budget, {
        maximumMilliseconds: HUNDRED_THOUSAND_BUDGET_MILLISECONDS,
        wallP95Milliseconds: wallP95,
        cpuP95Milliseconds: cpuP95,
        status: expectedStatus,
      })) {
        throw new ManifestError(`${itemLabel}.budget is inconsistent`);
      }
    }
  }

  const lastStatus = checkpoints[checkpoints.length - 1].budget.status;
  let expectedOutcome;
  let expectedReasons;
  if (scope === 'canonical-current-control') {
    expectedOutcome = lastStatus === 'pass' ? 'current-control-budget-pass' : 'current-control-budget-fail';
    expectedReasons = lastStatus === 'pass' ? [] : ['hundred-thousand-budget-miss'];
  } else {
    expectedOutcome = 'stable-three-variant-diagnostic';
    expectedReasons = ['three-query-variant-diagnostic-only'];
  }
  if (baseline.outcome !== expectedOutcome || !deepEqual(baseline.reasons, expectedReasons)) {
    throw new ManifestError(`${label}.outcome is inconsistent`);
  }
  if (baseline.receiptSHA256 !== controlReceiptSha256(baseline)) {
    throw new ManifestError(`${label}.receiptSHA256 is not recomputable`);
  }
  return baseline;
}

export function crossHostPolicy() {
  return {
    version: 'semantic-cross-host-current-control-v1',
    requiredProfiles: CROSS_HOST_PROFILE_SPECS.map(profile => ({...profile})),
    requiredOperatingSystems: CROSS_HOST_OPERATING_SYSTEMS.map(os => ({...os})),
    requiredReceiptCount: CROSS_HOST_PROFILE_SPECS.length,
    acceptedReceiptKind: CONTROL_BASELINE_KIND,
    acceptedReceiptScope: 'canonical-current-control',
    budgetSegments: 100_000,
    budgetMaximumMilliseconds: HUNDRED_THOUSAND_BUDGET_MILLISECONDS,
    hostSwiftTargetPolicy: 'matching-host-architecture-and-os-major-v1',
  };
}

export function crossHostWorkloadPayload(receipt) {
  const {payload} = receipt.identity;
  const {toolchain} = payload;
  return {
    source: structuredClone(payload.source),
    toolchain: {
      swift: toolchain.swift,
      xcode: toolchain.xcode,
      xcodeBuild: toolchain.xcodeBuild,
    },
    buildConfiguration: payload.buildConfiguration,
    configuration: structuredClone(payload.configuration),
    semanticProfile: structuredClone(payload.semanticProfile),
    semanticAssets: structuredClone(payload.semanticAssets),
    fixture: structuredClone(payload.fixture),
    queryPack: structuredClone(payload.queryPack),
    stagePolicy: structuredClone(payload.stagePolicy),
    scales: structuredClone(payload.scales),
  };
}

function crossHostOperatingSystemMajor(receipt, label) {
  const {host} = receipt.identity.payload;
  if (host.architecture !== 'arm64') {
    throw new ManifestError(`${label} is not an Apple-Silicon host`);
  }
  const osMatch = OS_DESCRIPTION.exec(host.operatingSystem);
  if (!osMatch) {
    throw new ManifestError(`${label} operating-system identity is invalid`);
  }
  const major = Number.parseInt(osMatch.groups.version.split('.')[0], 10);
  const supported = new Set(CROSS_HOST_OPERATING_SYSTEMS.map(item => item.majorVersion));
  if (!supported.has(major)) {
    throw new ManifestError(`${label} operating-system major is unsupported`);
  }
  const {target} = receipt.identity.payload.toolchain;
  const targetMatch = SWIFT_TARGET.exec(target);
  if (
    !targetMatch
    || targetMatch.groups.architecture !== host.architecture
    || Number.parseInt(targetMatch.groups.major, 10) !== major
  ) {
    throw new ManifestError(`${label} Swift target does not match its host`);
  }
  return major;
}

function crossHostProfile(receipt, label) {
  const memory = receipt.identity.payload.host.physicalMemoryBytes;
  const matches = [];
  for (const profile of CROSS_HOST_PROFILE_SPECS) {
    const minimum = profile.minimumPhysicalMemoryBytes;
    const maximum = profile.maximumPhysicalMemoryBytes;
    if (memory >= minimum && (maximum === null || memory <= maximum)) {
      matches.push(profile.id);
    }
  }
  if (matches.length !== 1) {
    throw new ManifestError(`${label} does not match one required memory profile`);
  }
  return matches[0];
}

function crossHostProfileRows(receiptsByProfile) {
  return CROSS_HOST_PROFILE_SPECS.map(profile => {
    const identifier = profile.id;
    const receipt = receiptsByProfile.get(identifier);
    if (!receipt) {
      return {
        profile: identifier,
        state: 'missing',
        operatingSystemMajor: null,
        receiptSHA256: null,
      };
    }
    return {
      profile: identifier,
      state: receipt.outcome,
      operatingSystemMajor: crossHostOperatingSystemMajor(receipt, `cross-host profile ${identifier}`),
      receiptSHA256: receipt.receiptSHA256,
    };
  });
}

function crossHostOperatingSystemRows(receipts) {
  const present = new Set(
    receipts.map(receipt => crossHostOperatingSystemMajor(receipt, 'cross-host receipt')),
  );
  return CROSS_HOST_OPERATING_SYSTEMS.map(operatingSystem => ({
    family: operatingSystem.family,
    majorVersion: operatingSystem.majorVersion,
    state: present.has(operatingSystem.majorVersion) ? 'present' : 'missing',
  }));
}

export function crossHostMatrixSha256(value) {
  const payload = {};
  for (const [key, item] of Object.entries(value)) {
    if (key !== 'matrixSHA256') {
      payload[key] = item;
    }
  }
  return sha256Hex(canonicalJson(payload));
}

function assembleCrossHostMatrix(documents, generatedAt) {
  if (!documents || documents.length === 0 || documents.length > CROSS_HOST_PROFILE_SPECS.length) {
    throw new ManifestError('cross-host matrix requires one to three receipts');
  }
  const receipts = documents.map((document, index) => validateControlBaseline(document, `cross-host input ${index}`));
  for (let index = 0; index < receipts.length; index += 1) {
    if (receipts[index].scope !== 'canonical-current-control') {
      throw new ManifestError(`cross-host input ${index} is not a canonical current control`);
    }
  }

  const receiptDigests = receipts.map(receipt => receipt.receiptSHA256);
  if (new Set(receiptDigests).size !== receiptDigests.length) {
    throw new ManifestError('cross-host matrix repeats a control receipt');
  }

  const workloads = receipts.map(receipt => crossHostWorkloadPayload(receipt));
  for (let index = 1; index < workloads.length; index += 1) {
    if (!deepEqual(workloads[index], workloads[0])) {
      throw new ManifestError('cross-host workload identity changed');
    }
  }
  const workloadSha256 = sha256Hex(canonicalJson(workloads[0]));

  const receiptsByProfile = new Map();
  for (let index = 0; index < receipts.length; index += 1) {
    const receipt = receipts[index];
    crossHostOperatingSystemMajor(receipt, `cross-host input ${index}`);
    const profile = crossHostProfile(receipt, `cross-host input ${index}`);
    if (receiptsByProfile.has(profile)) {
      throw new ManifestError(`cross-host matrix repeats profile: ${profile}`);
    }
    receiptsByProfile.set(profile, receipt);
  }

  const orderedReceipts = CROSS_HOST_PROFILE_SPECS
    .filter(profile => receiptsByProfile.has(profile.id))
    .map(profile => receiptsByProfile.get(profile.id));
  const profiles = crossHostProfileRows(receiptsByProfile);
  const operatingSystems = crossHostOperatingSystemRows(orderedReceipts);
  const missingProfiles = profiles.filter(row => row.state === 'missing').map(row => row.profile);
  const missingOperatingSystems = operatingSystems.filter(row => row.state === 'missing').map(row => row.family);
  const complete = missingProfiles.length === 0 && missingOperatingSystems.length === 0;
  const failedProfiles = profiles
    .filter(row => row.state === 'current-control-budget-fail')
    .map(row => row.profile);

  let outcome;
  let reasons;
  let crossHostAuthority;
  if (!complete) {
    outcome = 'incomplete-required-matrix';
    reasons = [
      ...missingProfiles.map(profile => `missing-profile:${profile}`),
      ...missingOperatingSystems.map(family => `missing-operating-system:${family}`),
    ];
    crossHostAuthority = 'none';
  } else if (failedProfiles.length > 0) {
    outcome = 'complete-required-matrix-budget-fail';
    reasons = failedProfiles.map(profile => `budget-miss-profile:${profile}`);
    crossHostAuthority = 'required-profile-and-os-current-control';
  } else {
    outcome = 'complete-required-matrix-budget-pass';
    reasons = [];
    crossHostAuthority = 'required-profile-and-os-current-control';
  }

  const generated = validateTimestamp(generatedAt, 'generatedAt');
  const generatedNanos = parseUtcTimestampNanos(generated, 'generatedAt');
  for (let index = 0; index < orderedReceipts.length; index += 1) {
    const receiptNanos = parseUtcTimestampNanos(orderedReceipts[index].generatedAt, 'receipt.generatedAt');
    if (generatedNanos < receiptNanos) {
      throw new ManifestError(`generatedAt predates cross-host input ${index}`);
    }
  }

  const matrix = {
    schemaVersion: 1,
    kind: CROSS_HOST_MATRIX_KIND,
    generatedAt: generated,
    policy: crossHostPolicy(),
    coverage: {
      requiredReceiptCount: CROSS_HOST_PROFILE_SPECS.length,
      observedReceiptCount: orderedReceipts.length,
      profiles,
      operatingSystems,
      complete,
    },
    comparability: {
      workloadIdentitySHA256: workloadSha256,
      workloadIdentityPayload: workloads[0],
      hostIdentityPolicy: 'required-profile-hosts-may-differ',
      binaryIdentityPolicy: 'per-host-release-binary',
    },
    receipts: structuredClone(orderedReceipts),
    outcome,
    reasons,
    authority: {
      perReceiptCurrentControlBudget: 'one-host-current-control',
      crossHostBudget: crossHostAuthority,
      crossHostRegression: 'none',
      retrievalQuality: 'none',
      answerQuality: 'none',
      engineSelection: 'none',
    },
  };
  matrix.matrixSHA256 = crossHostMatrixSha256(matrix);
  return matrix;
}

export function buildCrossHostMatrix(documents, generatedAt) {
  const matrix = assembleCrossHostMatrix(documents, generatedAt);
  validateCrossHostMatrix(matrix, 'built cross-host matrix');
  return matrix;
}

export function validateCrossHostMatrix(value, label) {
  const matrix = exactObject(value, CROSS_HOST_MATRIX_KEYS, label);
  if (exactInt(matrix.schemaVersion, `${label}.schemaVersion`, {minimum: 1}) !== 1) {
    throw new ManifestError(`${label}.schemaVersion is not one`);
  }
  if (matrix.kind !== CROSS_HOST_MATRIX_KIND) {
    throw new ManifestError(`${label}.kind is invalid`);
  }
  const generated = validateTimestamp(matrix.generatedAt, `${label}.generatedAt`);
  if (!deepEqual(matrix.policy, crossHostPolicy())) {
    throw new ManifestError(`${label}.policy is not canonical`);
  }
  boundedString(matrix.matrixSHA256, `${label}.matrixSHA256`, {pattern: HEX_64, maximum: 64});
  const {receipts} = matrix;
  if (!Array.isArray(receipts) || receipts.length < 1 || receipts.length > 3) {
    throw new ManifestError(`${label}.receipts must contain one to three receipts`);
  }
  const expected = assembleCrossHostMatrix(receipts, generated);
  if (!canonicalJson(matrix).equals(canonicalJson(expected))) {
    throw new ManifestError(`${label} is not exactly recomputable`);
  }
  if (matrix.matrixSHA256 !== crossHostMatrixSha256(matrix)) {
    throw new ManifestError(`${label}.matrixSHA256 is not recomputable`);
  }
  return matrix;
}

export function writeJson(filePath, value, {stdout = process.stdout} = {}) {
  const payload = `${serializeCanonical(value, 2)}\n`;
  if (filePath === null || filePath === undefined) {
    stdout.write(payload);
    return;
  }
  let temporary = null;
  try {
    const parent = dirname(filePath);
    mkdirSync(parent, {recursive: true});
    const token = randomBytes(6).toString('hex');
    temporary = join(parent, `${basename(filePath)}.${process.pid}.${token}.tmp`);
    const fd = openSync(
      temporary,
      constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL,
      0o600,
    );
    try {
      fchmodSync(fd, 0o600);
      writeSync(fd, payload, null, 'utf8');
      fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    renameSync(temporary, filePath);
    temporary = null;
  } catch {
    throw new ManifestError('cannot publish semantic manifest');
  } finally {
    if (temporary !== null) {
      try {
        unlinkSync(temporary);
      } catch {
        // Ignore best-effort temp cleanup.
      }
    }
  }
}

export function utcNow() {
  return new Date().toISOString();
}

function parseArguments(argv) {
  if (argv.length === 0) {
    throw new ManifestError('command is required: source, snapshot, assemble, compare, baseline, cross-host');
  }
  const command = argv[0];
  const rest = argv.slice(1);
  const options = {
    command,
    root: null,
    binary: null,
    buildWallMs: null,
    expectedSource: null,
    snapshot: null,
    parts: null,
    generatedAt: null,
    output: null,
    inputs: [],
  };

  const requireFlagValue = (index, flag) => {
    if (index + 1 >= rest.length) {
      throw new ManifestError(`option ${flag} requires a value`);
    }
    return rest[index + 1];
  };

  for (let index = 0; index < rest.length; index += 1) {
    const token = rest[index];
    switch (token) {
      case '--root':
        options.root = requireFlagValue(index, token);
        index += 1;
        break;
      case '--binary':
        options.binary = requireFlagValue(index, token);
        index += 1;
        break;
      case '--build-wall-ms': {
        const raw = requireFlagValue(index, token);
        const parsed = Number(raw);
        if (raw.trim() === '' || Number.isNaN(parsed)) {
          throw new ManifestError('build wall time must be finite and nonnegative');
        }
        options.buildWallMs = parsed;
        index += 1;
        break;
      }
      case '--expected-source':
        options.expectedSource = requireFlagValue(index, token);
        index += 1;
        break;
      case '--snapshot':
        options.snapshot = requireFlagValue(index, token);
        index += 1;
        break;
      case '--parts':
        options.parts = requireFlagValue(index, token);
        index += 1;
        break;
      case '--generated-at':
        options.generatedAt = requireFlagValue(index, token);
        index += 1;
        break;
      case '--output':
        options.output = requireFlagValue(index, token);
        index += 1;
        break;
      default:
        if (token.startsWith('--')) {
          throw new ManifestError(`unrecognized argument: ${token}`);
        }
        options.inputs.push(token);
        break;
    }
  }

  const requireOption = (name, flag) => {
    if (options[name] === null) {
      throw new ManifestError(`missing required option: ${flag}`);
    }
  };
  switch (command) {
    case 'source':
      requireOption('root', '--root');
      requireOption('output', '--output');
      break;
    case 'snapshot':
      requireOption('root', '--root');
      requireOption('binary', '--binary');
      requireOption('buildWallMs', '--build-wall-ms');
      requireOption('expectedSource', '--expected-source');
      requireOption('output', '--output');
      break;
    case 'assemble':
      requireOption('root', '--root');
      requireOption('binary', '--binary');
      requireOption('snapshot', '--snapshot');
      requireOption('parts', '--parts');
      requireOption('output', '--output');
      break;
    case 'compare':
      if (options.inputs.length === 0) {
        throw new ManifestError('compare requires input files');
      }
      break;
    case 'baseline':
      if (options.inputs.length === 0) {
        throw new ManifestError('baseline requires input files');
      }
      requireOption('output', '--output');
      break;
    case 'cross-host':
      if (options.inputs.length === 0) {
        throw new ManifestError('cross-host requires input files');
      }
      requireOption('output', '--output');
      break;
    default:
      throw new ManifestError(`unknown command: ${command}`);
  }
  return options;
}

export function main(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr} = {}) {
  try {
    const options = parseArguments(argv);
    if (options.command === 'source') {
      writeJson(options.output, collectSource(options.root), {stdout});
      return 0;
    }
    if (options.command === 'snapshot') {
      if (!Number.isFinite(options.buildWallMs) || options.buildWallMs < 0) {
        throw new ManifestError('build wall time must be finite and nonnegative');
      }
      const expectedSource = validateSource(
        readJson(options.expectedSource, 'pre-build source'),
        'pre-build source',
      );
      writeJson(
        options.output,
        collectSnapshot(options.root, options.binary, options.buildWallMs, {expectedSource}),
        {stdout},
      );
      return 0;
    }
    if (options.command === 'assemble') {
      const snapshot = validateSnapshot(
        readJson(options.snapshot, 'identity snapshot'),
        'identity snapshot',
      );
      const current = collectSnapshot(
        options.root,
        options.binary,
        snapshot.releaseBuild.wallMilliseconds,
        {expectedSource: snapshot.source},
      );
      if (!deepEqual(current, snapshot)) {
        throw new ManifestError('source, binary, toolchain, or host changed during collection');
      }
      const snapshotReal = resolve(options.snapshot);
      const partNames = readdirSync(options.parts)
        .filter(name => name.endsWith('.json') && resolve(join(options.parts, name)) !== snapshotReal)
        .sort(compareCodePoints);
      const reports = partNames.map(name => readJson(join(options.parts, name), `checkpoint ${name}`));
      const manifest = assembleManifest(snapshot, reports, options.generatedAt ?? utcNow());
      writeJson(options.output, manifest, {stdout});
      return 0;
    }

    const documents = options.inputs.map((inputPath, index) => readJson(inputPath, `comparison input ${index}`));
    if (options.command === 'baseline') {
      writeJson(
        options.output,
        buildControlBaseline(documents, options.generatedAt ?? utcNow()),
        {stdout},
      );
      return 0;
    }
    if (options.command === 'cross-host') {
      writeJson(
        options.output,
        buildCrossHostMatrix(documents, options.generatedAt ?? utcNow()),
        {stdout},
      );
      return 0;
    }
    writeJson(
      options.output,
      compareDocuments(documents, options.generatedAt ?? utcNow()),
      {stdout},
    );
    return 0;
  } catch (error) {
    if (error instanceof ManifestError) {
      stderr.write(`semantic-scale-manifest error: ${error.message}\n`);
      return 64;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
