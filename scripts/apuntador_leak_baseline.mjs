#!/usr/bin/env node
// Validate content-free, real-app Apuntador leak evidence.

import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {
  chmodSync,
  closeSync,
  constants,
  fsyncSync,
  linkSync,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import {machine} from 'node:os';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';
import * as liveAssistValidation from './live_assist_validation.mjs';
import * as resourceBaseline from './resource_baseline.mjs';
import {
  canonicalJson,
  compareCodePoints,
  DuplicateJsonKeyError,
  parseStrictJson,
} from './strict_json.mjs';

export const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(ROOT, 'docs', 'evidence', 'apuntador-leak-baseline.json');
export const SCHEMA_VERSION = 3;
export const EXPECTED_ITERATIONS = Object.freeze({
  'live-assist-released': 100,
  'live-assist-bundled-question': 100,
  ask: 10,
  'semantic-indexing': 10,
});
export const CONTRACT_KIND = 'apuntador-leak-baseline-contract';
export const FRAGMENT_KIND = 'apuntador-leak-observation';
export const RECEIPT_KIND = 'apuntador-leak-baseline';
export const COMMIT = /^[0-9a-f]{40}$/;
export const SHA256 = /^[0-9a-f]{64}$/;
export const SAFE_ID = /^[A-Za-z0-9][A-Za-z0-9._+-]{0,95}$/;
export const LEAK_SUMMARY = /\b([0-9]+) leaks? for ([0-9]+) total leaked bytes\b/i;
export const FORBIDDEN_LOG_MARKERS = Object.freeze([
  '[fatal]',
  'Library not loaded:',
  'Segmentation fault',
  'Abort trap',
  'Trace/BPT trap',
]);
export const EXPECTED_SCENARIOS = Object.freeze([
  'live-assist-released',
  'live-assist-bundled-question',
  'ask',
  'semantic-indexing',
]);
export const EXPECTED_POLICIES = Object.freeze({
  application: 'release-disposable-ad-hoc-copy',
  memoryContent: 'withheld',
  network: 'not-required',
  privateLibrary: 'forbidden',
  source: 'public-synthetic-only',
  stacks: 'withheld',
});

// ignoreBOM keeps a leading BOM so strict JSON parsing rejects it, as Python's json.loads did.
const UTF8_DECODER = new TextDecoder('utf-8', {fatal: true, ignoreBOM: true});
const ISO_TIMESTAMP_PATTERN =
  /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(Z|[+-]\d{2}:\d{2})?$/;

export class ApuntadorLeakBaselineError extends Error {
  constructor(message, options) {
    super(message, options);
    this.name = 'ApuntadorLeakBaselineError';
  }
}

class CliUsageError extends Error {
  constructor(message) {
    super(message);
    this.name = 'CliUsageError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function isFilesystemError(error) {
  return Boolean(error && typeof error === 'object' && typeof error.code === 'string');
}

function deepEqual(left, right) {
  if (Object.is(left, right)) {
    return true;
  }
  if (Array.isArray(left) && Array.isArray(right)) {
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
  if (isPlainObject(left) && isPlainObject(right)) {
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
  return false;
}

function arraysEqual(left, right) {
  if (left.length !== right.length) {
    return false;
  }
  for (let index = 0; index < left.length; index += 1) {
    if (left[index] !== right[index]) {
      return false;
    }
  }
  return true;
}

function countOccurrences(haystack, needle) {
  if (!needle) {
    return 0;
  }
  let count = 0;
  let position = 0;
  while (true) {
    const found = haystack.indexOf(needle, position);
    if (found === -1) {
      return count;
    }
    count += 1;
    position = found + needle.length;
  }
}

function pathExistsOrSymlink(filePath) {
  try {
    lstatSync(filePath);
    return true;
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      return false;
    }
    throw error;
  }
}

function validateIsoTimestampWithTimezone(value, label) {
  if (typeof value !== 'string') {
    throw new ApuntadorLeakBaselineError(`${label} is invalid`);
  }
  const match = ISO_TIMESTAMP_PATTERN.exec(value);
  if (!match) {
    throw new ApuntadorLeakBaselineError(`${label} is invalid`);
  }
  const year = Number.parseInt(match[1], 10);
  const month = Number.parseInt(match[2], 10);
  const day = Number.parseInt(match[3], 10);
  const hour = Number.parseInt(match[4], 10);
  const minute = Number.parseInt(match[5], 10);
  const second = match[6] === undefined ? 0 : Number.parseInt(match[6], 10);
  const tz = match[8];

  if (month < 1 || month > 12 || hour > 23 || minute > 59 || second > 59) {
    throw new ApuntadorLeakBaselineError(`${label} is invalid`);
  }
  const checkDate = new Date(Date.UTC(year, month - 1, day));
  if (
    checkDate.getUTCFullYear() !== year
    || checkDate.getUTCMonth() !== month - 1
    || checkDate.getUTCDate() !== day
  ) {
    throw new ApuntadorLeakBaselineError(`${label} is invalid`);
  }
  if (!tz) {
    throw new ApuntadorLeakBaselineError(`${label} has no timezone`);
  }
  if (tz !== 'Z') {
    const offsetHours = Number.parseInt(tz.slice(1, 3), 10);
    const offsetMinutes = Number.parseInt(tz.slice(4, 6), 10);
    if (offsetHours > 23 || offsetMinutes > 59) {
      throw new ApuntadorLeakBaselineError(`${label} is invalid`);
    }
  }
  return value;
}

export function loadJson(filePath, label, maximumBytes = 2 * 1024 * 1024) {
  const source = String(filePath);
  let stats;
  try {
    stats = lstatSync(source);
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      throw new ApuntadorLeakBaselineError(`${label} must be a regular file`, {cause: error});
    }
    throw new ApuntadorLeakBaselineError(`${label} could not be read`, {cause: error});
  }
  if (stats.isSymbolicLink() || !stats.isFile()) {
    throw new ApuntadorLeakBaselineError(`${label} must be a regular file`);
  }
  if (stats.size < 1 || stats.size > maximumBytes) {
    throw new ApuntadorLeakBaselineError(`${label} is empty or too large`);
  }
  let rawBytes;
  try {
    rawBytes = readFileSync(source);
  } catch (error) {
    throw new ApuntadorLeakBaselineError(`${label} could not be read`, {cause: error});
  }
  let decoded;
  try {
    decoded = UTF8_DECODER.decode(rawBytes);
  } catch (error) {
    throw new ApuntadorLeakBaselineError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
  try {
    return parseStrictJson(decoded);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new ApuntadorLeakBaselineError(`duplicate key: ${error.key}`, {cause: error});
    }
    throw new ApuntadorLeakBaselineError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
}

export function exactObject(value, label, required) {
  if (!isPlainObject(value)) {
    throw new ApuntadorLeakBaselineError(`${label} must be an object`);
  }
  const expected = new Set(required);
  const actual = Object.keys(value);
  const missing = [...expected]
    .filter((key) => !Object.prototype.hasOwnProperty.call(value, key))
    .sort(compareCodePoints);
  const extra = actual.filter((key) => !expected.has(key)).sort(compareCodePoints);
  if (missing.length > 0 || extra.length > 0) {
    const details = [];
    if (missing.length > 0) {
      details.push(`missing ${missing.join(', ')}`);
    }
    if (extra.length > 0) {
      details.push(`forbidden ${extra.join(', ')}`);
    }
    throw new ApuntadorLeakBaselineError(`${label} shape differs: ${details.join('; ')}`);
  }
  return value;
}

export function exactInteger(value, label, expected = null) {
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new ApuntadorLeakBaselineError(`${label} must be an integer`);
  }
  if (expected !== null && expected !== undefined && value !== expected) {
    throw new ApuntadorLeakBaselineError(`${label} must be ${expected}`);
  }
  return value;
}

export function safeIdentifier(value, label) {
  if (typeof value !== 'string' || !SAFE_ID.test(value)) {
    throw new ApuntadorLeakBaselineError(`${label} is not a safe identifier`);
  }
  return value;
}

export function exactStringArray(value, label) {
  if (
    !Array.isArray(value)
    || value.length === 0
    || value.some((item) => typeof item !== 'string' || item.length === 0)
  ) {
    throw new ApuntadorLeakBaselineError(`${label} must be a non-empty string array`);
  }
  if (new Set(value).size !== value.length) {
    throw new ApuntadorLeakBaselineError(`${label} contains duplicates`);
  }
  return [...value];
}

export function validateContract(document) {
  const contract = exactObject(document, 'leak contract', [
    'schemaVersion',
    'kind',
    'maximumLeaks',
    'maximumLeakedBytes',
    'policies',
    'scenarios',
  ]);
  exactInteger(contract.schemaVersion, 'leak contract.schemaVersion', 2);
  if (contract.kind !== CONTRACT_KIND) {
    throw new ApuntadorLeakBaselineError('leak contract kind drifted');
  }
  exactInteger(contract.maximumLeaks, 'leak contract.maximumLeaks', 0);
  exactInteger(contract.maximumLeakedBytes, 'leak contract.maximumLeakedBytes', 0);
  if (!deepEqual(contract.policies, EXPECTED_POLICIES)) {
    throw new ApuntadorLeakBaselineError('leak contract policies drifted');
  }
  const rawScenarios = contract.scenarios;
  if (!Array.isArray(rawScenarios)) {
    throw new ApuntadorLeakBaselineError('leak contract.scenarios must be an array');
  }
  const expectedShapes = {
    'live-assist-released': ['live-assist', 'released-prefilter', ['observations']],
    'live-assist-bundled-question': ['live-assist', 'bundled-question', ['observations']],
    ask: ['ask', 'not-applicable', ['pipeline', 'resource']],
    'semantic-indexing': ['semantic-indexing', 'not-applicable', ['resource']],
  };
  const scenarios = {};
  const orderedIds = [];
  for (let index = 0; index < rawScenarios.length; index += 1) {
    const scenario = exactObject(rawScenarios[index], `leak contract.scenarios[${index}]`, [
      'id',
      'kind',
      'adapter',
      'iterations',
      'successMarker',
      'evidence',
    ]);
    const identifier = safeIdentifier(scenario.id, `leak contract.scenarios[${index}].id`);
    if (Object.prototype.hasOwnProperty.call(scenarios, identifier)) {
      throw new ApuntadorLeakBaselineError(`leak contract repeats scenario: ${identifier}`);
    }
    const kind = safeIdentifier(scenario.kind, `leak contract.scenarios[${index}].kind`);
    const adapter = safeIdentifier(scenario.adapter, `leak contract.scenarios[${index}].adapter`);
    const expectedIterations = Object.prototype.hasOwnProperty.call(EXPECTED_ITERATIONS, identifier)
      ? EXPECTED_ITERATIONS[identifier]
      : null;
    const iterations = exactInteger(
      scenario.iterations,
      `leak contract.scenarios[${index}].iterations`,
      expectedIterations,
    );
    const marker = scenario.successMarker;
    if (
      typeof marker !== 'string'
      || marker !== marker.trim()
      || marker.length < 8
      || marker.length > 120
      || marker.includes('\n')
    ) {
      throw new ApuntadorLeakBaselineError(
        `leak contract.scenarios[${index}].successMarker is invalid`,
      );
    }
    const evidence = exactStringArray(
      scenario.evidence,
      `leak contract.scenarios[${index}].evidence`,
    );
    const expectedShape = expectedShapes[identifier];
    if (
      !expectedShape
      || expectedShape[0] !== kind
      || expectedShape[1] !== adapter
      || !arraysEqual(expectedShape[2], evidence)
    ) {
      throw new ApuntadorLeakBaselineError(`leak contract scenario ${identifier} drifted`);
    }
    orderedIds.push(identifier);
    scenarios[identifier] = {
      ...scenario,
      evidence,
      iterations,
    };
  }
  if (!arraysEqual(orderedIds, EXPECTED_SCENARIOS)) {
    throw new ApuntadorLeakBaselineError('leak contract scenario order drifted');
  }
  return {...contract, scenarios, orderedScenarioIDs: orderedIds};
}

export function loadContract(filePath = DEFAULT_CONTRACT) {
  return validateContract(loadJson(filePath, 'leak contract'));
}

export function fileSha256(filePath) {
  try {
    return createHash('sha256').update(readFileSync(String(filePath))).digest('hex');
  } catch (error) {
    throw new ApuntadorLeakBaselineError('leak evidence could not be hashed', {cause: error});
  }
}

export function evidenceArguments(values) {
  const result = {};
  for (const raw of values) {
    const separator = raw.indexOf('=');
    const key = separator === -1 ? '' : raw.slice(0, separator);
    const value = separator === -1 ? '' : raw.slice(separator + 1);
    if (separator === -1 || !SAFE_ID.test(key) || value.length === 0) {
      throw new ApuntadorLeakBaselineError('evidence must use a safe key=path value');
    }
    if (Object.prototype.hasOwnProperty.call(result, key)) {
      throw new ApuntadorLeakBaselineError(`duplicate evidence key: ${key}`);
    }
    result[key] = value;
  }
  return result;
}

export function validateLiveAssistEvidence(
  filePath,
  {
    adapter,
    commit,
    build,
    expectedIterations,
    liveAssist = liveAssistValidation,
    fixturePath = join(ROOT, 'Fixtures', 'LiveAssistValidation', 'public-bilingual-v1.json'),
  },
) {
  let observations;
  try {
    const fixtureDocument = liveAssist.loadJson(fixturePath, 'live-assist fixture');
    const fixture = liveAssist.validateFixture(fixtureDocument);
    const fixtureChecksum = liveAssist.fileSha256(fixturePath);
    observations = liveAssist.validateObservations(
      liveAssist.loadJson(filePath, 'live-assist observations'),
      fixture,
      fixtureChecksum,
    );
  } catch (error) {
    if (
      error instanceof liveAssistValidation.LiveAssistValidationError
      || (liveAssist.LiveAssistValidationError && error instanceof liveAssist.LiveAssistValidationError)
      || isFilesystemError(error)
    ) {
      throw new ApuntadorLeakBaselineError('live-assist evidence is invalid', {cause: error});
    }
    throw error;
  }
  const {run} = observations;
  if (run.commit !== commit || run.build !== build || run.sourceState !== 'clean') {
    throw new ApuntadorLeakBaselineError(
      'live-assist evidence does not match the clean leak run',
    );
  }
  const expectedClass = {
    'released-prefilter': 'released-prefilter',
    'bundled-question': 'bundled-model',
  }[adapter];
  if (!expectedClass || observations.adapter.class !== expectedClass) {
    throw new ApuntadorLeakBaselineError('live-assist adapter does not match');
  }
  const observedIterations = observations.resources.iterations;
  if (observedIterations !== expectedIterations) {
    throw new ApuntadorLeakBaselineError(
      'live-assist evidence iteration count does not match the contract',
    );
  }
  return observedIterations;
}

function unpackSampleResult(result) {
  if (Array.isArray(result)) {
    return {run: result[0], metrics: result[1], workloads: result[2]};
  }
  return result;
}

function unpackAskPipelineSampleResult(result) {
  if (Array.isArray(result)) {
    return {run: result[0], sample: result[1]};
  }
  return result;
}

function normalizeWorkloadKey(key) {
  if (Array.isArray(key)) {
    return key.join('/');
  }
  if (typeof key !== 'string') {
    return String(key);
  }
  if (key.startsWith('[')) {
    try {
      const parsed = JSON.parse(key);
      if (Array.isArray(parsed)) {
        return parsed.join('/');
      }
    } catch {
      return key;
    }
  }
  if (key.includes('/')) {
    return key;
  }
  for (const separator of ['|', ':', ',']) {
    if (key.includes(separator)) {
      return key.split(separator).join('/');
    }
  }
  return key;
}

function workloadEntries(workloads) {
  if (workloads instanceof Map) {
    return [...workloads.entries()].map(([key, value]) => [normalizeWorkloadKey(key), value]);
  }
  if (isPlainObject(workloads)) {
    return Object.entries(workloads).map(([key, value]) => [normalizeWorkloadKey(key), value]);
  }
  return [];
}

function isResourceBaselineError(error, resource) {
  return (
    error instanceof resourceBaseline.ResourceBaselineError
    || Boolean(resource.ResourceBaselineError && error instanceof resource.ResourceBaselineError)
  );
}

export function validateResourceEvidence(
  scenarioId,
  evidence,
  expectedIterations,
  {resource = resourceBaseline} = {},
) {
  let run;
  let workloads;
  try {
    const validated = unpackSampleResult(
      resource.validateSample(
        resource.loadJson(evidence.resource, `${scenarioId} resource evidence`),
        `${scenarioId} resource evidence`,
      ),
    );
    run = validated.run;
    workloads = validated.workloads;
  } catch (error) {
    if (isResourceBaselineError(error, resource)) {
      throw new ApuntadorLeakBaselineError(error.message, {cause: error});
    }
    throw error;
  }
  if (run !== 1) {
    throw new ApuntadorLeakBaselineError(`${scenarioId} resource evidence must be run 1`);
  }
  const expectedWorkloads = {
    ask: new Set([
      'userInitiated/languageInference/queueWait/completed',
      'userInitiated/languageInference/execute/completed',
    ]),
    'semantic-indexing': new Set([
      'maintenance/searchIndex/execute/completed',
    ]),
  }[scenarioId];
  const entries = workloadEntries(workloads);
  const actualKeys = new Set(entries.map(([key]) => key));
  if (
    !expectedWorkloads
    || actualKeys.size !== expectedWorkloads.size
    || [...expectedWorkloads].some((key) => !actualKeys.has(key))
  ) {
    throw new ApuntadorLeakBaselineError(`${scenarioId} resource workload inventory drifted`);
  }
  if (entries.some(([, workload]) => workload.count !== expectedIterations)) {
    throw new ApuntadorLeakBaselineError(
      `${scenarioId} resource workload count must be ${expectedIterations}`,
    );
  }
  if (scenarioId === 'ask') {
    let pipelineRun;
    try {
      const validatedPipeline = unpackAskPipelineSampleResult(
        resource.validateAskPipelineSample(
          resource.loadJson(evidence.pipeline, 'Ask pipeline evidence'),
          'Ask pipeline evidence',
        ),
      );
      pipelineRun = validatedPipeline.run;
    } catch (error) {
      if (isResourceBaselineError(error, resource)) {
        throw new ApuntadorLeakBaselineError(error.message, {cause: error});
      }
      throw error;
    }
    if (pipelineRun !== 1) {
      throw new ApuntadorLeakBaselineError('Ask pipeline evidence must be run 1');
    }
  }
  return expectedIterations;
}

export function readLog(filePath) {
  const source = String(filePath);
  let stats;
  try {
    stats = lstatSync(source);
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      throw new ApuntadorLeakBaselineError('leaks log must be a regular file', {cause: error});
    }
    throw new ApuntadorLeakBaselineError('leaks log could not be read', {cause: error});
  }
  if (stats.isSymbolicLink() || !stats.isFile()) {
    throw new ApuntadorLeakBaselineError('leaks log must be a regular file');
  }
  if (stats.size <= 0 || stats.size > 2 * 1024 * 1024) {
    throw new ApuntadorLeakBaselineError('leaks log is empty or too large');
  }
  let rawBytes;
  try {
    rawBytes = readFileSync(source);
  } catch (error) {
    throw new ApuntadorLeakBaselineError('leaks log could not be read', {cause: error});
  }
  try {
    return UTF8_DECODER.decode(rawBytes);
  } catch (error) {
    throw new ApuntadorLeakBaselineError('leaks log is not UTF-8', {cause: error});
  }
}

export function observeRun(
  contract,
  {
    scenarioId,
    logPath,
    evidence,
    exitCode,
    commit,
    build,
    liveAssist = liveAssistValidation,
    resource = resourceBaseline,
  },
) {
  if (typeof commit !== 'string' || !COMMIT.test(commit)) {
    throw new ApuntadorLeakBaselineError('observation commit is invalid');
  }
  safeIdentifier(build, 'observation build');
  if (!Object.prototype.hasOwnProperty.call(contract.scenarios, scenarioId)) {
    throw new ApuntadorLeakBaselineError('observation scenario is unknown');
  }
  const scenario = contract.scenarios[scenarioId];
  if (!arraysEqual(Object.keys(evidence), scenario.evidence)) {
    throw new ApuntadorLeakBaselineError(
      'observation evidence inventory does not match the scenario',
    );
  }
  for (const [key, filePath] of Object.entries(evidence)) {
    const source = String(filePath);
    let stats;
    try {
      stats = lstatSync(source);
    } catch (error) {
      if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
        throw new ApuntadorLeakBaselineError(
          `scenario ${scenarioId} evidence ${key} must be a regular file`,
          {cause: error},
        );
      }
      throw new ApuntadorLeakBaselineError(
        `scenario ${scenarioId} evidence ${key} could not be inspected`,
        {cause: error},
      );
    }
    if (stats.isSymbolicLink() || !stats.isFile()) {
      throw new ApuntadorLeakBaselineError(
        `scenario ${scenarioId} evidence ${key} must be a regular file`,
      );
    }
    if (stats.size < 1 || stats.size > 2 * 1024 * 1024) {
      throw new ApuntadorLeakBaselineError(
        `scenario ${scenarioId} evidence ${key} is empty or too large`,
      );
    }
  }
  if (exitCode !== 0) {
    throw new ApuntadorLeakBaselineError(
      `scenario ${scenarioId} reported leaks or a tool failure`,
    );
  }
  const log = readLog(logPath);
  if (countOccurrences(log, scenario.successMarker) !== 1) {
    throw new ApuntadorLeakBaselineError(
      `scenario ${scenarioId} has no unique product completion marker`,
    );
  }
  if (FORBIDDEN_LOG_MARKERS.some((marker) => log.includes(marker))) {
    throw new ApuntadorLeakBaselineError(
      `scenario ${scenarioId} contains a fatal process/tool marker`,
    );
  }
  const summaries = [...log.matchAll(new RegExp(LEAK_SUMMARY.source, 'gi'))];
  if (summaries.length > 0) {
    const last = summaries[summaries.length - 1];
    const leakCount = Number.parseInt(last[1], 10);
    const leakedBytes = Number.parseInt(last[2], 10);
    if (leakCount !== 0 || leakedBytes !== 0) {
      throw new ApuntadorLeakBaselineError(
        `scenario ${scenarioId} reported nonzero leaked memory`,
      );
    }
  }
  let iterations;
  if (scenario.kind === 'live-assist') {
    iterations = validateLiveAssistEvidence(evidence.observations, {
      adapter: scenario.adapter,
      commit,
      build,
      expectedIterations: scenario.iterations,
      liveAssist,
    });
  } else {
    iterations = validateResourceEvidence(scenarioId, evidence, scenario.iterations, {
      resource,
    });
  }
  const digests = {};
  for (const [key, filePath] of Object.entries(evidence)) {
    digests[key] = fileSha256(filePath);
  }
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: FRAGMENT_KIND,
    scenario: scenarioId,
    iterations,
    leaksExitCode: exitCode,
    leakCount: 0,
    leakedBytes: 0,
    evidenceSHA256: digests,
  };
}

export function validateFragment(document, contract, label) {
  const fragment = exactObject(document, label, [
    'schemaVersion',
    'kind',
    'scenario',
    'iterations',
    'leaksExitCode',
    'leakCount',
    'leakedBytes',
    'evidenceSHA256',
  ]);
  exactInteger(fragment.schemaVersion, `${label}.schemaVersion`, SCHEMA_VERSION);
  if (fragment.kind !== FRAGMENT_KIND) {
    throw new ApuntadorLeakBaselineError(`${label}.kind drifted`);
  }
  const scenarioId = fragment.scenario;
  if (
    typeof scenarioId !== 'string'
    || !Object.prototype.hasOwnProperty.call(contract.scenarios, scenarioId)
  ) {
    throw new ApuntadorLeakBaselineError(`${label}.scenario is unknown`);
  }
  const expectedIterations = contract.scenarios[scenarioId].iterations;
  exactInteger(fragment.iterations, `${label}.iterations`, expectedIterations);
  exactInteger(fragment.leaksExitCode, `${label}.leaksExitCode`, 0);
  exactInteger(fragment.leakCount, `${label}.leakCount`, 0);
  exactInteger(fragment.leakedBytes, `${label}.leakedBytes`, 0);
  const rawDigests = fragment.evidenceSHA256;
  if (!isPlainObject(rawDigests)) {
    throw new ApuntadorLeakBaselineError(`${label}.evidenceSHA256 must be an object`);
  }
  const expectedEvidence = contract.scenarios[scenarioId].evidence;
  if (!arraysEqual(Object.keys(rawDigests), expectedEvidence)) {
    throw new ApuntadorLeakBaselineError(`${label}.evidenceSHA256 inventory does not match`);
  }
  if (Object.values(rawDigests).some((value) => typeof value !== 'string' || !SHA256.test(value))) {
    throw new ApuntadorLeakBaselineError(`${label}.evidenceSHA256 contains an invalid digest`);
  }
  return fragment;
}

export function safeReleaseIdentity(version, build, commit) {
  const safeVersion = safeIdentifier(version, 'release.version');
  const safeBuild = safeIdentifier(build, 'release.build');
  if (typeof commit !== 'string' || !COMMIT.test(commit)) {
    throw new ApuntadorLeakBaselineError('release.commit is invalid');
  }
  return {version: safeVersion, build: safeBuild, commit};
}

export function commandOutput(argumentsList, label, {runCommand = execFileSync} = {}) {
  const [command, ...args] = argumentsList;
  let stdout;
  try {
    stdout = runCommand(command, args, {encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']});
  } catch (error) {
    throw new ApuntadorLeakBaselineError(`${label} is unavailable`, {cause: error});
  }
  const value = String(stdout).trim();
  if (!value) {
    throw new ApuntadorLeakBaselineError(`${label} is empty`);
  }
  return value;
}

export function hostIdentity({runCommand = execFileSync, architecture = machine()} = {}) {
  const version = commandOutput(['sw_vers', '-productVersion'], 'macOS version', {runCommand});
  const build = commandOutput(['sw_vers', '-buildVersion'], 'macOS build', {runCommand});
  if (!architecture || architecture.length > 32) {
    throw new ApuntadorLeakBaselineError('host architecture is invalid');
  }
  return {
    platform: 'macOS',
    version,
    build,
    architecture,
  };
}

export function toolchainIdentity({runCommand = execFileSync} = {}) {
  const lines = commandOutput(['xcodebuild', '-version'], 'Xcode version', {runCommand})
    .split(/\r?\n/);
  if (
    lines.length !== 2
    || !lines[0].startsWith('Xcode ')
    || !lines[1].startsWith('Build version ')
  ) {
    throw new ApuntadorLeakBaselineError('Xcode version output is malformed');
  }
  return {
    xcode: lines[0].slice('Xcode '.length),
    build: lines[1].slice('Build version '.length),
    leaksMode: 'at-exit-no-content-no-stacks',
  };
}

export function utcNow() {
  return new Date().toISOString();
}

export function assembleReceipt(
  contract,
  {
    version,
    build,
    commit,
    fragments,
    hostIdentityFn = hostIdentity,
    toolchainIdentityFn = toolchainIdentity,
    nowFn = utcNow,
  },
) {
  const release = safeReleaseIdentity(version, build, commit);
  const byScenario = {};
  const seenOrder = [];
  for (let index = 0; index < fragments.length; index += 1) {
    const fragment = validateFragment(fragments[index], contract, `fragment[${index}]`);
    const identifier = fragment.scenario;
    if (Object.prototype.hasOwnProperty.call(byScenario, identifier)) {
      throw new ApuntadorLeakBaselineError(`receipt repeats scenario: ${identifier}`);
    }
    byScenario[identifier] = fragment;
    seenOrder.push(identifier);
  }
  if (!arraysEqual(seenOrder, contract.orderedScenarioIDs)) {
    throw new ApuntadorLeakBaselineError(
      'receipt fragments must cover every scenario in canonical order',
    );
  }
  const scenarios = contract.orderedScenarioIDs.map((identifier) => {
    const fragment = byScenario[identifier];
    return {
      id: identifier,
      state: 'pass',
      iterations: fragment.iterations,
      leakCount: fragment.leakCount,
      leakedBytes: fragment.leakedBytes,
      evidenceSHA256: fragment.evidenceSHA256,
    };
  });
  const receipt = {
    schemaVersion: SCHEMA_VERSION,
    kind: RECEIPT_KIND,
    collectedAt: nowFn(),
    release,
    host: hostIdentityFn(),
    toolchain: toolchainIdentityFn(),
    policies: contract.policies,
    scenarios,
    summary: {
      scenarioCount: scenarios.length,
      passed: scenarios.length,
      leakCount: 0,
      leakedBytes: 0,
    },
  };
  return validateReceipt(receipt, contract);
}

export function validateReceipt(document, contract) {
  const receipt = exactObject(document, 'leak receipt', [
    'schemaVersion',
    'kind',
    'collectedAt',
    'release',
    'host',
    'toolchain',
    'policies',
    'scenarios',
    'summary',
  ]);
  exactInteger(receipt.schemaVersion, 'leak receipt.schemaVersion', SCHEMA_VERSION);
  if (receipt.kind !== RECEIPT_KIND) {
    throw new ApuntadorLeakBaselineError('leak receipt kind drifted');
  }
  validateIsoTimestampWithTimezone(receipt.collectedAt, 'leak receipt.collectedAt');
  const release = exactObject(receipt.release, 'leak receipt.release', [
    'version',
    'build',
    'commit',
  ]);
  safeReleaseIdentity(release.version, release.build, release.commit);
  const host = exactObject(receipt.host, 'leak receipt.host', [
    'platform',
    'version',
    'build',
    'architecture',
  ]);
  if (host.platform !== 'macOS') {
    throw new ApuntadorLeakBaselineError('leak receipt host must be macOS');
  }
  for (const key of ['version', 'build', 'architecture']) {
    safeIdentifier(host[key], `leak receipt.host.${key}`);
  }
  const toolchain = exactObject(receipt.toolchain, 'leak receipt.toolchain', [
    'xcode',
    'build',
    'leaksMode',
  ]);
  safeIdentifier(toolchain.xcode, 'leak receipt.toolchain.xcode');
  safeIdentifier(toolchain.build, 'leak receipt.toolchain.build');
  if (toolchain.leaksMode !== 'at-exit-no-content-no-stacks') {
    throw new ApuntadorLeakBaselineError('leak receipt tool mode drifted');
  }
  if (!deepEqual(receipt.policies, contract.policies)) {
    throw new ApuntadorLeakBaselineError('leak receipt policies drifted');
  }
  const rawScenarios = receipt.scenarios;
  if (!Array.isArray(rawScenarios)) {
    throw new ApuntadorLeakBaselineError('leak receipt.scenarios must be an array');
  }
  const scenarioIds = [];
  for (let index = 0; index < rawScenarios.length; index += 1) {
    const scenario = exactObject(rawScenarios[index], `leak receipt.scenarios[${index}]`, [
      'id',
      'state',
      'iterations',
      'leakCount',
      'leakedBytes',
      'evidenceSHA256',
    ]);
    const identifier = scenario.id;
    if (
      typeof identifier !== 'string'
      || !Object.prototype.hasOwnProperty.call(contract.scenarios, identifier)
      || scenarioIds.includes(identifier)
    ) {
      throw new ApuntadorLeakBaselineError(`leak receipt.scenarios[${index}].id is invalid`);
    }
    scenarioIds.push(identifier);
    if (scenario.state !== 'pass') {
      throw new ApuntadorLeakBaselineError(`leak receipt scenario ${identifier} did not pass`);
    }
    const expectedIterations = contract.scenarios[identifier].iterations;
    exactInteger(
      scenario.iterations,
      `leak receipt.scenarios[${index}].iterations`,
      expectedIterations,
    );
    exactInteger(
      scenario.leakCount,
      `leak receipt scenario ${identifier}.leakCount`,
      contract.maximumLeaks,
    );
    exactInteger(
      scenario.leakedBytes,
      `leak receipt scenario ${identifier}.leakedBytes`,
      contract.maximumLeakedBytes,
    );
    const digests = scenario.evidenceSHA256;
    const expectedEvidence = contract.scenarios[identifier].evidence;
    if (!isPlainObject(digests) || !arraysEqual(Object.keys(digests), expectedEvidence)) {
      throw new ApuntadorLeakBaselineError(
        `leak receipt scenario ${identifier} evidence inventory drifted`,
      );
    }
    if (Object.values(digests).some((value) => typeof value !== 'string' || !SHA256.test(value))) {
      throw new ApuntadorLeakBaselineError(
        `leak receipt scenario ${identifier} has an invalid digest`,
      );
    }
  }
  if (!arraysEqual(scenarioIds, contract.orderedScenarioIDs)) {
    throw new ApuntadorLeakBaselineError('leak receipt scenario order drifted');
  }
  const summary = exactObject(receipt.summary, 'leak receipt.summary', [
    'scenarioCount',
    'passed',
    'leakCount',
    'leakedBytes',
  ]);
  const expectedCount = contract.orderedScenarioIDs.length;
  exactInteger(summary.scenarioCount, 'leak receipt.summary.scenarioCount', expectedCount);
  exactInteger(summary.passed, 'leak receipt.summary.passed', expectedCount);
  exactInteger(summary.leakCount, 'leak receipt.summary.leakCount', 0);
  exactInteger(summary.leakedBytes, 'leak receipt.summary.leakedBytes', 0);
  return receipt;
}

export function writeJson(filePath, document) {
  const target = String(filePath);
  if (pathExistsOrSymlink(target)) {
    throw new ApuntadorLeakBaselineError(`output already exists: ${target}`);
  }
  const parent = dirname(target);
  mkdirSync(parent, {recursive: true, mode: 0o700});
  const encoded = Buffer.from(`${canonicalJson(document, 2)}\n`, 'utf8');
  const temporary = join(parent, `.${basename(target)}.tmp-${process.pid}`);
  let fd = null;
  try {
    fd = openSync(temporary, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    writeFileSync(fd, encoded);
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    chmodSync(temporary, 0o600);
    try {
      linkSync(temporary, target);
    } catch (error) {
      if (error && error.code === 'EEXIST') {
        throw new ApuntadorLeakBaselineError(`output already exists: ${target}`, {cause: error});
      }
      throw error;
    }
    chmodSync(target, 0o600);
    try {
      const dirFd = openSync(parent, constants.O_RDONLY);
      try {
        fsyncSync(dirFd);
      } finally {
        closeSync(dirFd);
      }
    } catch {
      // Directory fsync is best-effort on filesystems that reject O_RDONLY directory sync.
    }
  } finally {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore cleanup close errors.
      }
    }
    rmSync(temporary, {force: true});
  }
}

function splitOption(token, argv, index) {
  const eqIndex = token.indexOf('=');
  if (eqIndex !== -1) {
    return {flag: token.slice(0, eqIndex), value: token.slice(eqIndex + 1), nextIndex: index};
  }
  if (index + 1 >= argv.length) {
    throw new CliUsageError(`option ${token} requires a value`);
  }
  return {flag: token, value: argv[index + 1], nextIndex: index + 1};
}

export function parse(argv = process.argv.slice(2)) {
  let contract = DEFAULT_CONTRACT;
  let index = 0;
  while (index < argv.length && argv[index].startsWith('-')) {
    const token = argv[index];
    if (token === '-h' || token === '--help') {
      return {help: true};
    }
    const {flag, value, nextIndex} = splitOption(token, argv, index);
    if (flag !== '--contract') {
      throw new CliUsageError(`unrecognized argument: ${flag}`);
    }
    contract = value;
    index = nextIndex + 1;
  }
  if (index >= argv.length) {
    throw new CliUsageError('command is required (observe, assemble, validate)');
  }
  const command = argv[index];
  index += 1;
  if (command !== 'observe' && command !== 'assemble' && command !== 'validate') {
    throw new CliUsageError(`unknown command: ${command}`);
  }

  if (command === 'observe') {
    const parsed = {
      contract,
      command,
      evidence: [],
    };
    const requiredFlags = new Map([
      ['--scenario', 'scenario'],
      ['--log', 'log'],
      ['--exit-code', 'exitCode'],
      ['--commit', 'commit'],
      ['--build', 'build'],
      ['--output', 'output'],
    ]);
    for (; index < argv.length; index += 1) {
      const token = argv[index];
      if (token === '-h' || token === '--help') {
        return {help: true, command};
      }
      const {flag, value, nextIndex} = splitOption(token, argv, index);
      index = nextIndex;
      if (flag === '--evidence') {
        parsed.evidence.push(value);
      } else if (requiredFlags.has(flag)) {
        const key = requiredFlags.get(flag);
        if (key === 'exitCode') {
          if (!/^-?\d+$/.test(value)) {
            throw new CliUsageError(`invalid integer for --exit-code: ${value}`);
          }
          const numeric = Number.parseInt(value, 10);
          if (!Number.isSafeInteger(numeric)) {
            throw new CliUsageError(`invalid integer for --exit-code: ${value}`);
          }
          parsed.exitCode = numeric;
        } else {
          parsed[key] = value;
        }
      } else {
        throw new CliUsageError(`unrecognized argument: ${flag}`);
      }
    }
    for (const [flag, key] of requiredFlags.entries()) {
      if (parsed[key] === undefined) {
        throw new CliUsageError(`missing required option ${flag}`);
      }
    }
    return parsed;
  }

  if (command === 'assemble') {
    const parsed = {
      contract,
      command,
      fragment: [],
    };
    const requiredFlags = new Map([
      ['--version', 'version'],
      ['--build', 'build'],
      ['--commit', 'commit'],
      ['--output', 'output'],
    ]);
    for (; index < argv.length; index += 1) {
      const token = argv[index];
      if (token === '-h' || token === '--help') {
        return {help: true, command};
      }
      const {flag, value, nextIndex} = splitOption(token, argv, index);
      index = nextIndex;
      if (flag === '--fragment') {
        parsed.fragment.push(value);
      } else if (requiredFlags.has(flag)) {
        parsed[requiredFlags.get(flag)] = value;
      } else {
        throw new CliUsageError(`unrecognized argument: ${flag}`);
      }
    }
    for (const [flag, key] of requiredFlags.entries()) {
      if (parsed[key] === undefined) {
        throw new CliUsageError(`missing required option ${flag}`);
      }
    }
    return parsed;
  }

  const parsed = {contract, command};
  for (; index < argv.length; index += 1) {
    const token = argv[index];
    if (token === '-h' || token === '--help') {
      return {help: true, command};
    }
    const {flag, value, nextIndex} = splitOption(token, argv, index);
    index = nextIndex;
    if (flag === '--receipt') {
      parsed.receipt = value;
    } else {
      throw new CliUsageError(`unrecognized argument: ${flag}`);
    }
  }
  if (parsed.receipt === undefined) {
    throw new CliUsageError('missing required option --receipt');
  }
  return parsed;
}

export function main(
  argv = process.argv.slice(2),
  {
    stdout = process.stdout,
    stderr = process.stderr,
    liveAssist = liveAssistValidation,
    resource = resourceBaseline,
    hostIdentityFn = hostIdentity,
    toolchainIdentityFn = toolchainIdentity,
    nowFn = utcNow,
  } = {},
) {
  let args;
  try {
    args = parse(argv);
  } catch (error) {
    if (error instanceof CliUsageError) {
      stderr.write(`usage: apuntador_leak_baseline.mjs [--contract PATH] {observe,assemble,validate}\n`);
      stderr.write(`error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
  if (args.help) {
    stdout.write(
      'usage: apuntador_leak_baseline.mjs [--contract PATH] {observe,assemble,validate}\n',
    );
    return 0;
  }
  try {
    const contract = loadContract(args.contract);
    if (args.command === 'observe') {
      const document = observeRun(contract, {
        scenarioId: args.scenario,
        logPath: args.log,
        evidence: evidenceArguments(args.evidence),
        exitCode: args.exitCode,
        commit: args.commit,
        build: args.build,
        liveAssist,
        resource,
      });
      writeJson(args.output, document);
    } else if (args.command === 'assemble') {
      const fragments = args.fragment.map((filePath, index) =>
        loadJson(filePath, `leak fragment ${index}`),
      );
      const document = assembleReceipt(contract, {
        version: args.version,
        build: args.build,
        commit: args.commit,
        fragments,
        hostIdentityFn,
        toolchainIdentityFn,
        nowFn,
      });
      writeJson(args.output, document);
    } else {
      validateReceipt(loadJson(args.receipt, 'leak receipt'), contract);
    }
    return 0;
  } catch (error) {
    if (error instanceof ApuntadorLeakBaselineError) {
      stderr.write(`apuntador leak baseline error: ${error.message}\n`);
      return 1;
    }
    throw error;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
