// Shared resource-baseline contract loader and validator.

import {readFileSync, statSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {expandHome} from './private_research_baseline.mjs';
import {compareCodePoints, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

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

export const PROFILE_PATTERN = /^[a-z0-9][a-z0-9-]{0,39}$/;

export class ResourceBaselineError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ResourceBaselineError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

export function objectShape(value, path, required, optional = []) {
  if (!isPlainObject(value)) {
    throw new ResourceBaselineError(`${path} must be an object`);
  }
  const requiredSet = new Set(required);
  const allowedSet = new Set([...required, ...optional]);
  const keys = Object.keys(value);
  const keySet = new Set(keys);
  const missing = [...requiredSet].filter(key => !keySet.has(key)).sort(compareCodePoints);
  const extra = keys.filter(key => !allowedSet.has(key)).sort(compareCodePoints);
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
    text = new TextDecoder('utf-8', {fatal: true, ignoreBOM: true}).decode(readFileSync(expanded));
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

export function workloadDescriptor(raw, path) {
  const descriptor = objectShape(raw, path, ['workloadClass', 'kind', 'operation']);
  const workloadClass = enumValue(descriptor.workloadClass, `${path}.workloadClass`, WORKLOAD_CLASSES);
  const kind = enumValue(descriptor.kind, `${path}.kind`, WORKLOAD_KINDS);
  const operation = enumValue(descriptor.operation, `${path}.operation`, WORKLOAD_OPERATIONS);
  return [workloadClass, kind, operation];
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
