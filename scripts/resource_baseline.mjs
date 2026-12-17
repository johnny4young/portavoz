#!/usr/bin/env node
// Validate and summarize privacy-safe Portavoz resource baseline receipts.

import {spawnSync} from 'node:child_process';
import {randomBytes} from 'node:crypto';
import {
  chmodSync,
  closeSync,
  constants,
  fchmodSync,
  fsyncSync,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  renameSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import {machine as osMachine, platform as osPlatform} from 'node:os';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {expandHome} from './private_research_baseline.mjs';
import {ResourceBaselineError} from './resource_baseline_contract.mjs';
import {canonicalJson, compareCodePoints, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export {ResourceBaselineError};

export const SCHEMA_VERSION = 4;
export const MAXIMUM_BLOCKING_TIMING_DELTA_MILLISECONDS = 100.0;
export const DEFAULT_CONTRACT = join(
  resolve(dirname(fileURLToPath(import.meta.url)), '..'),
  'docs',
  'evidence',
  'resource-baseline-matrix.json',
);

export const WORKLOAD_CLASSES = new Set([
  'recordingCritical',
  'liveInteractive',
  'userInitiated',
  'postCapture',
  'maintenance',
]);

export const WORKLOAD_KINDS = new Set([
  'audioCapture',
  'liveTranscription',
  'qualityTranscription',
  'speakerDiarization',
  'languageInference',
  'searchIndex',
  'librarySync',
  'waveform',
  'uiProjection',
  'mediaExport',
  'supportExport',
]);

export const WORKLOAD_OPERATIONS = new Set(['queueWait', 'execute', 'prepare', 'load', 'release']);
export const WORKLOAD_OUTCOMES = new Set(['completed', 'cancelled', 'failed']);
export const OBSERVATION_STATES = new Set(['pass', 'fail', 'not-observed']);
export const THERMAL_STATES = Object.freeze({nominal: 0, fair: 1, serious: 2, critical: 3});
export const POWER_SOURCES = new Set(['ac', 'battery', 'unknown']);
export const REQUIRED_PROFILES = new Set(['memory-8gb', 'memory-16gb', 'reference']);
export const REQUIRED_SCENARIOS = new Set([
  'idle',
  'recording',
  'stop',
  'refine',
  'summary',
  'ask',
  'indexing',
  'recording-indexing',
  'recording-batch',
]);
export const REQUIRED_PREPARATIONS = Object.freeze({
  'refine-runtime': Object.freeze({
    generation: 'refine-runtime-preparation-v2',
    marker: 'portavoz-resource-refine-runtime-prepared-v2\n',
  }),
  'summary-runtime': Object.freeze({
    generation: 'summary-runtime-preparation-v1',
    marker: 'portavoz-resource-summary-runtime-prepared-v1\n',
  }),
});

export const VERSION_PATTERN = /^[A-Za-z0-9._+-]{1,40}$/;
export const BUILD_PATTERN = /^[A-Za-z0-9._+-]{1,80}$/;
export const COMMIT_PATTERN = /^[0-9a-f]{40}$/;
export const SHA256_PATTERN = /^[0-9a-f]{64}$/;
export const PROFILE_PATTERN = /^[a-z0-9][a-z0-9-]{0,39}$/;
export const HARDWARE_PATTERN = /^(Mac|MacBookPro|MacBookAir|Macmini|MacStudio|iMac|MacPro)[0-9]{1,2},[0-9]{1,2}$/;
export const TIMESTAMP_PATTERN = /^[0-9T:.+\-Z]{10,64}$/;
export const SWIFT_VERSION_PATTERN = /(?:Apple )?Swift version ([0-9]+(?:\.[0-9]+){1,2})/;
export const ASK_PIPELINE_STAGES = new Set([
  'corpusReadiness',
  'expansion',
  'lexicalQuery',
  'queryEmbedding',
  'semanticScan',
  'fusion',
  'citationFetch',
]);

const ISO_DATE_TIME_PATTERN = /^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?(Z|([+-])(\d{2}):?(\d{2})(?::(\d{2}))?)?)?$/;
const UTF8_DECODER = new TextDecoder('utf-8', {fatal: true});
const FLOAT64_SCRATCH = new DataView(new ArrayBuffer(8));

// Match Python's IEEE 754 binary64 round-half-to-even formatting (f"{x:.Nf}").
function formatFixed(value, digits) {
  if (!Number.isFinite(value)) {
    return String(value);
  }
  FLOAT64_SCRATCH.setFloat64(0, value, false);
  const bits = FLOAT64_SCRATCH.getBigUint64(0, false);
  const negative = (bits >> 63n) === 1n;
  const rawExp = Number((bits >> 52n) & 0x7ffn);
  const frac = bits & ((1n << 52n) - 1n);
  let scaled;
  if (rawExp === 0 && frac === 0n) {
    scaled = 0n;
  } else {
    const mantissa = rawExp === 0 ? frac : (1n << 52n) | frac;
    const exp = rawExp === 0 ? -1074 : rawExp - 1023 - 52;
    const scale10 = 10n ** BigInt(digits);
    if (exp >= 0) {
      scaled = mantissa * (1n << BigInt(exp)) * scale10;
    } else {
      const numerator = mantissa * scale10;
      const denominator = 1n << BigInt(-exp);
      const quotient = numerator / denominator;
      const twiceRemainder = (numerator % denominator) * 2n;
      scaled = twiceRemainder > denominator || (twiceRemainder === denominator && (quotient & 1n) === 1n)
        ? quotient + 1n
        : quotient;
    }
  }
  const sign = negative ? '-' : '';
  if (digits === 0) {
    return `${sign}${scaled.toString()}`;
  }
  const rendered = scaled.toString().padStart(digits + 1, '0');
  return `${sign}${rendered.slice(0, -digits)}.${rendered.slice(-digits)}`;
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function isValidCalendarDate(year, month, day) {
  if (month < 1 || month > 12 || day < 1) {
    return false;
  }
  const date = new Date(Date.UTC(year, month - 1, day));
  return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day;
}

function compareTuples(left, right) {
  const limit = Math.min(left.length, right.length);
  for (let index = 0; index < limit; index += 1) {
    const order = compareCodePoints(left[index], right[index]);
    if (order !== 0) {
      return order;
    }
  }
  return left.length - right.length;
}

function sortedNumericKeys(record) {
  return Object.keys(record).sort((left, right) => Number(left) - Number(right));
}

function sameRunKeys(left, right) {
  const leftKeys = sortedNumericKeys(left);
  const rightKeys = sortedNumericKeys(right);
  if (leftKeys.length !== rightKeys.length) {
    return false;
  }
  for (let index = 0; index < leftKeys.length; index += 1) {
    if (Number(leftKeys[index]) !== Number(rightKeys[index])) {
      return false;
    }
  }
  return true;
}

export function utcNow() {
  return new Date().toISOString();
}

export function objectShape(value, path, required, optional = []) {
  if (!isPlainObject(value)) {
    throw new ResourceBaselineError(`${path} must be an object`);
  }
  const requiredSet = new Set(required);
  const allowedSet = new Set([...requiredSet, ...optional]);
  const keys = Object.keys(value);
  const keySet = new Set(keys);
  const missing = [...requiredSet].filter((key) => !keySet.has(key)).sort(compareCodePoints);
  const extra = keys.filter((key) => !allowedSet.has(key)).sort(compareCodePoints);
  if (missing.length > 0) {
    throw new ResourceBaselineError(`${path} is missing keys: ${missing.join(', ')}`);
  }
  if (extra.length > 0) {
    throw new ResourceBaselineError(`${path} contains forbidden keys: ${extra.join(', ')}`);
  }
  return value;
}

export function safeString(value, path, pattern) {
  if (typeof value !== 'string' || !pattern.test(value)) {
    throw new ResourceBaselineError(`${path} has an unsafe value`);
  }
  return value;
}

export function enumValue(value, path, allowed) {
  const allowedSet = allowed instanceof Set ? allowed : new Set(Object.keys(allowed));
  if (typeof value !== 'string' || !allowedSet.has(value)) {
    throw new ResourceBaselineError(`${path} must be one of: ${[...allowedSet].sort(compareCodePoints).join(', ')}`);
  }
  return value;
}

export function integer(value, path, minimum = 0) {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < minimum) {
    throw new ResourceBaselineError(`${path} must be an integer >= ${minimum}`);
  }
  return value;
}

export function optionalInteger(value, path, minimum = 0) {
  if (value === null) {
    return null;
  }
  return integer(value, path, minimum);
}

export function number(value, path, minimum = 0) {
  if (typeof value !== 'number') {
    throw new ResourceBaselineError(`${path} must be numeric`);
  }
  if (!Number.isFinite(value)) {
    throw new ResourceBaselineError(`${path} must be finite`);
  }
  if (value < minimum) {
    throw new ResourceBaselineError(`${path} must be >= ${minimum}`);
  }
  return value;
}

export function timestamp(value, path) {
  const checked = safeString(value, path, TIMESTAMP_PATTERN);
  const match = ISO_DATE_TIME_PATTERN.exec(checked);
  if (!match) {
    throw new ResourceBaselineError(`${path} must be an ISO-8601 timestamp`);
  }
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  if (!isValidCalendarDate(year, month, day)) {
    throw new ResourceBaselineError(`${path} must be an ISO-8601 timestamp`);
  }
  if (match[4] !== undefined) {
    const hour = Number(match[4]);
    const minute = Number(match[5]);
    const second = match[6] === undefined ? 0 : Number(match[6]);
    if (hour > 23 || minute > 59 || second > 59) {
      throw new ResourceBaselineError(`${path} must be an ISO-8601 timestamp`);
    }
  }
  const offsetToken = match[8];
  if (offsetToken !== undefined && offsetToken !== 'Z') {
    const offsetHour = Number(match[10]);
    const offsetMinute = Number(match[11]);
    const offsetSecond = match[12] === undefined ? 0 : Number(match[12]);
    if (offsetHour > 23 || offsetMinute > 59 || offsetSecond > 59) {
      throw new ResourceBaselineError(`${path} must be an ISO-8601 timestamp`);
    }
  }
  if (offsetToken === undefined) {
    throw new ResourceBaselineError(`${path} must include a UTC offset`);
  }
  return checked;
}

export function loadJson(filePath, label, maximumBytes = 2 * 1024 * 1024) {
  const expanded = expandHome(filePath);
  let info;
  try {
    info = statSync(expanded);
  } catch {
    throw new ResourceBaselineError(`${label} not found: ${expanded}`);
  }
  if (!info.isFile()) {
    throw new ResourceBaselineError(`${label} not found: ${expanded}`);
  }
  if (info.size > maximumBytes) {
    throw new ResourceBaselineError(`${label} exceeds the size limit`);
  }
  let text;
  try {
    text = UTF8_DECODER.decode(readFileSync(expanded));
  } catch {
    throw new ResourceBaselineError(`${label} is not valid UTF-8 JSON`);
  }
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new ResourceBaselineError(`JSON contains duplicate key: ${error.key}`);
    }
    throw new ResourceBaselineError(`${label} is not valid UTF-8 JSON`);
  }
}

function writeAtomicOwnerOnly(targetPath, content) {
  const target = expandHome(targetPath);
  const parent = dirname(target);
  mkdirSync(parent, {recursive: true, mode: 0o700});
  chmodSync(parent, 0o700);
  const token = randomBytes(6).toString('hex');
  const temporary = join(parent, `.${basename(target)}.${process.pid}.${token}.tmp`);
  let fd = null;
  try {
    fd = openSync(temporary, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    fchmodSync(fd, 0o600);
    writeFileSync(fd, content, 'utf8');
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    chmodSync(temporary, 0o600);
    renameSync(temporary, target);
  } catch (error) {
    if (fd !== null) {
      closeSync(fd);
    }
    try {
      unlinkSync(temporary);
    } catch {
      // Best-effort cleanup of abandoned temporary file.
    }
    throw error;
  }
}

export function writeJson(targetPath, payload) {
  writeAtomicOwnerOnly(targetPath, `${canonicalJson(payload, 2)}\n`);
}

export function writeText(targetPath, value) {
  writeAtomicOwnerOnly(targetPath, value);
}

export function workloadDescriptor(raw, path) {
  const descriptor = objectShape(raw, path, ['workloadClass', 'kind', 'operation']);
  const workloadClass = enumValue(descriptor.workloadClass, `${path}.workloadClass`, WORKLOAD_CLASSES);
  const kind = enumValue(descriptor.kind, `${path}.kind`, WORKLOAD_KINDS);
  const operation = enumValue(descriptor.operation, `${path}.operation`, WORKLOAD_OPERATIONS);
  return [workloadClass, kind, operation];
}

export function validateContract(document) {
  const contract = objectShape(document, 'resource baseline contract', [
    'schemaVersion',
    'minimumStableSamples',
    'minimumBlockingTimingDeltaMilliseconds',
    'maximumTimingP95ToP50Ratio',
    'recordingInput',
    'preparations',
    'profiles',
    'scenarios',
  ]);
  if (integer(contract.schemaVersion, 'contract.schemaVersion') !== SCHEMA_VERSION) {
    throw new ResourceBaselineError(`contract.schemaVersion must be ${SCHEMA_VERSION}`);
  }
  const minimumSamples = integer(contract.minimumStableSamples, 'contract.minimumStableSamples', 3);
  const minimumBlockingTimingDelta = number(
    contract.minimumBlockingTimingDeltaMilliseconds,
    'contract.minimumBlockingTimingDeltaMilliseconds',
  );
  if (minimumBlockingTimingDelta > MAXIMUM_BLOCKING_TIMING_DELTA_MILLISECONDS) {
    throw new ResourceBaselineError('contract.minimumBlockingTimingDeltaMilliseconds must be <= 100');
  }
  const maximumTimingRatio = number(
    contract.maximumTimingP95ToP50Ratio,
    'contract.maximumTimingP95ToP50Ratio',
    1,
  );
  if (maximumTimingRatio > 1.25) {
    throw new ResourceBaselineError('contract.maximumTimingP95ToP50Ratio must be <= 1.25');
  }
  const recordingInput = validateRecordingInput(contract.recordingInput, 'contract.recordingInput');

  if (!Array.isArray(contract.preparations)) {
    throw new ResourceBaselineError('contract.preparations must be an array');
  }
  const preparations = {};
  for (let index = 0; index < contract.preparations.length; index += 1) {
    const path = `contract.preparations[${index}]`;
    const preparation = objectShape(contract.preparations[index], path, ['id', 'generation', 'marker']);
    const identifier = safeString(preparation.id, `${path}.id`, PROFILE_PATTERN);
    if (Object.prototype.hasOwnProperty.call(preparations, identifier)) {
      throw new ResourceBaselineError(`contract repeats preparation: ${identifier}`);
    }
    const expected = REQUIRED_PREPARATIONS[identifier];
    if (!expected || preparation.generation !== expected.generation || preparation.marker !== expected.marker) {
      throw new ResourceBaselineError(`${path} does not match a supported preparation`);
    }
    preparations[identifier] = {...expected};
  }
  const requiredPrepKeys = Object.keys(REQUIRED_PREPARATIONS).sort(compareCodePoints);
  if (Object.keys(preparations).sort(compareCodePoints).join(',') !== requiredPrepKeys.join(',')) {
    throw new ResourceBaselineError(`contract preparations must be exactly: ${requiredPrepKeys.join(', ')}`);
  }

  if (!Array.isArray(contract.profiles) || contract.profiles.length === 0) {
    throw new ResourceBaselineError('contract.profiles must be a non-empty array');
  }
  if (!Array.isArray(contract.scenarios) || contract.scenarios.length === 0) {
    throw new ResourceBaselineError('contract.scenarios must be a non-empty array');
  }

  const profiles = {};
  for (let index = 0; index < contract.profiles.length; index += 1) {
    const path = `contract.profiles[${index}]`;
    const profile = objectShape(contract.profiles[index], path, [
      'id',
      'minimumPhysicalMemoryBytes',
      'maximumPhysicalMemoryBytes',
    ]);
    const identifier = safeString(profile.id, `${path}.id`, PROFILE_PATTERN);
    if (Object.prototype.hasOwnProperty.call(profiles, identifier)) {
      throw new ResourceBaselineError(`contract repeats profile: ${identifier}`);
    }
    const minimum = integer(profile.minimumPhysicalMemoryBytes, `${path}.minimumPhysicalMemoryBytes`, 1);
    const maximum = optionalInteger(profile.maximumPhysicalMemoryBytes, `${path}.maximumPhysicalMemoryBytes`, 1);
    if (maximum !== null && maximum < minimum) {
      throw new ResourceBaselineError(`${path}.maximumPhysicalMemoryBytes must be >= its minimum`);
    }
    profiles[identifier] = {minimum, maximum};
  }
  const requiredProfileKeys = [...REQUIRED_PROFILES].sort(compareCodePoints);
  if (Object.keys(profiles).sort(compareCodePoints).join(',') !== requiredProfileKeys.join(',')) {
    throw new ResourceBaselineError(`contract profiles must be exactly: ${requiredProfileKeys.join(', ')}`);
  }

  const scenarios = {};
  for (let index = 0; index < contract.scenarios.length; index += 1) {
    const path = `contract.scenarios[${index}]`;
    const scenario = objectShape(contract.scenarios[index], path, ['id', 'requiredWorkloads']);
    const identifier = safeString(scenario.id, `${path}.id`, PROFILE_PATTERN);
    if (Object.prototype.hasOwnProperty.call(scenarios, identifier)) {
      throw new ResourceBaselineError(`contract repeats scenario: ${identifier}`);
    }
    if (!Array.isArray(scenario.requiredWorkloads)) {
      throw new ResourceBaselineError(`${path}.requiredWorkloads must be an array`);
    }
    const descriptors = [];
    const seen = new Set();
    for (let descriptorIndex = 0; descriptorIndex < scenario.requiredWorkloads.length; descriptorIndex += 1) {
      const parsed = workloadDescriptor(
        scenario.requiredWorkloads[descriptorIndex],
        `${path}.requiredWorkloads[${descriptorIndex}]`,
      );
      const key = parsed.join('/');
      if (seen.has(key)) {
        throw new ResourceBaselineError(`${path} repeats required workload: ${key}`);
      }
      seen.add(key);
      descriptors.push(parsed);
    }
    scenarios[identifier] = descriptors;
  }
  const requiredScenarioKeys = [...REQUIRED_SCENARIOS].sort(compareCodePoints);
  if (Object.keys(scenarios).sort(compareCodePoints).join(',') !== requiredScenarioKeys.join(',')) {
    throw new ResourceBaselineError(`contract scenarios must be exactly: ${requiredScenarioKeys.join(', ')}`);
  }

  return {
    minimumSamples,
    minimumBlockingTimingDelta,
    maximumTimingRatio,
    recordingInput,
    preparations,
    profiles,
    scenarios,
  };
}

export function validateBuild(raw, path) {
  const build = objectShape(raw, path, ['version', 'build', 'commit', 'configuration']);
  safeString(build.version, `${path}.version`, VERSION_PATTERN);
  safeString(build.build, `${path}.build`, BUILD_PATTERN);
  safeString(build.commit, `${path}.commit`, COMMIT_PATTERN);
  if (build.configuration !== 'release') {
    throw new ResourceBaselineError(`${path}.configuration must be release`);
  }
  return build;
}

export function validateRecordingInput(raw, path) {
  const value = objectShape(raw, path, ['generation', 'sampleRate', 'chunkFrames']);
  if (value.generation !== 'public-synthetic-dual-channel-v2') {
    throw new ResourceBaselineError(`${path}.generation must be public-synthetic-dual-channel-v2`);
  }
  if (integer(value.sampleRate, `${path}.sampleRate`, 1) !== 16_000) {
    throw new ResourceBaselineError(`${path}.sampleRate must be 16000`);
  }
  if (integer(value.chunkFrames, `${path}.chunkFrames`, 1) !== 1_600) {
    throw new ResourceBaselineError(`${path}.chunkFrames must be 1600`);
  }
  return {...value};
}

export function validatePreparations(raw, path, contract) {
  if (!Array.isArray(raw)) {
    throw new ResourceBaselineError(`${path} must be an array`);
  }
  const preparations = {};
  for (let index = 0; index < raw.length; index += 1) {
    const itemPath = `${path}[${index}]`;
    const item = objectShape(raw[index], itemPath, ['id', 'generation', 'state']);
    const identifier = safeString(item.id, `${itemPath}.id`, PROFILE_PATTERN);
    if (Object.prototype.hasOwnProperty.call(preparations, identifier)) {
      throw new ResourceBaselineError(`${path} repeats preparation: ${identifier}`);
    }
    const expected = contract.preparations[identifier];
    if (!expected) {
      throw new ResourceBaselineError(`${itemPath}.id is not in the contract`);
    }
    if (item.generation !== expected.generation) {
      throw new ResourceBaselineError(`${itemPath}.generation does not match the contract`);
    }
    if (item.state !== 'completed') {
      throw new ResourceBaselineError(`${itemPath}.state must be completed`);
    }
    preparations[identifier] = {
      generation: item.generation,
      state: item.state,
    };
  }
  const expectedKeys = Object.keys(contract.preparations).sort(compareCodePoints);
  if (Object.keys(preparations).sort(compareCodePoints).join(',') !== expectedKeys.join(',')) {
    throw new ResourceBaselineError(`${path} must cover every contracted preparation`);
  }
  return preparations;
}

export function validateHost(raw, path, contract) {
  const host = objectShape(raw, path, [
    'profile',
    'osVersion',
    'osBuild',
    'architecture',
    'physicalMemoryBytes',
    'hardwareModel',
  ]);
  const profile = safeString(host.profile, `${path}.profile`, PROFILE_PATTERN);
  if (!Object.prototype.hasOwnProperty.call(contract.profiles, profile)) {
    throw new ResourceBaselineError(`${path}.profile is not in the contract`);
  }
  safeString(host.osVersion, `${path}.osVersion`, VERSION_PATTERN);
  safeString(host.osBuild, `${path}.osBuild`, BUILD_PATTERN);
  if (host.architecture !== 'arm64') {
    throw new ResourceBaselineError(`${path}.architecture must be arm64`);
  }
  const physicalMemory = integer(host.physicalMemoryBytes, `${path}.physicalMemoryBytes`, 1);
  safeString(host.hardwareModel, `${path}.hardwareModel`, HARDWARE_PATTERN);
  const limits = contract.profiles[profile];
  if (physicalMemory < limits.minimum || (limits.maximum !== null && physicalMemory > limits.maximum)) {
    throw new ResourceBaselineError(`${path}.physicalMemoryBytes does not match profile ${profile}`);
  }
  return host;
}

export function validateToolchain(raw, path) {
  const toolchain = objectShape(raw, path, ['xcodeVersion', 'xcodeBuild', 'swiftVersion']);
  safeString(toolchain.xcodeVersion, `${path}.xcodeVersion`, VERSION_PATTERN);
  safeString(toolchain.xcodeBuild, `${path}.xcodeBuild`, BUILD_PATTERN);
  safeString(toolchain.swiftVersion, `${path}.swiftVersion`, VERSION_PATTERN);
  return toolchain;
}

export function validateDurationSummary(raw, path) {
  const summary = objectShape(raw, path, ['p50', 'p95', 'maximum']);
  const p50 = number(summary.p50, `${path}.p50`);
  const p95 = number(summary.p95, `${path}.p95`);
  const maximum = number(summary.maximum, `${path}.maximum`);
  if (p50 > p95 || p95 > maximum) {
    throw new ResourceBaselineError(`${path} must satisfy p50 <= p95 <= maximum`);
  }
  return {p50, p95, maximum};
}

export function validateAskTiming(raw, path) {
  const timing = objectShape(raw, path, ['wallDurationMilliseconds', 'cpuTimeMilliseconds']);
  return {
    wallDurationMilliseconds: number(timing.wallDurationMilliseconds, `${path}.wallDurationMilliseconds`),
    cpuTimeMilliseconds: number(timing.cpuTimeMilliseconds, `${path}.cpuTimeMilliseconds`),
  };
}

export function validateAskPipelineSample(raw, path) {
  const pair = objectShape(raw, path, ['schemaVersion', 'preparation', 'measurement']);
  if (integer(pair.schemaVersion, `${path}.schemaVersion`) !== 3) {
    throw new ResourceBaselineError(`${path}.schemaVersion must be 3`);
  }
  const [preparationRun, preparation] = validateAskPipelineTrace(pair.preparation, `${path}.preparation`);
  const [run, measurement] = validateAskPipelineTrace(pair.measurement, `${path}.measurement`);
  if (
    preparationRun !== run
    || canonicalJson(preparation.corpus) !== canonicalJson(measurement.corpus)
    || canonicalJson(preparation.citations) !== canonicalJson(measurement.citations)
  ) {
    throw new ResourceBaselineError(`${path} preparation must match measurement`);
  }
  return [run, {...measurement, preparation}];
}

export function validateAskPipelineTrace(raw, path) {
  const sample = objectShape(raw, path, [
    'schemaVersion',
    'run',
    'operation',
    'outcome',
    'total',
    'firstEvidence',
    'firstToken',
    'stages',
    'corpus',
    'citations',
  ]);
  if (integer(sample.schemaVersion, `${path}.schemaVersion`) !== 2) {
    throw new ResourceBaselineError(`${path}.schemaVersion must be 2`);
  }
  const run = integer(sample.run, `${path}.run`, 1);
  if (sample.operation !== 'answer') {
    throw new ResourceBaselineError(`${path}.operation must be answer`);
  }
  if (sample.outcome !== 'completed') {
    throw new ResourceBaselineError(`${path}.outcome must be completed`);
  }
  const total = validateAskTiming(sample.total, `${path}.total`);
  const firstEvidence = validateAskTiming(sample.firstEvidence, `${path}.firstEvidence`);
  const firstToken = validateAskTiming(sample.firstToken, `${path}.firstToken`);
  for (const [name, timing] of [
    ['firstEvidence', firstEvidence],
    ['firstToken', firstToken],
  ]) {
    for (const metric of ['wallDurationMilliseconds', 'cpuTimeMilliseconds']) {
      if (timing[metric] > total[metric]) {
        throw new ResourceBaselineError(`${path}.${name}.${metric} must not exceed total`);
      }
    }
  }
  for (const metric of ['wallDurationMilliseconds', 'cpuTimeMilliseconds']) {
    if (firstEvidence[metric] > firstToken[metric]) {
      throw new ResourceBaselineError(`${path}.firstEvidence must not follow firstToken`);
    }
  }
  if (!Array.isArray(sample.stages)) {
    throw new ResourceBaselineError(`${path}.stages must be an array`);
  }
  const stages = {};
  for (let index = 0; index < sample.stages.length; index += 1) {
    const stagePath = `${path}.stages[${index}]`;
    const stage = objectShape(sample.stages[index], stagePath, [
      'stage',
      'outcome',
      'wallDurationMilliseconds',
      'cpuTimeMilliseconds',
    ]);
    const identifier = enumValue(stage.stage, `${stagePath}.stage`, ASK_PIPELINE_STAGES);
    if (Object.prototype.hasOwnProperty.call(stages, identifier)) {
      throw new ResourceBaselineError(`${path} repeats Ask stage: ${identifier}`);
    }
    if (stage.outcome !== 'completed') {
      throw new ResourceBaselineError(`${stagePath}.outcome must be completed`);
    }
    stages[identifier] = {
      wallDurationMilliseconds: number(stage.wallDurationMilliseconds, `${stagePath}.wallDurationMilliseconds`),
      cpuTimeMilliseconds: number(stage.cpuTimeMilliseconds, `${stagePath}.cpuTimeMilliseconds`),
    };
  }
  const stageKeys = new Set(Object.keys(stages));
  const missingStages = [...ASK_PIPELINE_STAGES].filter((stage) => !stageKeys.has(stage)).sort(compareCodePoints);
  const extraStages = [...stageKeys].filter((stage) => !ASK_PIPELINE_STAGES.has(stage)).sort(compareCodePoints);
  if (missingStages.length > 0 || extraStages.length > 0) {
    const details = [];
    if (missingStages.length > 0) {
      details.push(`missing ${missingStages.join(', ')}`);
    }
    if (extraStages.length > 0) {
      details.push(`unexpected ${extraStages.join(', ')}`);
    }
    throw new ResourceBaselineError(`${path}.stages must be exact: ${details.join('; ')}`);
  }

  const corpus = objectShape(sample.corpus, `${path}.corpus`, [
    'generation',
    'checksum',
    'fixtureSegmentCount',
    'pendingAtSeed',
    'pendingBefore',
    'pendingAfter',
    'readyBefore',
    'readyAfter',
    'warmup',
  ]);
  const generation = safeString(corpus.generation, `${path}.corpus.generation`, PROFILE_PATTERN);
  const checksum = safeString(corpus.checksum, `${path}.corpus.checksum`, SHA256_PATTERN);
  const fixtureCount = integer(corpus.fixtureSegmentCount, `${path}.corpus.fixtureSegmentCount`, 1);
  const pendingBefore = integer(corpus.pendingBefore, `${path}.corpus.pendingBefore`);
  const pendingAtSeed = integer(corpus.pendingAtSeed, `${path}.corpus.pendingAtSeed`);
  const pendingAfter = integer(corpus.pendingAfter, `${path}.corpus.pendingAfter`);
  if (typeof corpus.readyBefore !== 'boolean' || typeof corpus.readyAfter !== 'boolean') {
    throw new ResourceBaselineError(`${path}.corpus readiness fields must be booleans`);
  }
  if (
    pendingAtSeed !== fixtureCount
    || pendingBefore !== 0
    || pendingAfter !== 0
    || !corpus.readyBefore
    || !corpus.readyAfter
    || corpus.warmup !== 'preindexed'
  ) {
    throw new ResourceBaselineError(`${path}.corpus must prove setup-only indexing and query-time readiness`);
  }

  const citations = objectShape(sample.citations, `${path}.citations`, ['count', 'digest', 'valid']);
  const citationCount = integer(citations.count, `${path}.citations.count`, 1);
  const citationDigest = safeString(citations.digest, `${path}.citations.digest`, SHA256_PATTERN);
  if (citations.valid !== true) {
    throw new ResourceBaselineError(`${path}.citations.valid must be true`);
  }

  return [
    run,
    {
      total,
      firstEvidence,
      firstToken,
      stages,
      corpus: {
        generation,
        checksum,
        fixtureSegmentCount: fixtureCount,
        warmup: 'preindexed',
      },
      citations: {
        count: citationCount,
        digest: citationDigest,
      },
    },
  ];
}

export function validateAskPipeline(raw, path) {
  const pipeline = objectShape(raw, path, ['state', 'samples']);
  const state = enumValue(pipeline.state, `${path}.state`, OBSERVATION_STATES);
  if (!Array.isArray(pipeline.samples)) {
    throw new ResourceBaselineError(`${path}.samples must be an array`);
  }
  const runs = {};
  for (let index = 0; index < pipeline.samples.length; index += 1) {
    const [run, sample] = validateAskPipelineSample(pipeline.samples[index], `${path}.samples[${index}]`);
    if (Object.prototype.hasOwnProperty.call(runs, run)) {
      throw new ResourceBaselineError(`${path} repeats run: ${run}`);
    }
    runs[run] = sample;
  }
  if (state === 'pass' && Object.keys(runs).length === 0) {
    throw new ResourceBaselineError(`${path}.samples must not be empty`);
  }
  return {state, runs};
}

export function validateWorkloadSummary(raw, path) {
  const summary = objectShape(raw, path, [
    'workloadClass',
    'kind',
    'operation',
    'outcome',
    'count',
    'durationMilliseconds',
  ]);
  const descriptor = workloadDescriptor(
    {
      workloadClass: summary.workloadClass,
      kind: summary.kind,
      operation: summary.operation,
    },
    path,
  );
  const outcome = enumValue(summary.outcome, `${path}.outcome`, WORKLOAD_OUTCOMES);
  const count = integer(summary.count, `${path}.count`, 1);
  const duration = validateDurationSummary(summary.durationMilliseconds, `${path}.durationMilliseconds`);
  return [descriptor, outcome, count, duration];
}

export function validateSample(raw, path) {
  const sample = objectShape(raw, path, [
    'run',
    'wallDurationMilliseconds',
    'cpuTimeMilliseconds',
    'peakPhysicalFootprintBytes',
    'energyNanojoules',
    'diskReadBytes',
    'diskWrittenBytes',
    'minimumAvailableDiskBytes',
    'maximumThermalState',
    'powerSource',
    'lowPowerModeEnabled',
    'workloads',
  ]);
  const run = integer(sample.run, `${path}.run`, 1);
  const metrics = {
    wallDurationMilliseconds: number(sample.wallDurationMilliseconds, `${path}.wallDurationMilliseconds`),
    cpuTimeMilliseconds: number(sample.cpuTimeMilliseconds, `${path}.cpuTimeMilliseconds`),
    peakPhysicalFootprintBytes: integer(sample.peakPhysicalFootprintBytes, `${path}.peakPhysicalFootprintBytes`),
    energyNanojoules: integer(sample.energyNanojoules, `${path}.energyNanojoules`),
    diskReadBytes: integer(sample.diskReadBytes, `${path}.diskReadBytes`),
    diskWrittenBytes: integer(sample.diskWrittenBytes, `${path}.diskWrittenBytes`),
    minimumAvailableDiskBytes: integer(sample.minimumAvailableDiskBytes, `${path}.minimumAvailableDiskBytes`),
    maximumThermalState: enumValue(sample.maximumThermalState, `${path}.maximumThermalState`, THERMAL_STATES),
    powerSource: enumValue(sample.powerSource, `${path}.powerSource`, POWER_SOURCES),
  };
  if (typeof sample.lowPowerModeEnabled !== 'boolean') {
    throw new ResourceBaselineError(`${path}.lowPowerModeEnabled must be a boolean`);
  }
  metrics.lowPowerModeEnabled = sample.lowPowerModeEnabled;
  if (!Array.isArray(sample.workloads)) {
    throw new ResourceBaselineError(`${path}.workloads must be an array`);
  }
  if (sample.workloads.length > 200) {
    throw new ResourceBaselineError(`${path}.workloads exceeds the 200-item limit`);
  }
  const workloads = {};
  for (let index = 0; index < sample.workloads.length; index += 1) {
    const workloadPath = `${path}.workloads[${index}]`;
    const [descriptor, outcome, count, duration] = validateWorkloadSummary(sample.workloads[index], workloadPath);
    const key = [...descriptor, outcome].join('/');
    if (Object.prototype.hasOwnProperty.call(workloads, key)) {
      throw new ResourceBaselineError(`${path} repeats workload summary: ${key}`);
    }
    workloads[key] = {
      count,
      durationMilliseconds: duration,
    };
  }
  return [run, metrics, workloads];
}

export function validateScenario(raw, path, contract) {
  const scenario = objectShape(raw, path, ['id', 'state', 'samples']);
  const identifier = safeString(scenario.id, `${path}.id`, PROFILE_PATTERN);
  if (!Object.prototype.hasOwnProperty.call(contract.scenarios, identifier)) {
    throw new ResourceBaselineError(`${path}.id is not in the contract`);
  }
  const state = enumValue(scenario.state, `${path}.state`, OBSERVATION_STATES);
  if (!Array.isArray(scenario.samples)) {
    throw new ResourceBaselineError(`${path}.samples must be an array`);
  }
  const runs = {};
  for (let index = 0; index < scenario.samples.length; index += 1) {
    const [run, metrics, workloads] = validateSample(scenario.samples[index], `${path}.samples[${index}]`);
    if (Object.prototype.hasOwnProperty.call(runs, run)) {
      throw new ResourceBaselineError(`${path} repeats run: ${run}`);
    }
    runs[run] = {metrics, workloads};
  }
  if (state === 'pass') {
    const required = contract.scenarios[identifier];
    for (const runKey of sortedNumericKeys(runs)) {
      const sample = runs[runKey];
      const descriptors = new Set(
        Object.keys(sample.workloads).map((key) => key.split('/').slice(0, 3).join('/')),
      );
      const missing = required
        .filter((descriptor) => !descriptors.has(descriptor.join('/')))
        .sort(compareTuples);
      if (missing.length > 0) {
        const rendered = missing.map((value) => value.join('/')).join(', ');
        throw new ResourceBaselineError(`${path}.samples run ${runKey} is missing workloads: ${rendered}`);
      }
    }
  }
  return [identifier, state, runs];
}

export function validateReceipt(document, contract, label) {
  const receipt = objectShape(
    document,
    label,
    [
      'schemaVersion',
      'kind',
      'collectedAt',
      'build',
      'host',
      'toolchain',
      'recordingInput',
      'preparations',
      'scenarios',
    ],
    ['askPipeline'],
  );
  if (integer(receipt.schemaVersion, `${label}.schemaVersion`) !== SCHEMA_VERSION) {
    throw new ResourceBaselineError(`${label}.schemaVersion must be ${SCHEMA_VERSION}`);
  }
  if (receipt.kind !== 'resource-baseline') {
    throw new ResourceBaselineError(`${label}.kind must be resource-baseline`);
  }
  timestamp(receipt.collectedAt, `${label}.collectedAt`);
  const build = validateBuild(receipt.build, `${label}.build`);
  const host = validateHost(receipt.host, `${label}.host`, contract);
  const toolchain = validateToolchain(receipt.toolchain, `${label}.toolchain`);
  const recordingInput = validateRecordingInput(receipt.recordingInput, `${label}.recordingInput`);
  if (canonicalJson(recordingInput) !== canonicalJson(contract.recordingInput)) {
    throw new ResourceBaselineError(`${label}.recordingInput does not match the contract`);
  }
  const preparations = validatePreparations(receipt.preparations, `${label}.preparations`, contract);
  if (!Array.isArray(receipt.scenarios)) {
    throw new ResourceBaselineError(`${label}.scenarios must be an array`);
  }
  const scenarios = {};
  for (let index = 0; index < receipt.scenarios.length; index += 1) {
    const [identifier, state, runs] = validateScenario(
      receipt.scenarios[index],
      `${label}.scenarios[${index}]`,
      contract,
    );
    if (Object.prototype.hasOwnProperty.call(scenarios, identifier)) {
      throw new ResourceBaselineError(`${label} repeats scenario: ${identifier}`);
    }
    scenarios[identifier] = {state, runs};
  }
  let askPipeline = null;
  if (Object.prototype.hasOwnProperty.call(receipt, 'askPipeline')) {
    askPipeline = validateAskPipeline(receipt.askPipeline, `${label}.askPipeline`);
  }
  const askScenario = scenarios.ask;
  if (askScenario !== undefined && askScenario.state === 'pass') {
    if (askPipeline === null) {
      throw new ResourceBaselineError(`${label}.askPipeline is required for a passing Ask scenario`);
    }
    if (!sameRunKeys(askScenario.runs, askPipeline.runs)) {
      throw new ResourceBaselineError(`${label}.askPipeline runs must match Ask resource runs`);
    }
  }
  return {
    build: {...build},
    host: {...host},
    toolchain: {...toolchain},
    recordingInput,
    preparations,
    scenarios,
    askPipeline,
  };
}

export function nearestRank(values, percentile) {
  if (values.length === 0) {
    return null;
  }
  const ordered = [...values].sort((left, right) => left - right);
  const rank = Math.max(1, Math.ceil(percentile * ordered.length));
  return ordered[rank - 1];
}

function arrayMax(values) {
  let best = values[0];
  for (let index = 1; index < values.length; index += 1) {
    if (values[index] > best) {
      best = values[index];
    }
  }
  return best;
}

function arrayMin(values) {
  let best = values[0];
  for (let index = 1; index < values.length; index += 1) {
    if (values[index] < best) {
      best = values[index];
    }
  }
  return best;
}

export function summarizeRuns(runs) {
  const samples = sortedNumericKeys(runs).map((key) => runs[key].metrics);
  const numericMetrics = [
    'wallDurationMilliseconds',
    'cpuTimeMilliseconds',
    'peakPhysicalFootprintBytes',
    'energyNanojoules',
    'diskReadBytes',
    'diskWrittenBytes',
  ];
  const summary = {};
  for (const metric of numericMetrics) {
    const values = samples.map((sample) => sample[metric]);
    summary[metric] = {
      p50: nearestRank(values, 0.50),
      p95: nearestRank(values, 0.95),
      maximum: arrayMax(values),
    };
  }
  summary.minimumAvailableDiskBytes = arrayMin(samples.map((sample) => sample.minimumAvailableDiskBytes));
  let maxThermal = samples[0].maximumThermalState;
  for (let index = 1; index < samples.length; index += 1) {
    const candidate = samples[index].maximumThermalState;
    if (THERMAL_STATES[candidate] > THERMAL_STATES[maxThermal]) {
      maxThermal = candidate;
    }
  }
  summary.maximumThermalState = maxThermal;
  summary.powerSources = [...new Set(samples.map((sample) => sample.powerSource))].sort(compareCodePoints);
  summary.lowPowerModeObserved = samples.some((sample) => sample.lowPowerModeEnabled);
  return summary;
}

export function summarizeAskTimings(values) {
  const result = {};
  for (const metric of ['wallDurationMilliseconds', 'cpuTimeMilliseconds']) {
    const series = values.map((value) => value[metric]);
    result[metric] = {
      p50: nearestRank(series, 0.50),
      p95: nearestRank(series, 0.95),
      maximum: arrayMax(series),
    };
  }
  return result;
}

export function summarizeAskPipeline(runs) {
  const samples = sortedNumericKeys(runs).map((key) => runs[key]);
  const generation = samples.map((sample) => ({
    wallDurationMilliseconds: sample.firstToken.wallDurationMilliseconds - sample.firstEvidence.wallDurationMilliseconds,
    cpuTimeMilliseconds: sample.firstToken.cpuTimeMilliseconds - sample.firstEvidence.cpuTimeMilliseconds,
  }));
  const stages = {};
  for (const stage of [...ASK_PIPELINE_STAGES].sort(compareCodePoints)) {
    stages[stage] = summarizeAskTimings(samples.map((sample) => sample.stages[stage]));
  }
  return {
    total: summarizeAskTimings(samples.map((sample) => sample.total)),
    // Retain first-use timing without mixing it into the steady-workload
    // stability verdict. No cold-start latency SLO is invented here.
    preparation: summarizeAskTimings(samples.map((sample) => sample.preparation.total)),
    firstEvidence: summarizeAskTimings(samples.map((sample) => sample.firstEvidence)),
    firstToken: summarizeAskTimings(samples.map((sample) => sample.firstToken)),
    generation: summarizeAskTimings(generation),
    stages,
  };
}

export function timingIsStable(metrics, maximumRatio, minimumBlockingDelta) {
  for (const metric of ['wallDurationMilliseconds', 'cpuTimeMilliseconds']) {
    const p50 = metrics[metric].p50;
    const p95 = metrics[metric].p95;
    if (p95 - p50 < minimumBlockingDelta) {
      continue;
    }
    if (p50 === 0) {
      if (p95 > 0) {
        return false;
      }
    } else if (p95 / p50 > maximumRatio) {
      return false;
    }
  }
  return true;
}

export function askPipelineRow(
  profileId,
  pipeline,
  minimumSamples,
  maximumTimingRatio,
  minimumBlockingTimingDelta,
) {
  if (pipeline === null || pipeline === undefined) {
    return {
      profile: profileId,
      state: 'missing',
      sampleCount: 0,
      corpus: null,
      citations: null,
      metrics: null,
    };
  }
  const runs = pipeline.runs;
  const runValues = Object.values(runs);
  const corpusValues = new Set(runValues.map((run) => canonicalJson(run.corpus)));
  if (corpusValues.size !== 1) {
    throw new ResourceBaselineError(`Ask pipeline corpus is inconsistent for profile ${profileId}`);
  }
  const citationValues = new Set(
    runValues.map((run) => JSON.stringify([run.citations.count, run.citations.digest])),
  );
  if (citationValues.size !== 1) {
    throw new ResourceBaselineError(`Ask pipeline citations are nondeterministic for profile ${profileId}`);
  }
  const sampleCount = runValues.length;
  const metrics = sampleCount > 0 ? summarizeAskPipeline(runs) : null;
  let state = pipeline.state;
  if (state === 'pass' && sampleCount < minimumSamples) {
    state = 'incomplete';
  } else if (state === 'pass' && metrics !== null) {
    const timingGroups = [
      metrics.total,
      metrics.firstEvidence,
      metrics.firstToken,
      metrics.generation,
      ...Object.values(metrics.stages),
    ];
    if (timingGroups.some((group) => !timingIsStable(group, maximumTimingRatio, minimumBlockingTimingDelta))) {
      state = 'unstable';
    }
  }
  const corpus = runValues.length > 0 ? {...runValues[0].corpus} : null;
  const citations = runValues.length > 0
    ? {
      count: runValues[0].citations.count,
      digest: runValues[0].citations.digest,
      valid: true,
    }
    : null;
  return {
    profile: profileId,
    state,
    sampleCount,
    corpus,
    citations,
    metrics,
  };
}

export function scenarioRow(
  profileId,
  scenarioId,
  scenario,
  minimumSamples,
  maximumTimingRatio,
  minimumBlockingTimingDelta,
) {
  if (scenario === null || scenario === undefined) {
    return {
      profile: profileId,
      scenario: scenarioId,
      state: 'missing',
      sampleCount: 0,
      metrics: null,
    };
  }
  let state = scenario.state;
  const sampleCount = Object.keys(scenario.runs).length;
  const metrics = sampleCount > 0 ? summarizeRuns(scenario.runs) : null;
  if (state === 'pass' && sampleCount < minimumSamples) {
    state = 'incomplete';
  } else if (
    state === 'pass'
    && metrics !== null
    && !timingIsStable(metrics, maximumTimingRatio, minimumBlockingTimingDelta)
  ) {
    state = 'unstable';
  }
  return {
    profile: profileId,
    scenario: scenarioId,
    state,
    sampleCount,
    metrics,
  };
}

export function expectedBuild(args) {
  return {
    version: safeString(args.version, '--version', VERSION_PATTERN),
    build: safeString(args.build, '--build', BUILD_PATTERN),
    commit: safeString(args.commit, '--commit', COMMIT_PATTERN),
    configuration: 'release',
  };
}

export function commandOutput(command, label) {
  const result = spawnSync(command[0], command.slice(1), {
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  if (result.error || result.status !== 0) {
    throw new ResourceBaselineError(`could not detect ${label}`);
  }
  const value = (result.stdout ?? '').trim();
  if (!value) {
    throw new ResourceBaselineError(`could not detect ${label}`);
  }
  return value;
}

export function detectMachineMetadata(profileId, contract, options = {}) {
  const system = options.system ?? (osPlatform() === 'darwin' ? 'Darwin' : osPlatform());
  const architecture = options.machine ?? osMachine();
  const runCommandOutput = options.commandOutput ?? commandOutput;

  if (system !== 'Darwin') {
    throw new ResourceBaselineError('resource receipts require macOS');
  }
  const osVersion = runCommandOutput(['sw_vers', '-productVersion'], 'macOS version');
  const osBuild = runCommandOutput(['sw_vers', '-buildVersion'], 'macOS build');
  const physicalMemory = runCommandOutput(['sysctl', '-n', 'hw.memsize'], 'physical memory');
  const hardwareModel = runCommandOutput(['sysctl', '-n', 'hw.model'], 'hardware model');
  const xcodeLines = runCommandOutput(['xcodebuild', '-version'], 'Xcode version').split(/\r?\n/);
  if (xcodeLines.length !== 2 || !xcodeLines[0].startsWith('Xcode ')) {
    throw new ResourceBaselineError('could not parse Xcode version');
  }
  if (!xcodeLines[1].startsWith('Build version ')) {
    throw new ResourceBaselineError('could not parse Xcode build');
  }
  const swiftOutput = runCommandOutput(['swift', '--version'], 'Swift version');
  const swiftMatch = SWIFT_VERSION_PATTERN.exec(swiftOutput);
  if (!swiftMatch) {
    throw new ResourceBaselineError('could not parse Swift version');
  }
  if (!/^[+-]?\d+$/.test(physicalMemory)) {
    throw new ResourceBaselineError('could not parse physical memory');
  }
  const physicalMemoryBytes = Number(physicalMemory);
  if (!Number.isSafeInteger(physicalMemoryBytes)) {
    throw new ResourceBaselineError('could not parse physical memory');
  }
  const host = {
    profile: profileId,
    osVersion,
    osBuild,
    architecture,
    physicalMemoryBytes,
    hardwareModel,
  };
  const toolchain = {
    xcodeVersion: xcodeLines[0].slice('Xcode '.length).trim(),
    xcodeBuild: xcodeLines[1].slice('Build version '.length).trim(),
    swiftVersion: swiftMatch[1],
  };
  validateHost(host, 'detected host', contract);
  validateToolchain(toolchain, 'detected toolchain');
  return [host, toolchain];
}

export function splitSampleAssignment(value) {
  const raw = String(value);
  const separator = raw.indexOf('=');
  if (separator < 0 || separator === raw.length - 1) {
    throw new ResourceBaselineError('--sample must use the form scenario=/path/to/sample.json');
  }
  const scenarioId = safeString(raw.slice(0, separator), '--sample scenario', PROFILE_PATTERN);
  const rawPath = raw.slice(separator + 1);
  return [scenarioId, rawPath];
}

export function validatePreparationMarker(filePath, identifier, contract) {
  const expected = contract.preparations[identifier];
  if (!expected) {
    throw new ResourceBaselineError(`--preparation id is not in the contract: ${identifier}`);
  }
  const markerPath = expandHome(filePath);
  let metadata;
  try {
    metadata = lstatSync(markerPath);
  } catch {
    throw new ResourceBaselineError(`resource preparation marker not found: ${markerPath}`);
  }
  if (!metadata.isFile() || metadata.isSymbolicLink()) {
    throw new ResourceBaselineError(`resource preparation marker must be a regular file: ${identifier}`);
  }
  if (typeof process.getuid === 'function' && metadata.uid !== process.getuid()) {
    throw new ResourceBaselineError(`resource preparation marker must be owner-created: ${identifier}`);
  }
  if ((metadata.mode & 0o7777) !== 0o600) {
    throw new ResourceBaselineError(`resource preparation marker must use mode 0600: ${identifier}`);
  }
  let marker;
  try {
    marker = UTF8_DECODER.decode(readFileSync(markerPath));
  } catch {
    throw new ResourceBaselineError(`resource preparation marker is unreadable: ${identifier}`);
  }
  if (marker !== expected.marker) {
    throw new ResourceBaselineError(`resource preparation marker is invalid: ${identifier}`);
  }
  return {
    id: identifier,
    generation: expected.generation,
    state: 'completed',
  };
}

export function assembleNamespace(args, options = {}) {
  const detectMetadata = options.detectMachineMetadata ?? detectMachineMetadata;
  const contract = validateContract(loadJson(args.contract, 'resource contract'));
  const build = expectedBuild(args);
  const profile = safeString(args.profile, '--profile', PROFILE_PATTERN);
  if (!Object.prototype.hasOwnProperty.call(contract.profiles, profile)) {
    throw new ResourceBaselineError('--profile is not in the resource contract');
  }
  if (!args.sample || args.sample.length === 0) {
    throw new ResourceBaselineError('at least one --sample is required');
  }
  const preparationRows = {};
  for (const assignment of args.preparation ?? []) {
    const [identifier, markerPath] = splitSampleAssignment(assignment);
    if (Object.prototype.hasOwnProperty.call(preparationRows, identifier)) {
      throw new ResourceBaselineError(`resource preparations repeat id: ${identifier}`);
    }
    preparationRows[identifier] = validatePreparationMarker(markerPath, identifier, contract);
  }
  const expectedPrepKeys = Object.keys(contract.preparations).sort(compareCodePoints);
  if (Object.keys(preparationRows).sort(compareCodePoints).join(',') !== expectedPrepKeys.join(',')) {
    throw new ResourceBaselineError('resource preparations must cover every contracted id');
  }

  const samplesByScenario = {};
  for (let index = 0; index < args.sample.length; index += 1) {
    const [scenario, samplePath] = splitSampleAssignment(args.sample[index]);
    if (!Object.prototype.hasOwnProperty.call(contract.scenarios, scenario)) {
      throw new ResourceBaselineError(`--sample scenario is not in the contract: ${scenario}`);
    }
    const rawSample = loadJson(samplePath, `resource sample ${index + 1}`);
    const [run] = validateSample(rawSample, `resource sample ${index + 1}`);
    if (!Object.prototype.hasOwnProperty.call(samplesByScenario, scenario)) {
      samplesByScenario[scenario] = {};
    }
    const scenarioSamples = samplesByScenario[scenario];
    if (Object.prototype.hasOwnProperty.call(scenarioSamples, run)) {
      throw new ResourceBaselineError(`resource samples repeat ${scenario} run: ${run}`);
    }
    scenarioSamples[run] = rawSample;
  }

  const askPipelineSamples = {};
  const rawAskPipelinePaths = args.askPipelineSample ?? [];
  for (let index = 0; index < rawAskPipelinePaths.length; index += 1) {
    const rawSample = loadJson(rawAskPipelinePaths[index], `Ask pipeline sample ${index + 1}`);
    const [run] = validateAskPipelineSample(rawSample, `Ask pipeline sample ${index + 1}`);
    if (Object.prototype.hasOwnProperty.call(askPipelineSamples, run)) {
      throw new ResourceBaselineError(`Ask pipeline samples repeat run: ${run}`);
    }
    askPipelineSamples[run] = rawSample;
  }
  const askResourceSamples = samplesByScenario.ask ?? {};
  if (!sameRunKeys(askResourceSamples, askPipelineSamples)) {
    throw new ResourceBaselineError('Ask pipeline samples must match Ask resource sample runs');
  }

  const [host, toolchain] = detectMetadata(profile, contract);
  const receipt = {
    schemaVersion: SCHEMA_VERSION,
    kind: 'resource-baseline',
    collectedAt: utcNow(),
    build,
    host,
    toolchain,
    recordingInput: contract.recordingInput,
    preparations: Object.keys(preparationRows)
      .sort(compareCodePoints)
      .map((identifier) => preparationRows[identifier]),
    scenarios: Object.keys(samplesByScenario)
      .sort(compareCodePoints)
      .map((scenario) => ({
        id: scenario,
        state: 'pass',
        samples: sortedNumericKeys(samplesByScenario[scenario]).map((run) => samplesByScenario[scenario][run]),
      })),
  };
  if (Object.keys(askPipelineSamples).length > 0) {
    receipt.askPipeline = {
      state: 'pass',
      samples: sortedNumericKeys(askPipelineSamples).map((run) => askPipelineSamples[run]),
    };
  }
  validateReceipt(receipt, contract, 'assembled resource receipt');
  writeJson(expandHome(args.output), receipt);
  return 0;
}

export function renderMarkdown(scorecard) {
  const {build} = scorecard;
  const lines = [
    '# Portavoz resource baseline',
    '',
    `- Outcome: **${scorecard.outcome.toUpperCase()}**`,
    `- Version/build: \`${build.version} (${build.build})\``,
    `- Commit: \`${build.commit}\``,
    '- Recording input: '
      + `\`${scorecard.recordingInput.generation}\` at `
      + `${scorecard.recordingInput.sampleRate} Hz / `
      + `${scorecard.recordingInput.chunkFrames} frames`,
    '- Runtime preparations: '
      + scorecard.preparations.map((item) => `\`${item.id}:${item.generation}\``).join(', '),
    `- Minimum stable samples: \`${scorecard.minimumStableSamples}\``,
    '- Minimum blocking timing delta: '
      + `\`${formatFixed(scorecard.minimumBlockingTimingDeltaMilliseconds, 0)} ms\``,
    '- Maximum timing p95/p50 ratio: '
      + `\`${formatFixed(scorecard.maximumTimingP95ToP50Ratio, 2)}\``,
    '',
    '| Profile | Scenario | State | Samples | Wall p50/p95 | Peak footprint | Energy p50/p95 | Thermal |',
    '| --- | --- | --- | ---: | ---: | ---: | ---: | --- |',
  ];
  for (const row of scorecard.measurements) {
    const {metrics} = row;
    let wall;
    let peak;
    let energy;
    let thermal;
    if (metrics === null) {
      wall = '—';
      peak = '—';
      energy = '—';
      thermal = '—';
    } else {
      const wallMetric = metrics.wallDurationMilliseconds;
      const footprint = metrics.peakPhysicalFootprintBytes;
      const energyMetric = metrics.energyNanojoules;
      wall = `${formatFixed(wallMetric.p50, 0)}/${formatFixed(wallMetric.p95, 0)} ms`;
      peak = `${formatFixed(footprint.maximum / 1_048_576, 0)} MiB`;
      energy = `${formatFixed(energyMetric.p50 / 1_000_000, 2)}/${formatFixed(energyMetric.p95 / 1_000_000, 2)} mJ`;
      thermal = metrics.maximumThermalState;
    }
    lines.push(
      `| \`${row.profile}\` | \`${row.scenario}\` | `
      + `**${row.state}** | ${row.sampleCount} | ${wall} | `
      + `${peak} | ${energy} | ${thermal} |`,
    );
  }
  lines.push(
    '',
    '## Ask pipeline',
    '',
    'Time to first evidence is reported separately from the subsequent '
      + 'answer-generation interval. Every value is p50/p95 wall time with '
      + 'process CPU in parentheses. Preparation is the retained first-use answer; '
      + 'steady total measures a fresh answer after exactly one preparation.',
    '',
    '| Profile | State | Samples | Preparation | Steady total | First evidence | Generation | Corpus | Citations |',
    '| --- | --- | ---: | ---: | ---: | ---: | ---: | --- | --- |',
  );
  const renderTiming = (timing) => {
    const wall = timing.wallDurationMilliseconds;
    const cpu = timing.cpuTimeMilliseconds;
    return (
      `${formatFixed(wall.p50, 0)}/${formatFixed(wall.p95, 0)} ms `
      + `(${formatFixed(cpu.p50, 0)}/${formatFixed(cpu.p95, 0)} CPU ms)`
    );
  };
  for (const row of scorecard.askPipelineMeasurements) {
    const {metrics} = row;
    let preparation;
    let total;
    let evidence;
    let generation;
    let corpus;
    let citations;
    if (metrics === null) {
      preparation = '—';
      total = '—';
      evidence = '—';
      generation = '—';
      corpus = '—';
      citations = '—';
    } else {
      preparation = renderTiming(metrics.preparation);
      total = renderTiming(metrics.total);
      evidence = renderTiming(metrics.firstEvidence);
      generation = renderTiming(metrics.generation);
      corpus = `\`${row.corpus.generation}\` / \`${row.corpus.checksum}\``;
      citations = `${row.citations.count} / \`${row.citations.digest}\``;
    }
    lines.push(
      `| \`${row.profile}\` | **${row.state}** | `
      + `${row.sampleCount} | ${preparation} | ${total} | ${evidence} | ${generation} | `
      + `${corpus} | ${citations} |`,
    );
  }
  lines.push(
    '',
    '| Profile | Stage | Wall p50/p95 | CPU p50/p95 |',
    '| --- | --- | ---: | ---: |',
  );
  for (const row of scorecard.askPipelineMeasurements) {
    if (row.metrics === null) {
      continue;
    }
    for (const [stage, timing] of Object.entries(row.metrics.stages)) {
      const wall = timing.wallDurationMilliseconds;
      const cpu = timing.cpuTimeMilliseconds;
      lines.push(
        `| \`${row.profile}\` | \`${stage}\` | `
        + `${formatFixed(wall.p50, 0)}/${formatFixed(wall.p95, 0)} ms | `
        + `${formatFixed(cpu.p50, 0)}/${formatFixed(cpu.p95, 0)} ms |`,
      );
    }
  }
  lines.push(
    '',
    'This scorecard proves measurement completeness only. It does not set '
      + 'resource budgets or authorize admission, eviction, or scheduling policy.',
    '',
  );
  return lines.join('\n');
}

export function evaluateNamespace(args) {
  const contract = validateContract(loadJson(args.contract, 'resource contract'));
  const build = expectedBuild(args);
  const receipts = {};
  const profileMetadata = [];
  const receiptPaths = args.receipt ?? [];
  for (let index = 0; index < receiptPaths.length; index += 1) {
    const label = `resource receipt ${index + 1}`;
    const receipt = validateReceipt(loadJson(receiptPaths[index], label), contract, label);
    const {profile} = receipt.host;
    if (Object.prototype.hasOwnProperty.call(receipts, profile)) {
      throw new ResourceBaselineError(`resource evidence repeats profile: ${profile}`);
    }
    if (canonicalJson(receipt.build) !== canonicalJson(build)) {
      throw new ResourceBaselineError(`resource receipt for ${profile} does not match requested build`);
    }
    receipts[profile] = receipt;
    profileMetadata.push({
      profile,
      hardwareModel: receipt.host.hardwareModel,
      physicalMemoryBytes: receipt.host.physicalMemoryBytes,
      osVersion: receipt.host.osVersion,
      osBuild: receipt.host.osBuild,
      toolchain: receipt.toolchain,
    });
  }

  const measurements = [];
  const askPipelineMeasurements = [];
  for (const profile of Object.keys(contract.profiles)) {
    const receipt = receipts[profile] ?? null;
    const scenarios = receipt !== null ? receipt.scenarios : {};
    for (const scenario of Object.keys(contract.scenarios)) {
      measurements.push(
        scenarioRow(
          profile,
          scenario,
          scenarios[scenario] ?? null,
          contract.minimumSamples,
          contract.maximumTimingRatio,
          contract.minimumBlockingTimingDelta,
        ),
      );
    }
    askPipelineMeasurements.push(
      askPipelineRow(
        profile,
        receipt !== null ? receipt.askPipeline : null,
        contract.minimumSamples,
        contract.maximumTimingRatio,
        contract.minimumBlockingTimingDelta,
      ),
    );
  }

  const comparableAsk = askPipelineMeasurements.filter((row) => row.corpus !== null && row.citations !== null);
  const corpusIdentities = new Set(
    comparableAsk.map((row) =>
      JSON.stringify([
        row.corpus.generation,
        row.corpus.checksum,
        row.corpus.fixtureSegmentCount,
        row.corpus.warmup,
      ])),
  );
  if (corpusIdentities.size > 1) {
    throw new ResourceBaselineError('Ask pipeline corpus is not comparable across profiles');
  }
  const citationIdentities = new Set(
    comparableAsk.map((row) => JSON.stringify([row.citations.count, row.citations.digest])),
  );
  if (citationIdentities.size > 1) {
    throw new ResourceBaselineError('Ask pipeline citations are nondeterministic across profiles');
  }

  const outcome =
    measurements.every((row) => row.state === 'pass')
    && askPipelineMeasurements.every((row) => row.state === 'pass')
      ? 'pass'
      : 'blocked';

  const scorecard = {
    schemaVersion: SCHEMA_VERSION,
    kind: 'resource-baseline-scorecard',
    generatedAt: utcNow(),
    build,
    outcome,
    recordingInput: contract.recordingInput,
    preparations: Object.keys(contract.preparations)
      .sort(compareCodePoints)
      .map((identifier) => ({
        id: identifier,
        generation: contract.preparations[identifier].generation,
      })),
    minimumStableSamples: contract.minimumSamples,
    minimumBlockingTimingDeltaMilliseconds: contract.minimumBlockingTimingDelta,
    maximumTimingP95ToP50Ratio: contract.maximumTimingRatio,
    profiles: [...profileMetadata].sort((left, right) => compareCodePoints(left.profile, right.profile)),
    measurements,
    askPipelineMeasurements,
  };
  const output = expandHome(args.output);
  writeJson(join(output, 'resource-baseline.json'), scorecard);
  writeText(join(output, 'resource-baseline.md'), renderMarkdown(scorecard));
  return outcome === 'pass' ? 0 : 1;
}

export function parseArgs(argv) {
  if (!Array.isArray(argv) || argv.length === 0) {
    throw new ResourceBaselineError('command is required (assemble, evaluate)');
  }
  const [command, ...rest] = argv;
  if (command !== 'assemble' && command !== 'evaluate') {
    throw new ResourceBaselineError(`unsupported command: ${command}`);
  }
  const singleFlags = command === 'assemble'
    ? {
      '--version': 'version',
      '--build': 'build',
      '--commit': 'commit',
      '--profile': 'profile',
      '--contract': 'contract',
      '--output': 'output',
    }
    : {
      '--version': 'version',
      '--build': 'build',
      '--commit': 'commit',
      '--contract': 'contract',
      '--output': 'output',
    };
  const repeatFlags = command === 'assemble'
    ? {
      '--preparation': 'preparation',
      '--sample': 'sample',
      '--ask-pipeline-sample': 'askPipelineSample',
    }
    : {
      '--receipt': 'receipt',
    };
  const parsed = command === 'assemble'
    ? {
      command,
      version: null,
      build: null,
      commit: null,
      profile: null,
      contract: DEFAULT_CONTRACT,
      preparation: [],
      sample: [],
      askPipelineSample: [],
      output: null,
    }
    : {
      command,
      version: null,
      build: null,
      commit: null,
      contract: DEFAULT_CONTRACT,
      receipt: [],
      output: null,
    };

  for (let index = 0; index < rest.length; index += 1) {
    const token = rest[index];
    let flag = token;
    let inlineValue = null;
    if (token.startsWith('--') && token.includes('=')) {
      const splitIndex = token.indexOf('=');
      flag = token.slice(0, splitIndex);
      inlineValue = token.slice(splitIndex + 1);
    }
    const consumeValue = () => {
      if (inlineValue !== null) {
        return inlineValue;
      }
      if (index + 1 >= rest.length) {
        throw new ResourceBaselineError(`option ${flag} requires a value`);
      }
      index += 1;
      return rest[index];
    };
    if (Object.prototype.hasOwnProperty.call(singleFlags, flag)) {
      parsed[singleFlags[flag]] = consumeValue();
    } else if (Object.prototype.hasOwnProperty.call(repeatFlags, flag)) {
      parsed[repeatFlags[flag]].push(consumeValue());
    } else {
      throw new ResourceBaselineError(`unrecognized argument: ${token}`);
    }
  }

  const requiredFields = command === 'assemble'
    ? ['version', 'build', 'commit', 'profile', 'output']
    : ['version', 'build', 'commit', 'output'];
  for (const field of requiredFields) {
    if (parsed[field] === null) {
      throw new ResourceBaselineError(`missing required option: --${field}`);
    }
  }
  return parsed;
}

export function mainFromArgs(argv, options = {}) {
  const namespace = parseArgs(argv);
  if (namespace.command === 'assemble') {
    return assembleNamespace(namespace, options);
  }
  if (namespace.command === 'evaluate') {
    return evaluateNamespace(namespace);
  }
  throw new ResourceBaselineError(`unsupported command: ${namespace.command}`);
}

export function main(argv = process.argv.slice(2), options = {}) {
  const stderr = options.stderr ?? process.stderr;
  try {
    return mainFromArgs(argv, options);
  } catch (error) {
    if (error instanceof ResourceBaselineError) {
      stderr.write(`resource baseline error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
