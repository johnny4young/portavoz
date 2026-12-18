#!/usr/bin/env node
/** Run and attest the finite, autonomous Portavoz candidate qualification. */

import {createHash} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {
  accessSync,
  chmodSync,
  closeSync,
  constants,
  fsyncSync,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
  writeSync,
} from 'node:fs';
import {homedir} from 'node:os';
import {basename, dirname, extname, isAbsolute, join, relative, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import * as apuntadorLeakBaseline from './apuntador_leak_baseline.mjs';
import {isEntryPoint} from './entry_point.mjs';
import * as longCaptureEvidence from './long_capture_evidence.mjs';
import * as perfHostReadiness from './perf_host_readiness.mjs';
import * as releaseReliability from './release_reliability.mjs';
import * as resourceBaseline from './resource_baseline.mjs';
import {compareCodePoints, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';
import {parseXml} from './verify_release_appcast.mjs';

export const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(ROOT, 'docs', 'evidence', 'candidate-automation.json');
export const DEFAULT_OUTPUT_PARENT = join(ROOT, 'dist', 'release-readiness');
export const CONTRACT_SCHEMA_VERSION = 9;
export const PERF_LEDGER_SCHEMA_VERSION = 1;
export const PERFORMANCE_CONFIRMATION_SCHEMA_VERSION = 2;
export const UI_BUDGET_SCHEMA_VERSION = 1;
export const UI_RECEIPT_SCHEMA_VERSION = 3;
export const UI_MEASUREMENT_POLICY = 'xcresult-duration-with-activity-boundary-exclusions-v2';
export const UI_HARNESS_NOISE_THRESHOLD_SECONDS = 1.0;
export const EXPECTED_PERFORMANCE_CONFIRMATION_RUNS = 3;
export const EXPECTED_PERFORMANCE_ARTIFACTS = Object.freeze([
  'host-readiness.json',
  'host-readiness-semantic.json',
  'host-readiness-spotlight.json',
  'ledger.json',
  'ledger.md',
  'scale.json',
  'semantic.json',
  'spotlight.json',
]);
export const EXPECTED_MODEL_CLASSES = Object.freeze([
  'DiarizationIntegrationTests',
  'FoundationModelIntegrationTests',
  'MeetingTypeDetectorIntegrationTests',
  'ObjectiveCheckDetectorShapeTests',
  'ParakeetIntegrationTests',
  'SentenceEmbedderIntegrationTests',
]);
export const EXPECTED_UPGRADE_RECOVERY_CLASSES = Object.freeze([
  'BackupFailureRecoveryStoreTests',
  'LibraryMarkdownBackupRecoveryStoreTests',
  'MeetingStoreLaunchRecoveryTests',
  'ProcessingJobPersistenceTests',
  'RecoverInterruptedMeetingsUseCaseTests',
  'RecoverLibraryMarkdownBackupTests',
  'StorageUpgradeTests',
]);
export const EXPECTED_RESOURCE_SCENARIOS = Object.freeze([
  'ask',
  'idle',
  'indexing',
  'recording',
  'recording-batch',
  'recording-indexing',
  'refine',
  'stop',
  'summary',
]);
// Spanish UI runs are manual and never qualify a candidate.
export const EXPECTED_UI_LOCALES = Object.freeze(['en']);
export const EXPECTED_LEAK_SCENARIOS = apuntadorLeakBaseline.EXPECTED_SCENARIOS;
export const EXPECTED_CONVERSATION_VOICES = Object.freeze(['Daniel', 'Paulina']);
export const EXPECTED_CONVERSATION_SEQUENCE = Object.freeze([
  'Daniel',
  'Paulina',
  'Daniel',
  'Paulina',
]);
export const EXPECTED_CONVERSATION_SILENCE_MILLISECONDS = 700;
export const MINIMUM_CONVERSATION_TURN_WORDS = 50;
export const MAXIMUM_CONVERSATION_TURN_WORDS = 90;
export const MINIMUM_CONVERSATION_DURATION_SECONDS = 60;
export const EXPECTED_CONTRACT_PATHS = Object.freeze({
  modelFixture: 'Fixtures/CandidateAutomation/public-model-lane-en-v1.txt',
  modelConversation: 'Fixtures/CandidateAutomation/public-diarization-en-es-v1.txt',
  performance: 'docs/evidence/perf-thresholds.json',
  resource: 'docs/evidence/resource-baseline-matrix.json',
  memoryLeaks: 'docs/evidence/apuntador-leak-baseline.json',
  ui: 'docs/evidence/ui-test-runtime-budget.json',
});
export const EXECUTED_PATTERN = /Executed\s+([0-9]+)\s+tests?,/;
export const SKIPPED_PATTERN = /([0-9]+)\s+tests?\s+skipped/;

const HEX_40 = /^[0-9a-f]{40}$/;
const HEX_64 = /^[0-9a-f]{64}$/;
const STRICT_INT = /^[-+]?[0-9]+$/;
// ignoreBOM keeps a leading BOM so strict JSON parsing rejects it, as Python's json.loads did.
const UTF8_DECODER = new TextDecoder('utf-8', {fatal: true, ignoreBOM: true});

export class CandidateAutomationError extends Error {
  constructor(message, options) {
    super(message, options);
    this.name = 'CandidateAutomationError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function isExactInteger(value) {
  return typeof value === 'number' && Number.isSafeInteger(value);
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

function setsEqual(left, right) {
  if (left.size !== right.size) {
    return false;
  }
  for (const item of left) {
    if (!right.has(item)) {
      return false;
    }
  }
  return true;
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

function formatFloat(value) {
  return Number.isInteger(value) ? value.toFixed(1) : String(value);
}

function pathStat(filePath) {
  try {
    return statSync(filePath);
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      return null;
    }
    throw error;
  }
}

function pathLstat(filePath) {
  try {
    return lstatSync(filePath);
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      return null;
    }
    throw error;
  }
}

function pathExists(filePath) {
  return pathLstat(filePath) !== null;
}

function unlinkIfPresent(filePath) {
  try {
    unlinkSync(filePath);
  } catch (error) {
    if (!error || error.code !== 'ENOENT') {
      throw error;
    }
  }
}

function expandHome(inputPath) {
  if (inputPath === '~') {
    return homedir();
  }
  if (inputPath.startsWith('~/')) {
    return join(homedir(), inputPath.slice(2));
  }
  return inputPath;
}

function readUtf8Strict(filePath) {
  return UTF8_DECODER.decode(readFileSync(filePath));
}

function findXmlText(node, localName) {
  if (!node || !Array.isArray(node.children)) {
    return null;
  }
  for (const child of node.children) {
    if (child.localName === localName) {
      return child.text ?? '';
    }
    const nested = findXmlText(child, localName);
    if (nested !== null) {
      return nested;
    }
  }
  return null;
}

function parseXmlInteger(raw) {
  if (typeof raw !== 'string') {
    throw new Error('missing integer');
  }
  const trimmed = raw.trim();
  if (!STRICT_INT.test(trimmed)) {
    throw new Error('invalid integer');
  }
  const parsed = Number.parseInt(trimmed, 10);
  if (!Number.isSafeInteger(parsed)) {
    throw new Error('integer out of range');
  }
  return parsed;
}

function parseXmlFloat(raw) {
  if (typeof raw !== 'string') {
    throw new Error('missing float');
  }
  const trimmed = raw.trim();
  if (trimmed.length === 0) {
    throw new Error('empty float');
  }
  const parsed = Number(trimmed);
  if (Number.isNaN(parsed)) {
    throw new Error('invalid float');
  }
  return parsed;
}

export function exactSchemaVersion(value, expected, label) {
  if (!isExactInteger(value) || value !== expected) {
    throw new CandidateAutomationError(`${label} must be ${expected}`);
  }
}

export function utcNow() {
  return new Date().toISOString();
}

export function exactObject(value, label, required, optional = []) {
  if (!isPlainObject(value)) {
    throw new CandidateAutomationError(`${label} must be an object`);
  }
  const requiredSet = new Set(required);
  const allowedSet = new Set([...requiredSet, ...optional]);
  const missing = [...requiredSet]
    .filter((key) => !Object.prototype.hasOwnProperty.call(value, key))
    .sort(compareCodePoints);
  const extra = Object.keys(value)
    .filter((key) => !allowedSet.has(key))
    .sort(compareCodePoints);
  if (missing.length > 0) {
    throw new CandidateAutomationError(`${label} is missing keys: ${missing.join(', ')}`);
  }
  if (extra.length > 0) {
    throw new CandidateAutomationError(`${label} contains forbidden keys: ${extra.join(', ')}`);
  }
  return value;
}

export function stringList(value, label) {
  if (!Array.isArray(value) || value.length === 0) {
    throw new CandidateAutomationError(`${label} must be a non-empty array`);
  }
  if (value.some((item) => typeof item !== 'string' || item.length === 0)) {
    throw new CandidateAutomationError(`${label} must contain non-empty strings`);
  }
  if (new Set(value).size !== value.length) {
    throw new CandidateAutomationError(`${label} contains duplicates`);
  }
  return [...value];
}

export function finiteNonnegative(value, label) {
  if (typeof value !== 'number') {
    throw new CandidateAutomationError(`${label} must be numeric`);
  }
  if (!Number.isFinite(value) || value < 0) {
    throw new CandidateAutomationError(`${label} must be finite and non-negative`);
  }
  return value;
}

export function parsePublicConversation(text) {
  if (typeof text !== 'string' || text.length < 160 || text.length > 3_000) {
    throw new CandidateAutomationError('candidate conversation fixture must be bounded');
  }
  const pattern =
    /^\s*\[\[voice Daniel\]\]\s*([\s\S]*?)\s*\[\[slnc 700\]\]\s*\[\[voice Paulina\]\]\s*([\s\S]*?)\s*\[\[slnc 700\]\]\s*\[\[voice Daniel\]\]\s*([\s\S]*?)\s*\[\[slnc 700\]\]\s*\[\[voice Paulina\]\]\s*([\s\S]*?)\s*$/;
  const match = pattern.exec(text);
  if (!match) {
    throw new CandidateAutomationError(
      'candidate conversation fixture must have four bounded, '
      + 'long, alternating Daniel/Paulina turns',
    );
  }
  const turns = EXPECTED_CONVERSATION_SEQUENCE.map((voice, index) => [
    voice,
    match[index + 1].trim(),
  ]);
  const wordCounts = turns.map(([, turn]) => (turn.length === 0 ? 0 : turn.split(/\s+/).length));
  if (
    turns.some(([, turn]) => turn.includes('[[') || turn.includes(']]'))
    || wordCounts.some(
      (count) => count < MINIMUM_CONVERSATION_TURN_WORDS || count > MAXIMUM_CONVERSATION_TURN_WORDS,
    )
  ) {
    throw new CandidateAutomationError(
      'candidate conversation fixture must have four bounded, '
      + 'long, alternating Daniel/Paulina turns',
    );
  }
  return turns;
}

export function loadJson(filePath, label, maximumBytes = 2 * 1024 * 1024) {
  const stat = pathStat(filePath);
  if (!stat || !stat.isFile()) {
    throw new CandidateAutomationError(`${label} not found: ${filePath}`);
  }
  if (stat.size > maximumBytes) {
    throw new CandidateAutomationError(`${label} exceeds the size limit`);
  }
  let text;
  try {
    text = readUtf8Strict(filePath);
  } catch (error) {
    if (error instanceof TypeError) {
      throw new CandidateAutomationError(`${label} is not valid UTF-8 JSON`, {cause: error});
    }
    throw error;
  }
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new CandidateAutomationError(`${label} repeats key: ${error.key}`, {cause: error});
    }
    if (error instanceof SyntaxError) {
      throw new CandidateAutomationError(`${label} is not valid UTF-8 JSON`, {cause: error});
    }
    throw error;
  }
}

export function trackedPath(root, raw, label, expected) {
  if (raw !== expected) {
    throw new CandidateAutomationError(`${label} must be ${expected}`);
  }
  const resolvedRoot = pathExists(root) ? realpathSync(root) : resolve(root);
  const candidate = resolve(root, expected);
  const resolved = pathExists(candidate) ? realpathSync(candidate) : candidate;
  const rel = relative(resolvedRoot, resolved);
  if (rel.startsWith('..') || isAbsolute(rel)) {
    throw new CandidateAutomationError(`${label} escapes the repository`);
  }
  const stat = pathStat(resolved);
  if (!stat || !stat.isFile()) {
    throw new CandidateAutomationError(`${label} does not exist: ${resolved}`);
  }
  return resolved;
}

export function validateContract(document, root = ROOT) {
  const contract = exactObject(document, 'candidate contract', [
    'schemaVersion',
    'kind',
    'proofs',
    'modelFixture',
    'modelGatedTestClasses',
    'upgradeRecoveryTestClasses',
    'performance',
    'resource',
    'memoryLeaks',
    'ui',
  ]);
  exactSchemaVersion(
    contract.schemaVersion,
    CONTRACT_SCHEMA_VERSION,
    'candidate contract.schemaVersion',
  );
  if (contract.kind !== 'candidate-automation-contract') {
    throw new CandidateAutomationError(
      'candidate contract.kind must be candidate-automation-contract',
    );
  }

  const modelFixture = exactObject(contract.modelFixture, 'candidate contract.modelFixture', [
    'text',
    'conversationText',
    'conversationVoices',
    'systemVoice',
    'rateWordsPerMinute',
  ]);
  const modelFixturePath = trackedPath(
    root,
    modelFixture.text,
    'candidate contract.modelFixture.text',
    EXPECTED_CONTRACT_PATHS.modelFixture,
  );
  const conversationFixturePath = trackedPath(
    root,
    modelFixture.conversationText,
    'candidate contract.modelFixture.conversationText',
    EXPECTED_CONTRACT_PATHS.modelConversation,
  );
  if (
    !arraysEqual(
      stringList(
        modelFixture.conversationVoices,
        'candidate contract.modelFixture.conversationVoices',
      ),
      EXPECTED_CONVERSATION_VOICES,
    )
  ) {
    throw new CandidateAutomationError(
      'candidate contract.modelFixture.conversationVoices drifted',
    );
  }
  let spokenText;
  let conversationText;
  try {
    spokenText = readUtf8Strict(modelFixturePath);
    conversationText = readUtf8Strict(conversationFixturePath);
  } catch (error) {
    throw new CandidateAutomationError('candidate model fixture text is unreadable', {
      cause: error,
    });
  }
  if (spokenText.length < 80 || spokenText.length > 2_000 || spokenText.includes('[[')) {
    throw new CandidateAutomationError(
      'candidate spoken fixture text is empty, unbounded, or directive-bearing',
    );
  }
  const conversationTurns = parsePublicConversation(conversationText);
  if (modelFixture.systemVoice !== 'Samantha') {
    throw new CandidateAutomationError(
      'candidate contract.modelFixture.systemVoice must be Samantha',
    );
  }
  const fixtureRate = modelFixture.rateWordsPerMinute;
  if (!isExactInteger(fixtureRate) || fixtureRate !== 170) {
    throw new CandidateAutomationError(
      'candidate contract.modelFixture.rateWordsPerMinute must be 170',
    );
  }

  const expectedProofs = [...releaseReliability.QUALIFICATION_RECEIPTS['candidate-automation'].proofs];
  if (!arraysEqual(stringList(contract.proofs, 'candidate contract.proofs'), expectedProofs)) {
    throw new CandidateAutomationError(
      'candidate contract.proofs must match the release-admission scope exactly',
    );
  }
  if (
    !arraysEqual(
      stringList(contract.modelGatedTestClasses, 'candidate contract.modelGatedTestClasses'),
      EXPECTED_MODEL_CLASSES,
    )
  ) {
    throw new CandidateAutomationError('candidate contract model classes drifted');
  }
  if (
    !arraysEqual(
      stringList(
        contract.upgradeRecoveryTestClasses,
        'candidate contract.upgradeRecoveryTestClasses',
      ),
      EXPECTED_UPGRADE_RECOVERY_CLASSES,
    )
  ) {
    throw new CandidateAutomationError('candidate contract upgrade/recovery classes drifted');
  }

  const performance = exactObject(contract.performance, 'candidate contract.performance', [
    'thresholdContract',
    'binaryPolicy',
    'confirmationRuns',
    'hostReadiness',
    'requiredMeasuredMetricIDs',
    'allowedNotMeasuredMetricIDs',
    'acceptedMeasuredStates',
  ]);
  if (performance.binaryPolicy !== 'single-exact-release-build-sha256-v1') {
    throw new CandidateAutomationError(
      'candidate performance binary policy must require one exact Release build',
    );
  }
  const hostReadiness = exactObject(
    performance.hostReadiness,
    'candidate contract.performance.hostReadiness',
    [
      'version',
      'maximumWaitSeconds',
      'sampleIntervalSeconds',
      'requiredConsecutiveSamples',
      'maximumCPUCapacityFraction',
      'maximumLoadPerProcessor',
      'maximumInterferenceCPUPercent',
      'recognizedInterferenceClasses',
      'requiresNoPortavozApp',
      'throughputCalibration',
    ],
  );
  if (hostReadiness.version !== perfHostReadiness.POLICY_VERSION) {
    throw new CandidateAutomationError(
      'candidate performance host-readiness policy version drifted',
    );
  }
  if (hostReadiness.requiresNoPortavozApp !== true) {
    throw new CandidateAutomationError(
      'candidate performance host-readiness must exclude Portavoz app runtimes',
    );
  }
  if (
    !arraysEqual(
      stringList(
        hostReadiness.recognizedInterferenceClasses,
        'candidate contract.performance.hostReadiness.recognizedInterferenceClasses',
      ),
      perfHostReadiness.INTERFERENCE_CLASSES,
    )
  ) {
    throw new CandidateAutomationError(
      'candidate performance host-readiness interference classes drifted',
    );
  }
  const calibration = exactObject(
    hostReadiness.throughputCalibration,
    'candidate contract.performance.hostReadiness.throughputCalibration',
    [
      'version',
      'sampleCount',
      'bytesPerSample',
      'maximumWallMilliseconds',
      'maximumCPUMilliseconds',
      'maximumDispersionRatio',
    ],
  );
  if (calibration.version !== perfHostReadiness.CALIBRATION_VERSION) {
    throw new CandidateAutomationError(
      'candidate performance throughput-calibration version drifted',
    );
  }
  let readinessPolicy;
  try {
    readinessPolicy = new perfHostReadiness.ReadinessPolicy({
      maximumWaitSeconds: hostReadiness.maximumWaitSeconds,
      sampleIntervalSeconds: hostReadiness.sampleIntervalSeconds,
      requiredConsecutiveSamples: hostReadiness.requiredConsecutiveSamples,
      maximumCpuCapacityFraction: hostReadiness.maximumCPUCapacityFraction,
      maximumLoadPerProcessor: hostReadiness.maximumLoadPerProcessor,
      maximumInterferenceCpuPercent: hostReadiness.maximumInterferenceCPUPercent,
      calibrationSampleCount: calibration.sampleCount,
      calibrationBytesPerSample: calibration.bytesPerSample,
      maximumCalibrationWallMilliseconds: calibration.maximumWallMilliseconds,
      maximumCalibrationCpuMilliseconds: calibration.maximumCPUMilliseconds,
      maximumCalibrationDispersionRatio: calibration.maximumDispersionRatio,
    }).validate();
  } catch (error) {
    if (error instanceof perfHostReadiness.ReadinessError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  if (
    readinessPolicy.sampleIntervalSeconds !== perfHostReadiness.DEFAULT_SAMPLE_INTERVAL_SECONDS
    || readinessPolicy.requiredConsecutiveSamples
      !== perfHostReadiness.DEFAULT_REQUIRED_CONSECUTIVE_SAMPLES
  ) {
    throw new CandidateAutomationError(
      'candidate performance host-readiness must use the dense passive window',
    );
  }
  if (!deepEqual(new perfHostReadiness.ReadinessPolicy().document(), hostReadiness)) {
    throw new CandidateAutomationError(
      'candidate performance host-readiness must match the current policy exactly',
    );
  }

  const performancePath = trackedPath(
    root,
    performance.thresholdContract,
    'candidate contract.performance.thresholdContract',
    EXPECTED_CONTRACT_PATHS.performance,
  );
  let thresholdContract = loadJson(performancePath, 'performance threshold contract');
  try {
    thresholdContract = resourceBaseline.objectShape(
      thresholdContract,
      'performance threshold contract',
      ['schemaVersion', 'metrics'],
      ['authority', 'baselines', 'description', 'regression', 'stability'],
    );
  } catch (error) {
    if (error instanceof resourceBaseline.ResourceBaselineError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  exactSchemaVersion(
    thresholdContract.schemaVersion,
    PERF_LEDGER_SCHEMA_VERSION,
    'performance threshold contract.schemaVersion',
  );
  const regression = exactObject(
    thresholdContract.regression,
    'performance threshold contract.regression',
    ['latencyToleranceFraction', 'footprintToleranceFraction', 'confirmationRuns'],
    ['note'],
  );
  const confirmationRuns = performance.confirmationRuns;
  const thresholdConfirmationRuns = regression.confirmationRuns;
  if (
    !isExactInteger(confirmationRuns)
    || confirmationRuns !== EXPECTED_PERFORMANCE_CONFIRMATION_RUNS
    || !isExactInteger(thresholdConfirmationRuns)
    || thresholdConfirmationRuns !== confirmationRuns
  ) {
    throw new CandidateAutomationError(
      'candidate performance confirmation runs must match the tracked '
      + 'three-run PERF-008 contract',
    );
  }
  const rawMetrics = thresholdContract.metrics;
  if (!Array.isArray(rawMetrics) || rawMetrics.length === 0) {
    throw new CandidateAutomationError(
      'performance threshold contract.metrics must be a non-empty array',
    );
  }
  const thresholdIds = [];
  for (let index = 0; index < rawMetrics.length; index += 1) {
    const metric = rawMetrics[index];
    if (!isPlainObject(metric) || typeof metric.id !== 'string') {
      throw new CandidateAutomationError(
        `performance threshold contract.metrics[${index}].id is invalid`,
      );
    }
    thresholdIds.push(metric.id);
  }
  if (new Set(thresholdIds).size !== thresholdIds.length) {
    throw new CandidateAutomationError('performance threshold contract repeats metrics');
  }
  const requiredMetrics = stringList(
    performance.requiredMeasuredMetricIDs,
    'candidate contract.performance.requiredMeasuredMetricIDs',
  );
  const allowedUnmeasured = stringList(
    performance.allowedNotMeasuredMetricIDs,
    'candidate contract.performance.allowedNotMeasuredMetricIDs',
  );
  const requiredSet = new Set(requiredMetrics);
  const allowedSet = new Set(allowedUnmeasured);
  for (const id of requiredSet) {
    if (allowedSet.has(id)) {
      throw new CandidateAutomationError(
        'candidate performance measured and unmeasured sets overlap',
      );
    }
  }
  const combinedMetrics = new Set([...requiredSet, ...allowedSet]);
  if (!setsEqual(combinedMetrics, new Set(thresholdIds))) {
    throw new CandidateAutomationError(
      'candidate performance policy must partition every threshold metric',
    );
  }
  const acceptedStates = stringList(
    performance.acceptedMeasuredStates,
    'candidate contract.performance.acceptedMeasuredStates',
  );
  if (!setsEqual(new Set(acceptedStates), new Set(['pass', 'diagnostic']))) {
    throw new CandidateAutomationError(
      'candidate performance accepted states must be diagnostic and pass',
    );
  }

  const resource = exactObject(contract.resource, 'candidate contract.resource', [
    'contract',
    'samplesPerScenario',
    'requiredScenarios',
  ]);
  const resourcePath = trackedPath(
    root,
    resource.contract,
    'candidate contract.resource.contract',
    EXPECTED_CONTRACT_PATHS.resource,
  );
  let resourceContract;
  try {
    resourceContract = resourceBaseline.validateContract(
      resourceBaseline.loadJson(resourcePath, 'resource contract'),
    );
  } catch (error) {
    if (error instanceof resourceBaseline.ResourceBaselineError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  const sampleCount = resource.samplesPerScenario;
  if (!isExactInteger(sampleCount)) {
    throw new CandidateAutomationError(
      'candidate contract.resource.samplesPerScenario must be an integer',
    );
  }
  if (sampleCount !== resourceContract.minimumSamples) {
    throw new CandidateAutomationError(
      'candidate resource sample count must match the accepted minimum',
    );
  }
  const scenarios = stringList(
    resource.requiredScenarios,
    'candidate contract.resource.requiredScenarios',
  );
  if (!arraysEqual(scenarios, EXPECTED_RESOURCE_SCENARIOS)) {
    throw new CandidateAutomationError('candidate resource scenarios drifted');
  }
  if (!setsEqual(new Set(scenarios), new Set(Object.keys(resourceContract.scenarios)))) {
    throw new CandidateAutomationError(
      'candidate resource scenarios must cover the resource contract',
    );
  }

  const memoryLeaks = exactObject(contract.memoryLeaks, 'candidate contract.memoryLeaks', [
    'contract',
    'requiredScenarios',
    'scenarioIterations',
  ]);
  const leakContractPath = trackedPath(
    root,
    memoryLeaks.contract,
    'candidate contract.memoryLeaks.contract',
    EXPECTED_CONTRACT_PATHS.memoryLeaks,
  );
  let leakContract;
  try {
    leakContract = apuntadorLeakBaseline.validateContract(
      apuntadorLeakBaseline.loadJson(leakContractPath, 'candidate leak contract'),
    );
  } catch (error) {
    if (error instanceof apuntadorLeakBaseline.ApuntadorLeakBaselineError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  const leakScenarios = stringList(
    memoryLeaks.requiredScenarios,
    'candidate contract.memoryLeaks.requiredScenarios',
  );
  if (
    !arraysEqual(leakScenarios, EXPECTED_LEAK_SCENARIOS)
    || !arraysEqual(leakScenarios, leakContract.orderedScenarioIDs)
  ) {
    throw new CandidateAutomationError('candidate leak scenarios drifted');
  }
  const leakIterations = exactObject(
    memoryLeaks.scenarioIterations,
    'candidate contract.memoryLeaks.scenarioIterations',
    EXPECTED_LEAK_SCENARIOS,
  );
  for (const identifier of EXPECTED_LEAK_SCENARIOS) {
    const iterations = leakIterations[identifier];
    if (
      !isExactInteger(iterations)
      || iterations !== leakContract.scenarios[identifier].iterations
    ) {
      throw new CandidateAutomationError(
        'candidate leak iterations must match the tracked contract',
      );
    }
  }

  const ui = exactObject(contract.ui, 'candidate contract.ui', ['budget', 'locales']);
  const uiBudgetPath = trackedPath(
    root,
    ui.budget,
    'candidate contract.ui.budget',
    EXPECTED_CONTRACT_PATHS.ui,
  );
  const locales = stringList(ui.locales, 'candidate contract.ui.locales');
  if (!arraysEqual(locales, EXPECTED_UI_LOCALES)) {
    throw new CandidateAutomationError('candidate UI locales must be exactly en');
  }

  return {
    proofs: expectedProofs,
    modelFixture: {
      textPath: modelFixturePath,
      conversationTextPath: conversationFixturePath,
      conversationVoices: [...EXPECTED_CONVERSATION_VOICES],
      conversationTurns,
      conversationSilenceMilliseconds: EXPECTED_CONVERSATION_SILENCE_MILLISECONDS,
      systemVoice: 'Samantha',
      rateWordsPerMinute: fixtureRate,
    },
    modelClasses: [...EXPECTED_MODEL_CLASSES],
    upgradeRecoveryClasses: [...EXPECTED_UPGRADE_RECOVERY_CLASSES],
    performance: {
      thresholdContract: performancePath,
      binaryPolicy: performance.binaryPolicy,
      confirmationRuns,
      hostReadiness: readinessPolicy.document(),
      requiredMeasuredMetricIDs: requiredMetrics,
      allowedNotMeasuredMetricIDs: allowedUnmeasured,
      acceptedMeasuredStates: acceptedStates,
    },
    resource: {
      contractPath: resourcePath,
      contract: resourceContract,
      samplesPerScenario: sampleCount,
      requiredScenarios: scenarios,
    },
    memoryLeaks: {
      contractPath: leakContractPath,
      contract: leakContract,
      scenarioIterations: {...leakIterations},
      requiredScenarios: leakScenarios,
    },
    ui: {
      budgetPath: uiBudgetPath,
      locales,
    },
  };
}

export function loadContract(filePath = DEFAULT_CONTRACT, root = ROOT) {
  return validateContract(loadJson(filePath, 'candidate contract'), root);
}

export function candidatePerformanceReadinessPolicy(contract) {
  const policy = contract.performance.hostReadiness;
  const calibration = policy.throughputCalibration;
  return new perfHostReadiness.ReadinessPolicy({
    maximumWaitSeconds: policy.maximumWaitSeconds,
    sampleIntervalSeconds: policy.sampleIntervalSeconds,
    requiredConsecutiveSamples: policy.requiredConsecutiveSamples,
    maximumCpuCapacityFraction: policy.maximumCPUCapacityFraction,
    maximumLoadPerProcessor: policy.maximumLoadPerProcessor,
    maximumInterferenceCpuPercent: policy.maximumInterferenceCPUPercent,
    calibrationSampleCount: calibration.sampleCount,
    calibrationBytesPerSample: calibration.bytesPerSample,
    maximumCalibrationWallMilliseconds: calibration.maximumWallMilliseconds,
    maximumCalibrationCpuMilliseconds: calibration.maximumCPUMilliseconds,
    maximumCalibrationDispersionRatio: calibration.maximumDispersionRatio,
  }).validate();
}

export function validateReleaseIdentity(release, {version, build, commit, label}) {
  const expected = {version, build, commit};
  if (!deepEqual(release, expected)) {
    throw new CandidateAutomationError(`${label} release identity does not match`);
  }
}

export function validateDeterministicReceipt(filePath, {version, build, commit}) {
  let release;
  let proofs;
  try {
    [, release, proofs] = releaseReliability.validateDeterministicReceipt(
      loadJson(filePath, 'deterministic receipt'),
    );
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  validateReleaseIdentity(release, {
    version,
    build,
    commit,
    label: 'deterministic receipt',
  });
  const failed = Object.entries(proofs)
    .filter(([, state]) => state !== 'pass')
    .map(([identifier]) => identifier)
    .sort(compareCodePoints);
  if (failed.length > 0) {
    throw new CandidateAutomationError(`deterministic receipt did not pass: ${failed.join(', ')}`);
  }
}

export function validatedPerformanceLedger(
  filePath,
  contract,
  {allowRegressionCandidates = false} = {},
) {
  const ledger = exactObject(
    loadJson(filePath, 'performance ledger'),
    'performance ledger',
    ['schemaVersion', 'authority', 'metrics', 'summary'],
    // Allow authorityReason so non-authoritative ledgers surface their host
    // reason directly instead of failing early on schema keys.
    ['generatedAt', 'host', 'toolchain', 'comparability', 'authorityReason'],
  );
  exactSchemaVersion(
    ledger.schemaVersion,
    PERF_LEDGER_SCHEMA_VERSION,
    'performance ledger.schemaVersion',
  );
  if (ledger.authority !== 'authoritative') {
    const reason = ledger.authorityReason;
    const detail = typeof reason === 'string' && reason.length > 0 ? `: ${reason}` : '';
    throw new CandidateAutomationError(`performance ledger is not authoritative${detail}`);
  }
  if (Object.prototype.hasOwnProperty.call(ledger, 'authorityReason')) {
    throw new CandidateAutomationError(
      'performance ledger: an authoritative ledger must not carry an authorityReason',
    );
  }
  if (!isPlainObject(ledger.host) || Object.keys(ledger.host).length === 0) {
    throw new CandidateAutomationError('performance ledger has no host identity');
  }
  if (!isPlainObject(ledger.toolchain) || Object.keys(ledger.toolchain).length === 0) {
    throw new CandidateAutomationError('performance ledger has no toolchain identity');
  }
  if (Object.prototype.hasOwnProperty.call(ledger, 'generatedAt')) {
    try {
      releaseReliability.timestamp(ledger.generatedAt, 'performance ledger.generatedAt');
    } catch (error) {
      if (error instanceof releaseReliability.ReliabilityError) {
        throw new CandidateAutomationError(error.message, {cause: error});
      }
      throw error;
    }
  }

  const metrics = ledger.metrics;
  if (!Array.isArray(metrics)) {
    throw new CandidateAutomationError('performance ledger.metrics must be an array');
  }
  const byIdentifier = new Map();
  const statusCounts = new Map();
  for (let index = 0; index < metrics.length; index += 1) {
    const rawMetric = metrics[index];
    if (!isPlainObject(rawMetric)) {
      throw new CandidateAutomationError(`performance ledger.metrics[${index}] must be an object`);
    }
    const identifier = rawMetric.id;
    const status = rawMetric.status;
    if (typeof identifier !== 'string' || typeof status !== 'string') {
      throw new CandidateAutomationError(
        `performance ledger.metrics[${index}] has invalid identity or status`,
      );
    }
    if (byIdentifier.has(identifier)) {
      throw new CandidateAutomationError(`performance ledger repeats metric: ${identifier}`);
    }
    byIdentifier.set(identifier, rawMetric);
    statusCounts.set(status, (statusCounts.get(status) ?? 0) + 1);
  }

  const policy = contract.performance;
  const required = new Set(policy.requiredMeasuredMetricIDs);
  const allowedUnmeasured = new Set(policy.allowedNotMeasuredMetricIDs);
  if (!setsEqual(new Set(byIdentifier.keys()), new Set([...required, ...allowedUnmeasured]))) {
    throw new CandidateAutomationError(
      'performance ledger metric inventory does not match the candidate contract',
    );
  }
  const acceptedStates = new Set(policy.acceptedMeasuredStates);
  for (const identifier of [...required].sort(compareCodePoints)) {
    const metric = byIdentifier.get(identifier);
    const status = metric.status;
    if (
      !acceptedStates.has(status)
      && !(allowRegressionCandidates && status === 'regression-candidate')
    ) {
      throw new CandidateAutomationError(
        `performance metric ${identifier} has blocking state ${status}`,
      );
    }
    finiteNonnegative(metric.measured, `performance metric ${identifier}.measured`);
  }
  for (const identifier of [...allowedUnmeasured].sort(compareCodePoints)) {
    if (byIdentifier.get(identifier).status !== 'not-measured') {
      throw new CandidateAutomationError(
        `performance metric ${identifier} must be explicitly not-measured`,
      );
    }
  }

  const summary = exactObject(ledger.summary, 'performance ledger.summary', [
    'failures',
    'regressionCandidates',
    'notMeasured',
    'unresolved',
    'unstable',
    'dispersed',
  ]);
  const expectedSummary = {
    failures: statusCounts.get('fail') ?? 0,
    regressionCandidates: statusCounts.get('regression-candidate') ?? 0,
    notMeasured: statusCounts.get('not-measured') ?? 0,
    unresolved: statusCounts.get('unresolved') ?? 0,
    unstable: statusCounts.get('unstable') ?? 0,
  };
  for (const [key, expected] of Object.entries(expectedSummary)) {
    const value = summary[key];
    if (!isExactInteger(value) || value !== expected) {
      throw new CandidateAutomationError(`performance ledger.summary.${key} is inconsistent`);
    }
  }
  for (const key of ['failures', 'unresolved', 'unstable']) {
    if (summary[key] !== 0) {
      throw new CandidateAutomationError('performance ledger contains blocking results');
    }
  }
  if (summary.regressionCandidates !== 0 && !allowRegressionCandidates) {
    throw new CandidateAutomationError('performance ledger contains blocking results');
  }
  if (summary.notMeasured !== allowedUnmeasured.size) {
    throw new CandidateAutomationError(
      'performance ledger not-measured count does not match policy',
    );
  }
  if (
    !isExactInteger(summary.dispersed)
    || summary.dispersed < 0
    || summary.dispersed > metrics.length
  ) {
    throw new CandidateAutomationError(
      'performance ledger.summary.dispersed is outside the metric inventory',
    );
  }
  return ledger;
}

export function validatePerformanceLedger(filePath, contract) {
  validatedPerformanceLedger(filePath, contract);
}

export function performanceCandidateMetricIds(ledger) {
  return ledger.metrics
    .filter((metric) => metric.status === 'regression-candidate')
    .map((metric) => metric.id)
    .sort(compareCodePoints);
}

function runKeySet(runs) {
  if (runs instanceof Map) {
    return new Set(runs.keys());
  }
  return new Set(Object.keys(runs).map((key) => Number(key)));
}

export function validateResourceReceipt(
  filePath,
  contract,
  {version, build, commit, profile, validateReceiptFn = resourceBaseline.validateReceipt} = {},
) {
  const policy = contract.resource;
  let receipt;
  try {
    receipt = validateReceiptFn(
      loadJson(filePath, 'resource receipt'),
      policy.contract,
      'resource receipt',
    );
  } catch (error) {
    if (error instanceof resourceBaseline.ResourceBaselineError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  const resourceBuild = {...receipt.build};
  const configuration = resourceBuild.configuration;
  delete resourceBuild.configuration;
  if (configuration !== 'release') {
    throw new CandidateAutomationError('resource receipt is not a Release build');
  }
  validateReleaseIdentity(resourceBuild, {
    version,
    build,
    commit,
    label: 'resource receipt',
  });
  if (receipt.host.profile !== profile) {
    throw new CandidateAutomationError('resource receipt host profile does not match');
  }
  const scenarios = receipt.scenarios;
  if (!setsEqual(new Set(Object.keys(scenarios)), new Set(policy.requiredScenarios))) {
    throw new CandidateAutomationError('resource receipt scenario inventory does not match');
  }
  const expectedSamples = policy.samplesPerScenario;
  const expectedRuns = new Set(Array.from({length: expectedSamples}, (_, index) => index + 1));
  for (const identifier of policy.requiredScenarios) {
    const scenario = scenarios[identifier];
    if (!setsEqual(runKeySet(scenario.runs), expectedRuns)) {
      throw new CandidateAutomationError(
        `resource scenario ${identifier} must have exact runs 1...${expectedSamples}`,
      );
    }
    let row;
    try {
      row = resourceBaseline.scenarioRow(
        profile,
        identifier,
        scenario,
        expectedSamples,
        policy.contract.maximumTimingRatio,
        policy.contract.minimumBlockingTimingDelta,
      );
    } catch (error) {
      if (error instanceof resourceBaseline.ResourceBaselineError) {
        throw new CandidateAutomationError(error.message, {cause: error});
      }
      throw error;
    }
    if (row.state !== 'pass') {
      throw new CandidateAutomationError(
        `resource scenario ${identifier} has blocking state ${row.state}`,
      );
    }
  }
  const askPipeline = receipt.askPipeline;
  let askRow;
  try {
    askRow = resourceBaseline.askPipelineRow(
      profile,
      askPipeline,
      expectedSamples,
      policy.contract.maximumTimingRatio,
      policy.contract.minimumBlockingTimingDelta,
    );
  } catch (error) {
    if (error instanceof resourceBaseline.ResourceBaselineError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  if (askRow.state !== 'pass') {
    throw new CandidateAutomationError(
      `resource Ask pipeline has blocking state ${askRow.state}`,
    );
  }
  const askRuns = runKeySet(askPipeline.runs);
  if (!setsEqual(askRuns, expectedRuns)) {
    throw new CandidateAutomationError(
      `resource Ask pipeline must have exact runs 1...${expectedSamples}`,
    );
  }
  if (!setsEqual(askRuns, runKeySet(scenarios.ask.runs))) {
    throw new CandidateAutomationError(
      'resource Ask pipeline runs do not match the Ask samples',
    );
  }
}

export function validateMemoryLeakReceipt(filePath, contract, {version, build, commit}) {
  const policy = contract.memoryLeaks;
  let receipt;
  try {
    receipt = apuntadorLeakBaseline.validateReceipt(
      apuntadorLeakBaseline.loadJson(filePath, 'memory leak receipt'),
      policy.contract,
    );
  } catch (error) {
    if (error instanceof apuntadorLeakBaseline.ApuntadorLeakBaselineError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  validateReleaseIdentity(receipt.release, {
    version,
    build,
    commit,
    label: 'memory leak receipt',
  });
  if (
    !arraysEqual(
      receipt.scenarios.map((row) => row.id),
      policy.requiredScenarios,
    )
  ) {
    throw new CandidateAutomationError('memory leak receipt scenario inventory does not match');
  }
}

export function validateLongCapture(filePath, commit) {
  try {
    longCaptureEvidence.validateReport(
      loadJson(filePath, 'long-capture receipt', 512 * 1024),
      commit,
    );
  } catch (error) {
    if (error instanceof longCaptureEvidence.EvidenceError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
}

export function validateUiReceipts(resultsRoot, contract) {
  const uiPolicy = contract.ui;
  const budget = exactObject(
    loadJson(uiPolicy.budgetPath, 'UI runtime budget'),
    'UI runtime budget',
    ['schemaVersion', 'catalog', 'fullSuite', 'testBudgetsSeconds'],
    ['historicalBaseline', 'qualifiedCandidate'],
  );
  exactSchemaVersion(
    budget.schemaVersion,
    UI_BUDGET_SCHEMA_VERSION,
    'UI runtime budget.schemaVersion',
  );
  const catalog = exactObject(budget.catalog, 'UI runtime budget.catalog', ['expectedCaseCount']);
  const expectedCount = catalog.expectedCaseCount;
  if (!isExactInteger(expectedCount)) {
    throw new CandidateAutomationError('UI expected case count must be an integer');
  }
  const rawTestBudgets = budget.testBudgetsSeconds;
  if (!isPlainObject(rawTestBudgets)) {
    throw new CandidateAutomationError('UI test budgets must be an object');
  }
  const expectedIdentifiers = new Set(Object.keys(rawTestBudgets));
  if (expectedIdentifiers.size !== expectedCount) {
    throw new CandidateAutomationError(
      'UI budget inventory does not match its expected case count',
    );
  }

  const buildDurations = [];
  for (const locale of uiPolicy.locales) {
    const receipt = exactObject(
      loadJson(join(resultsRoot, `${locale}-runtime.json`), `${locale} UI receipt`),
      `${locale} UI receipt`,
      [
        'schemaVersion',
        'locale',
        'selectorCount',
        'caseCount',
        'buildDurationSeconds',
        'testWallDurationSeconds',
        'testDurationSeconds',
        'p50Seconds',
        'p95Seconds',
        'maximumSeconds',
        'budgetStatus',
        'budgetViolations',
        'measurementPolicy',
        'runtimeAdjustments',
        'tests',
      ],
    );
    exactSchemaVersion(
      receipt.schemaVersion,
      UI_RECEIPT_SCHEMA_VERSION,
      `${locale} UI receipt.schemaVersion`,
    );
    if (receipt.locale !== locale) {
      throw new CandidateAutomationError(`${locale} UI receipt locale does not match`);
    }
    if (receipt.measurementPolicy !== UI_MEASUREMENT_POLICY) {
      throw new CandidateAutomationError(
        `${locale} UI receipt measurement policy does not match`,
      );
    }
    if (!isExactInteger(receipt.selectorCount) || receipt.selectorCount !== 0) {
      throw new CandidateAutomationError(`${locale} UI receipt is not a complete-catalog run`);
    }
    if (receipt.caseCount !== expectedCount) {
      throw new CandidateAutomationError(
        `${locale} UI receipt has ${receipt.caseCount} cases; expected ${expectedCount}`,
      );
    }
    if (
      receipt.budgetStatus !== 'passed'
      || !Array.isArray(receipt.budgetViolations)
      || receipt.budgetViolations.length !== 0
    ) {
      throw new CandidateAutomationError(`${locale} UI receipt failed its budget`);
    }
    buildDurations.push(
      finiteNonnegative(
        receipt.buildDurationSeconds,
        `${locale} UI receipt.buildDurationSeconds`,
      ),
    );
    for (const key of [
      'testWallDurationSeconds',
      'testDurationSeconds',
      'p50Seconds',
      'p95Seconds',
      'maximumSeconds',
    ]) {
      finiteNonnegative(receipt[key], `${locale} UI receipt.${key}`);
    }
    const tests = receipt.tests;
    if (!Array.isArray(tests) || tests.length !== expectedCount) {
      throw new CandidateAutomationError(
        `${locale} UI receipt tests do not match the full catalog`,
      );
    }
    const identifiers = new Set();
    const testsByIdentifier = new Map();
    for (let index = 0; index < tests.length; index += 1) {
      const test = exactObject(tests[index], `${locale} UI receipt.tests[${index}]`, [
        'identifier',
        'durationSeconds',
        'result',
      ]);
      const identifier = test.identifier;
      if (typeof identifier !== 'string' || identifier.length === 0) {
        throw new CandidateAutomationError(
          `${locale} UI receipt.tests[${index}].identifier is invalid`,
        );
      }
      if (identifiers.has(identifier)) {
        throw new CandidateAutomationError(`${locale} UI receipt repeats test: ${identifier}`);
      }
      identifiers.add(identifier);
      testsByIdentifier.set(identifier, test);
      finiteNonnegative(
        test.durationSeconds,
        `${locale} UI receipt test ${identifier}.durationSeconds`,
      );
      if (test.result !== 'Passed') {
        throw new CandidateAutomationError(`${locale} UI receipt test ${identifier} did not pass`);
      }
    }
    if (!setsEqual(identifiers, expectedIdentifiers)) {
      throw new CandidateAutomationError(
        `${locale} UI receipt test inventory does not match the budget`,
      );
    }
    const adjustments = receipt.runtimeAdjustments;
    if (!Array.isArray(adjustments)) {
      throw new CandidateAutomationError(
        `${locale} UI receipt runtime adjustments must be an array`,
      );
    }
    const adjustedIdentifiers = new Set();
    for (let index = 0; index < adjustments.length; index += 1) {
      const adjustment = exactObject(
        adjustments[index],
        `${locale} UI receipt.runtimeAdjustments[${index}]`,
        [
          'identifier',
          'reportedDurationSeconds',
          'attributedDurationSeconds',
          'excludedPreSetupSeconds',
          'excludedPostTeardownSeconds',
          'excludedHarnessSeconds',
          'reason',
        ],
      );
      const identifier = adjustment.identifier;
      if (
        typeof identifier !== 'string'
        || !testsByIdentifier.has(identifier)
        || adjustedIdentifiers.has(identifier)
        || testsByIdentifier.get(identifier).result !== 'Passed'
        || adjustment.reason !== 'outside-test-activity-boundaries'
      ) {
        throw new CandidateAutomationError(`${locale} UI runtime adjustment identity differs`);
      }
      const reported = finiteNonnegative(
        adjustment.reportedDurationSeconds,
        `${locale} UI runtime adjustment reported duration`,
      );
      const attributed = finiteNonnegative(
        adjustment.attributedDurationSeconds,
        `${locale} UI runtime adjustment attributed duration`,
      );
      const excludedPreSetup = finiteNonnegative(
        adjustment.excludedPreSetupSeconds,
        `${locale} UI runtime adjustment pre-setup duration`,
      );
      const excludedPostTeardown = finiteNonnegative(
        adjustment.excludedPostTeardownSeconds,
        `${locale} UI runtime adjustment post-teardown duration`,
      );
      const excluded = finiteNonnegative(
        adjustment.excludedHarnessSeconds,
        `${locale} UI runtime adjustment excluded duration`,
      );
      const testDuration = finiteNonnegative(
        testsByIdentifier.get(identifier).durationSeconds,
        `${locale} UI runtime adjustment test duration`,
      );
      if (
        attributed > reported
        || excluded < UI_HARNESS_NOISE_THRESHOLD_SECONDS
        || Math.abs(reported - attributed - excluded) > 0.002
        || Math.abs(excludedPreSetup + excludedPostTeardown - excluded) > 0.003
        || Math.abs(testDuration - attributed) > 0.002
      ) {
        throw new CandidateAutomationError(`${locale} UI runtime adjustment values differ`);
      }
      adjustedIdentifiers.add(identifier);
    }
  }
  // Fail closed if no receipt was validated or receipts disagree on build duration.
  if (new Set(buildDurations).size !== 1) {
    throw new CandidateAutomationError(
      'UI receipts do not record exactly one shared build duration',
    );
  }
}

export function detectProfile(contract, memoryBytes) {
  if (!isExactInteger(memoryBytes) || memoryBytes <= 0) {
    throw new CandidateAutomationError('physical memory must be a positive integer');
  }
  const matches = [];
  for (const [identifier, profile] of Object.entries(contract.resource.contract.profiles)) {
    const minimum = profile.minimum;
    const maximum = profile.maximum;
    if (memoryBytes >= minimum && (maximum === null || memoryBytes <= maximum)) {
      matches.push(identifier);
    }
  }
  if (matches.length !== 1) {
    throw new CandidateAutomationError(
      'this Mac does not map to exactly one accepted resource profile',
    );
  }
  return matches[0];
}

export function physicalMemoryBytes({spawnSyncFn = spawnSync} = {}) {
  const result = spawnSyncFn('sysctl', ['-n', 'hw.memsize'], {encoding: 'utf8'});
  if (result.error || result.status !== 0) {
    throw new CandidateAutomationError("cannot read this Mac's physical memory");
  }
  const raw = (result.stdout ?? '').trim();
  if (!STRICT_INT.test(raw)) {
    throw new CandidateAutomationError("cannot read this Mac's physical memory");
  }
  const parsed = Number.parseInt(raw, 10);
  if (!Number.isSafeInteger(parsed)) {
    throw new CandidateAutomationError("cannot read this Mac's physical memory");
  }
  return parsed;
}

export function developerEnvironment({env = process.env, spawnSyncFn = spawnSync} = {}) {
  const environment = {...env};
  if (environment.DEVELOPER_DIR) {
    return environment;
  }
  const result = spawnSyncFn('xcode-select', ['-p'], {encoding: 'utf8'});
  if (result.error || result.status !== 0) {
    return environment;
  }
  const selected = (result.stdout ?? '').trim();
  const fallback = '/Applications/Xcode.app/Contents/Developer';
  const fallbackStat = pathStat(fallback);
  if (selected.endsWith('/CommandLineTools') && fallbackStat && fallbackStat.isDirectory()) {
    environment.DEVELOPER_DIR = fallback;
  }
  return environment;
}

export function exactCheckout(root, expectedCommit = null, {spawnSyncFn = spawnSync} = {}) {
  const headResult = spawnSyncFn('git', ['rev-parse', 'HEAD'], {cwd: root, encoding: 'utf8'});
  if (headResult.error || headResult.status !== 0) {
    throw new CandidateAutomationError('cannot inspect the source checkout');
  }
  const statusResult = spawnSyncFn('git', ['status', '--porcelain', '--untracked-files=all'], {
    cwd: root,
    encoding: 'utf8',
  });
  if (statusResult.error || statusResult.status !== 0) {
    throw new CandidateAutomationError('cannot inspect the source checkout');
  }
  const head = (headResult.stdout ?? '').trim();
  const status = statusResult.stdout ?? '';
  try {
    releaseReliability.safeString(head, 'candidate source commit', releaseReliability.COMMIT_PATTERN);
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  if (expectedCommit !== null && head !== expectedCommit) {
    throw new CandidateAutomationError('candidate source HEAD changed during qualification');
  }
  if (status.length > 0) {
    throw new CandidateAutomationError(
      'candidate qualification requires a completely clean worktree',
    );
  }
  return head;
}

export function runCommand(
  root,
  expectedCommit,
  label,
  command,
  {
    environment = null,
    acceptedExitCodes = [0],
    exactCheckoutFn = exactCheckout,
    developerEnvironmentFn = developerEnvironment,
    spawnSyncFn = spawnSync,
    stdout = process.stdout,
  } = {},
) {
  const accepted = [...acceptedExitCodes];
  if (
    accepted.length === 0
    || new Set(accepted).size !== accepted.length
    || accepted.some((code) => !isExactInteger(code) || code < 0 || code > 255)
  ) {
    throw new CandidateAutomationError(`${label} has invalid accepted exit codes`);
  }
  exactCheckoutFn(root, expectedCommit);
  stdout.write(`==> ${label}\n`);
  const mergedEnvironment = developerEnvironmentFn();
  if (environment) {
    for (const [key, value] of Object.entries(environment)) {
      if (value === null || value === undefined) {
        delete mergedEnvironment[key];
      } else {
        mergedEnvironment[key] = value;
      }
    }
  }
  const result = spawnSyncFn(command[0], command.slice(1), {
    cwd: root,
    env: mergedEnvironment,
    stdio: 'inherit',
  });
  if (result.error) {
    throw new CandidateAutomationError(`${label} could not start`, {cause: result.error});
  }
  const status = result.status ?? (result.signal ? 128 : 1);
  exactCheckoutFn(root, expectedCommit);
  if (!accepted.includes(status)) {
    throw new CandidateAutomationError(`${label} failed with exit status ${status}`);
  }
  return status;
}

export function sha256File(filePath, label, {maximumBytes = 64 * 1024 * 1024} = {}) {
  const lstat = pathLstat(filePath);
  if (!lstat || lstat.isSymbolicLink() || !lstat.isFile()) {
    throw new CandidateAutomationError(`${label} is missing or not a regular file`);
  }
  if (lstat.size > maximumBytes) {
    throw new CandidateAutomationError(`${label} exceeds the size limit`);
  }
  const digest = createHash('sha256');
  try {
    digest.update(readFileSync(filePath));
  } catch (error) {
    throw new CandidateAutomationError(`${label} is unreadable`, {cause: error});
  }
  return digest.digest('hex');
}

export function buildCandidatePerformanceBinary(
  root,
  expectedCommit,
  {
    environment,
    probeActivePortavozAppCountFn = perfHostReadiness.probeActivePortavozAppCount,
    runCommandFn = runCommand,
    monotonicNsFn = () => process.hrtime.bigint(),
    sha256FileFn = sha256File,
  } = {},
) {
  let activePortavozApps;
  try {
    activePortavozApps = probeActivePortavozAppCountFn();
  } catch (error) {
    if (error instanceof perfHostReadiness.ReadinessError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  if (activePortavozApps > 0) {
    throw new CandidateAutomationError(
      'candidate requires every Portavoz app runtime to be closed before the exact Release build',
    );
  }
  const binary = join(root, '.build', 'release', 'portavoz-cli');
  const started = BigInt(monotonicNsFn());
  runCommandFn(
    root,
    expectedCommit,
    'Exact performance Release build',
    ['swift', 'build', '-c', 'release', '--product', 'portavoz-cli'],
    {environment},
  );
  const finished = BigInt(monotonicNsFn());
  let executable = false;
  try {
    accessSync(binary, constants.X_OK);
    executable = true;
  } catch {
    executable = false;
  }
  if (finished < started || !executable) {
    throw new CandidateAutomationError(
      'exact performance Release binary is missing or not executable',
    );
  }
  const wallMilliseconds = finiteNonnegative(
    Number(finished - started) / 1_000_000,
    'exact performance Release build duration',
  );
  return {
    path: binary,
    sha256: sha256FileFn(binary, 'exact performance Release binary', {
      maximumBytes: 512 * 1024 * 1024,
    }),
    wallMilliseconds,
  };
}

export function exactSortedStringArray(value, label) {
  if (!Array.isArray(value)) {
    throw new CandidateAutomationError(`${label} must be an array`);
  }
  if (value.some((item) => typeof item !== 'string' || item.length === 0)) {
    throw new CandidateAutomationError(`${label} must contain non-empty strings`);
  }
  const sortedUnique = [...new Set(value)].sort(compareCodePoints);
  if (!arraysEqual(value, sortedUnique)) {
    throw new CandidateAutomationError(`${label} must be sorted and unique`);
  }
  return [...value];
}

export function validatePerformanceRun(
  filePath,
  contract,
  {
    exitCode,
    expectedCommit,
    expectedBinarySha256,
    expectedHost = null,
    expectedToolchain = null,
  },
) {
  const readinessChecks = [
    ['host-readiness.json', 'scale performance host readiness'],
    ['host-readiness-semantic.json', 'semantic performance host readiness'],
    ['host-readiness-spotlight.json', 'Spotlight performance host readiness'],
  ];
  const policy = candidatePerformanceReadinessPolicy(contract);
  for (const [readinessName, readinessLabel] of readinessChecks) {
    try {
      perfHostReadiness.validateReceipt(
        loadJson(join(dirname(filePath), readinessName), readinessLabel),
        {
          policy,
          expectedCommit,
          expectedBinarySha256,
        },
      );
    } catch (error) {
      if (error instanceof perfHostReadiness.ReadinessError) {
        throw new CandidateAutomationError(error.message, {cause: error});
      }
      throw error;
    }
  }
  const ledger = validatedPerformanceLedger(filePath, contract, {
    allowRegressionCandidates: true,
  });
  const candidateIds = performanceCandidateMetricIds(ledger);
  const expectedExitCode = candidateIds.length > 0 ? 2 : 0;
  if (exitCode !== expectedExitCode) {
    throw new CandidateAutomationError(
      'performance ledger exit status does not match its regression candidates',
    );
  }
  if (expectedHost !== null && !deepEqual(ledger.host, expectedHost)) {
    throw new CandidateAutomationError(
      'performance confirmation changed host identity between runs',
    );
  }
  if (expectedToolchain !== null && !deepEqual(ledger.toolchain, expectedToolchain)) {
    throw new CandidateAutomationError(
      'performance confirmation changed toolchain identity between runs',
    );
  }
  return [ledger, candidateIds];
}

function intersectSets(sets) {
  if (sets.length === 0) {
    return new Set();
  }
  const [first, ...rest] = sets;
  const result = new Set();
  for (const item of first) {
    if (rest.every((other) => other.has(item))) {
      result.add(item);
    }
  }
  return result;
}

export function performanceConfirmationDocument(
  runs,
  {
    requiredRuns,
    outcome,
    selectedRun,
    sourceCommit,
    binarySha256,
    buildWallMilliseconds,
  },
) {
  const candidateSets = runs.map((run) => new Set(run.candidateMetricIDs));
  const confirmed =
    candidateSets.length === requiredRuns
      ? [...intersectSets(candidateSets)].sort(compareCodePoints)
      : [];
  return {
    schemaVersion: PERFORMANCE_CONFIRMATION_SCHEMA_VERSION,
    kind: 'performance-regression-confirmation',
    sourceCommit,
    binarySHA256: binarySha256,
    buildWallMilliseconds,
    requiredRuns,
    observedRuns: runs.length,
    outcome,
    selectedRun,
    initialCandidateMetricIDs: [...runs[0].candidateMetricIDs],
    confirmedRegressionMetricIDs: confirmed,
    runs: runs.map((run) => ({
      run: run.run,
      exitCode: run.exitCode,
      ledgerSHA256: run.ledgerSHA256,
      candidateMetricIDs: [...run.candidateMetricIDs],
    })),
  };
}

export function validatePerformanceConfirmation(filePath, contract, {runsRoot = null} = {}) {
  const receipt = exactObject(
    loadJson(filePath, 'performance confirmation receipt'),
    'performance confirmation receipt',
    [
      'schemaVersion',
      'kind',
      'sourceCommit',
      'binarySHA256',
      'buildWallMilliseconds',
      'requiredRuns',
      'observedRuns',
      'outcome',
      'selectedRun',
      'initialCandidateMetricIDs',
      'confirmedRegressionMetricIDs',
      'runs',
    ],
  );
  exactSchemaVersion(
    receipt.schemaVersion,
    PERFORMANCE_CONFIRMATION_SCHEMA_VERSION,
    'performance confirmation receipt.schemaVersion',
  );
  if (receipt.kind !== 'performance-regression-confirmation') {
    throw new CandidateAutomationError('performance confirmation kind is invalid');
  }
  const sourceCommit = receipt.sourceCommit;
  const binarySha256 = receipt.binarySHA256;
  if (typeof sourceCommit !== 'string' || !HEX_40.test(sourceCommit)) {
    throw new CandidateAutomationError('performance confirmation source commit is invalid');
  }
  if (typeof binarySha256 !== 'string' || !HEX_64.test(binarySha256)) {
    throw new CandidateAutomationError('performance confirmation binary SHA-256 is invalid');
  }
  finiteNonnegative(
    receipt.buildWallMilliseconds,
    'performance confirmation buildWallMilliseconds',
  );
  const requiredRuns = contract.performance.confirmationRuns;
  if (!isExactInteger(receipt.requiredRuns) || receipt.requiredRuns !== requiredRuns) {
    throw new CandidateAutomationError('performance confirmation required-run count drifted');
  }
  const rawRuns = receipt.runs;
  if (!Array.isArray(rawRuns) || rawRuns.length === 0) {
    throw new CandidateAutomationError('performance confirmation runs are missing');
  }
  if (!isExactInteger(receipt.observedRuns) || receipt.observedRuns !== rawRuns.length) {
    throw new CandidateAutomationError(
      'performance confirmation observed-run count is inconsistent',
    );
  }
  const allowedMetricIds = new Set(contract.performance.requiredMeasuredMetricIDs);
  const parsedRuns = [];
  let expectedHost = null;
  let expectedToolchain = null;
  for (let offset = 0; offset < rawRuns.length; offset += 1) {
    const index = offset + 1;
    const run = exactObject(rawRuns[offset], `performance confirmation runs[${index}]`, [
      'run',
      'exitCode',
      'ledgerSHA256',
      'candidateMetricIDs',
    ]);
    if (
      !isExactInteger(run.run)
      || run.run !== index
      || !isExactInteger(run.exitCode)
      || (run.exitCode !== 0 && run.exitCode !== 2)
    ) {
      throw new CandidateAutomationError(
        'performance confirmation run order or exit status is invalid',
      );
    }
    const digest = run.ledgerSHA256;
    if (typeof digest !== 'string' || !HEX_64.test(digest)) {
      throw new CandidateAutomationError('performance confirmation ledger digest is invalid');
    }
    const candidateIds = exactSortedStringArray(
      run.candidateMetricIDs,
      `performance confirmation runs[${index}].candidateMetricIDs`,
    );
    if (candidateIds.some((id) => !allowedMetricIds.has(id))) {
      throw new CandidateAutomationError(
        'performance confirmation names an unknown candidate metric',
      );
    }
    if (run.exitCode !== (candidateIds.length > 0 ? 2 : 0)) {
      throw new CandidateAutomationError('performance confirmation exit status is inconsistent');
    }
    if (runsRoot !== null) {
      const ledgerPath = join(runsRoot, `run-${index}`, 'ledger.json');
      if (sha256File(ledgerPath, `performance confirmation run ${index} ledger`) !== digest) {
        throw new CandidateAutomationError(
          'performance confirmation ledger digest does not match',
        );
      }
      const [ledger, ledgerCandidateIds] = validatePerformanceRun(ledgerPath, contract, {
        exitCode: run.exitCode,
        expectedCommit: sourceCommit,
        expectedBinarySha256: binarySha256,
        expectedHost,
        expectedToolchain,
      });
      if (!arraysEqual(ledgerCandidateIds, candidateIds)) {
        throw new CandidateAutomationError(
          'performance confirmation candidate metrics do not match ledger',
        );
      }
      expectedHost = ledger.host;
      expectedToolchain = ledger.toolchain;
    }
    parsedRuns.push({...run, candidateMetricIDs: candidateIds});
  }

  const initialIds = exactSortedStringArray(
    receipt.initialCandidateMetricIDs,
    'performance confirmation initialCandidateMetricIDs',
  );
  const confirmedIds = exactSortedStringArray(
    receipt.confirmedRegressionMetricIDs,
    'performance confirmation confirmedRegressionMetricIDs',
  );
  if (!arraysEqual(initialIds, parsedRuns[0].candidateMetricIDs)) {
    throw new CandidateAutomationError(
      'performance confirmation initial candidates are inconsistent',
    );
  }
  const candidateSets = parsedRuns.map((run) => new Set(run.candidateMetricIDs));
  const expectedConfirmed =
    parsedRuns.length === requiredRuns
      ? [...intersectSets(candidateSets)].sort(compareCodePoints)
      : [];
  if (!arraysEqual(confirmedIds, expectedConfirmed)) {
    throw new CandidateAutomationError(
      'performance confirmation confirmed candidates are inconsistent',
    );
  }
  const cleanRuns = parsedRuns
    .filter((run) => run.candidateMetricIDs.length === 0)
    .map((run) => run.run);
  const selectedRun = receipt.selectedRun;
  if (selectedRun !== null && !isExactInteger(selectedRun)) {
    throw new CandidateAutomationError('performance confirmation selected run is invalid');
  }
  const outcome = receipt.outcome;
  let valid = false;
  if (outcome === 'clean-first-run') {
    valid =
      parsedRuns.length === 1
      && initialIds.length === 0
      && selectedRun === 1
      && arraysEqual(cleanRuns, [1]);
  } else if (outcome === 'unconfirmed-regression') {
    valid =
      parsedRuns.length === requiredRuns
      && initialIds.length > 0
      && confirmedIds.length === 0
      && cleanRuns.length > 0
      && selectedRun === cleanRuns[cleanRuns.length - 1];
  } else if (outcome === 'confirmed-regression') {
    valid =
      parsedRuns.length === requiredRuns
      && initialIds.length > 0
      && confirmedIds.length > 0
      && selectedRun === null;
  } else if (outcome === 'inconclusive') {
    valid =
      parsedRuns.length === requiredRuns
      && initialIds.length > 0
      && confirmedIds.length === 0
      && cleanRuns.length === 0
      && selectedRun === null;
  }
  if (!valid) {
    throw new CandidateAutomationError(
      'performance confirmation outcome is inconsistent with its runs',
    );
  }
  return receipt;
}

export function publishPerformanceRun(selectedRoot, performanceRoot, confirmationPath) {
  if (pathExists(performanceRoot)) {
    throw new CandidateAutomationError('canonical performance output already exists');
  }
  const staging = join(
    dirname(performanceRoot),
    `.${basename(performanceRoot)}.partial-${process.pid}`,
  );
  if (pathExists(staging)) {
    throw new CandidateAutomationError('partial performance output already exists');
  }
  mkdirSync(staging, {mode: 0o700});
  chmodSync(staging, 0o700);
  try {
    const sources = [
      ...EXPECTED_PERFORMANCE_ARTIFACTS.map((name) => join(selectedRoot, name)),
      confirmationPath,
    ];
    for (const source of sources) {
      const label = `selected performance artifact ${basename(source)}`;
      const sourceDigest = sha256File(source, label);
      const destinationName = source === confirmationPath ? 'confirmation.json' : basename(source);
      const destination = join(staging, destinationName);
      writeFileSync(destination, readFileSync(source), {mode: 0o600});
      chmodSync(destination, 0o600);
      if (sha256File(destination, label) !== sourceDigest) {
        throw new CandidateAutomationError(`${label} changed while it was published`);
      }
    }
    renameSync(staging, performanceRoot);
  } finally {
    if (pathExists(staging)) {
      rmSync(staging, {recursive: true, force: true});
    }
  }
}

export function runCandidatePerformanceGate(
  root,
  expectedCommit,
  performanceRoot,
  contract,
  {
    binaryPath,
    binarySha256,
    buildWallMilliseconds,
    environment,
    runCommandFn = runCommand,
    stdout = process.stdout,
  },
) {
  if (binaryPath !== join(root, '.build', 'release', 'portavoz-cli')) {
    throw new CandidateAutomationError(
      'candidate performance binary path is not the exact Release product',
    );
  }
  if (typeof binarySha256 !== 'string' || !HEX_64.test(binarySha256)) {
    throw new CandidateAutomationError('candidate performance binary SHA-256 is invalid');
  }
  finiteNonnegative(buildWallMilliseconds, 'candidate performance Release build duration');
  const readinessPolicy = candidatePerformanceReadinessPolicy(contract);
  const requiredRuns = contract.performance.confirmationRuns;
  const runsRoot = join(dirname(performanceRoot), 'performance-confirmation');
  if (pathExists(runsRoot)) {
    throw new CandidateAutomationError('performance confirmation output already exists');
  }
  mkdirSync(runsRoot, {mode: 0o700});
  chmodSync(runsRoot, 0o700);
  const runResults = [];
  let expectedHost = null;
  let expectedToolchain = null;

  function execute(runNumber) {
    const runRoot = join(runsRoot, `run-${runNumber}`);
    const label =
      runNumber === 1
        ? 'Authoritative performance ledger'
        : `PERF-008 confirmation ${runNumber}/${requiredRuns}`;
    const exitCode = runCommandFn(
      root,
      expectedCommit,
      label,
      ['scripts/run-perf-ledger.sh', runRoot],
      {
        environment: {
          ...environment,
          PORTAVOZ_PERF_BINARY: binaryPath,
          PORTAVOZ_PERF_BINARY_SHA256: binarySha256,
          PORTAVOZ_PERF_BUILD_WALL_MS: formatFloat(buildWallMilliseconds),
          PORTAVOZ_PERF_SOURCE_COMMIT: expectedCommit,
          PORTAVOZ_PERF_HOST_MAXIMUM_WAIT_SECONDS: formatFloat(readinessPolicy.maximumWaitSeconds),
          PORTAVOZ_PERF_HOST_SAMPLE_INTERVAL_SECONDS: formatFloat(
            readinessPolicy.sampleIntervalSeconds,
          ),
          PORTAVOZ_PERF_HOST_REQUIRED_CONSECUTIVE_SAMPLES: String(
            readinessPolicy.requiredConsecutiveSamples,
          ),
          PORTAVOZ_PERF_HOST_MAXIMUM_CPU_CAPACITY_FRACTION: formatFloat(
            readinessPolicy.maximumCpuCapacityFraction,
          ),
          PORTAVOZ_PERF_HOST_MAXIMUM_LOAD_PER_PROCESSOR: formatFloat(
            readinessPolicy.maximumLoadPerProcessor,
          ),
          PORTAVOZ_PERF_HOST_MAXIMUM_INTERFERENCE_CPU_PERCENT: formatFloat(
            readinessPolicy.maximumInterferenceCpuPercent,
          ),
          PORTAVOZ_PERF_HOST_CALIBRATION_SAMPLE_COUNT: String(
            readinessPolicy.calibrationSampleCount,
          ),
          PORTAVOZ_PERF_HOST_CALIBRATION_BYTES_PER_SAMPLE: String(
            readinessPolicy.calibrationBytesPerSample,
          ),
          PORTAVOZ_PERF_HOST_MAXIMUM_CALIBRATION_WALL_MILLISECONDS: formatFloat(
            readinessPolicy.maximumCalibrationWallMilliseconds,
          ),
          PORTAVOZ_PERF_HOST_MAXIMUM_CALIBRATION_CPU_MILLISECONDS: formatFloat(
            readinessPolicy.maximumCalibrationCpuMilliseconds,
          ),
          PORTAVOZ_PERF_HOST_MAXIMUM_CALIBRATION_DISPERSION_RATIO: formatFloat(
            readinessPolicy.maximumCalibrationDispersionRatio,
          ),
          PORTAVOZ_PERF_STRICT: '0',
          PORTAVOZ_PERF_WAVEFORM_MIC: null,
          PORTAVOZ_PERF_WAVEFORM_SYSTEM: null,
          PORTAVOZ_PERF_INCLUDE_DETAIL_UI: '0',
        },
        acceptedExitCodes: [0, 2],
      },
    );
    const ledgerPath = join(runRoot, 'ledger.json');
    const [ledger, candidateIds] = validatePerformanceRun(ledgerPath, contract, {
      exitCode,
      expectedCommit,
      expectedBinarySha256: binarySha256,
      expectedHost,
      expectedToolchain,
    });
    expectedHost = ledger.host;
    expectedToolchain = ledger.toolchain;
    runResults.push({
      run: runNumber,
      exitCode,
      ledgerSHA256: sha256File(ledgerPath, `performance confirmation run ${runNumber} ledger`),
      candidateMetricIDs: candidateIds,
      root: runRoot,
    });
  }

  execute(1);
  if (runResults[0].candidateMetricIDs.length > 0) {
    for (let runNumber = 2; runNumber <= requiredRuns; runNumber += 1) {
      execute(runNumber);
    }
  }

  const candidateSets = runResults.map((run) => new Set(run.candidateMetricIDs));
  const confirmed =
    candidateSets.length === requiredRuns ? intersectSets(candidateSets) : new Set();
  const cleanRuns = runResults.filter((run) => run.candidateMetricIDs.length === 0);
  let selected = cleanRuns.length > 0 ? cleanRuns[cleanRuns.length - 1] : null;
  let outcome;
  if (runResults.length === 1) {
    outcome = 'clean-first-run';
  } else if (confirmed.size > 0) {
    outcome = 'confirmed-regression';
    selected = null;
  } else if (selected === null) {
    outcome = 'inconclusive';
  } else {
    outcome = 'unconfirmed-regression';
  }

  const confirmation = performanceConfirmationDocument(runResults, {
    requiredRuns,
    outcome,
    selectedRun: selected !== null ? selected.run : null,
    sourceCommit: expectedCommit,
    binarySha256,
    buildWallMilliseconds,
  });
  const confirmationPath = join(runsRoot, 'confirmation.json');
  releaseReliability.writeJson(confirmationPath, confirmation);
  validatePerformanceConfirmation(confirmationPath, contract, {runsRoot});
  if (selected === null) {
    if (confirmed.size > 0) {
      const detail = [...confirmed].sort(compareCodePoints).join(', ');
      throw new CandidateAutomationError(
        `performance regression confirmed across three runs: ${detail}`,
      );
    }
    throw new CandidateAutomationError(
      'performance confirmation is inconclusive: no clean run in the fixed three-run set',
    );
  }

  publishPerformanceRun(selected.root, performanceRoot, confirmationPath);
  validatePerformanceLedger(join(performanceRoot, 'ledger.json'), contract);
  for (const readinessName of [
    'host-readiness.json',
    'host-readiness-semantic.json',
    'host-readiness-spotlight.json',
  ]) {
    try {
      perfHostReadiness.validateReceipt(
        loadJson(join(performanceRoot, readinessName), `canonical performance ${readinessName}`),
        {
          policy: readinessPolicy,
          expectedCommit,
          expectedBinarySha256: binarySha256,
        },
      );
    } catch (error) {
      if (error instanceof perfHostReadiness.ReadinessError) {
        throw new CandidateAutomationError(error.message, {cause: error});
      }
      throw error;
    }
  }
  validatePerformanceConfirmation(join(performanceRoot, 'confirmation.json'), contract, {
    runsRoot,
  });
  stdout.write(
    `Performance confirmation: ${outcome}; selected run ${selected.run} of ${runResults.length}.\n`,
  );
}

export function testSummary(output) {
  const summaries = output.split(/\r?\n/).filter((line) => EXECUTED_PATTERN.test(line));
  if (summaries.length === 0) {
    throw new CandidateAutomationError('Swift test output has no XCTest summary');
  }
  const summary = summaries[summaries.length - 1];
  const executedMatch = EXECUTED_PATTERN.exec(summary);
  if (!executedMatch) {
    throw new CandidateAutomationError('Swift test output has no XCTest summary');
  }
  const skippedMatch = SKIPPED_PATTERN.exec(summary);
  return [
    Number.parseInt(executedMatch[1], 10),
    skippedMatch ? Number.parseInt(skippedMatch[1], 10) : 0,
  ];
}

export function runSwiftTestClasses(
  root,
  expectedCommit,
  label,
  classes,
  {
    environment = null,
    exactCheckoutFn = exactCheckout,
    developerEnvironmentFn = developerEnvironment,
    spawnSyncFn = spawnSync,
    stdout = process.stdout,
  } = {},
) {
  const testEnvironment = developerEnvironmentFn();
  if (environment) {
    for (const [key, value] of Object.entries(environment)) {
      if (value === null || value === undefined) {
        delete testEnvironment[key];
      } else {
        testEnvironment[key] = value;
      }
    }
  }
  for (const className of classes) {
    exactCheckoutFn(root, expectedCommit);
    stdout.write(`==> ${label}: ${className}\n`);
    const result = spawnSyncFn(
      'swift',
      ['test', '--configuration', 'release', '--filter', className],
      {
        cwd: root,
        env: testEnvironment,
        encoding: 'utf8',
        maxBuffer: 64 * 1024 * 1024,
      },
    );
    if (result.error) {
      throw new CandidateAutomationError(`${label} class ${className} could not start`, {
        cause: result.error,
      });
    }
    const combined = `${result.stdout ?? ''}\n${result.stderr ?? ''}`;
    let executed;
    let skipped;
    try {
      [executed, skipped] = testSummary(combined);
    } catch (error) {
      if (error instanceof CandidateAutomationError) {
        throw new CandidateAutomationError(
          `${label} class ${className} produced no valid test summary`,
          {cause: error},
        );
      }
      throw error;
    }
    stdout.write(`${className}: executed=${executed} skipped=${skipped}\n`);
    const exitCode = result.status ?? (result.signal ? 128 : 1);
    if (exitCode !== 0) {
      throw new CandidateAutomationError(
        `${label} class ${className} failed (private log withheld)`,
      );
    }
    if (combined.includes('[DEBUG] [FluidAudio.')) {
      throw new CandidateAutomationError(
        `${label} class ${className} emitted FluidAudio DEBUG output`,
      );
    }
    if (executed <= 0) {
      throw new CandidateAutomationError(`${label} class ${className} matched no tests`);
    }
    if (skipped >= executed) {
      throw new CandidateAutomationError(`${label} class ${className} skipped every test`);
    }
    exactCheckoutFn(root, expectedCommit);
  }
}

export function validatePublicModelFixture(
  filePath,
  {
    minimumDurationSeconds = 1,
    maximumDurationSeconds = 600,
    spawnSyncFn = spawnSync,
  } = {},
) {
  if (
    typeof minimumDurationSeconds !== 'number'
    || typeof maximumDurationSeconds !== 'number'
    || !Number.isFinite(minimumDurationSeconds)
    || !Number.isFinite(maximumDurationSeconds)
    || minimumDurationSeconds <= 0
    || maximumDurationSeconds < minimumDurationSeconds
    || maximumDurationSeconds > 600
  ) {
    throw new CandidateAutomationError(
      'public model audio fixture duration bounds are invalid',
    );
  }
  const stat = pathStat(filePath);
  if (!stat || !stat.isFile()) {
    throw new CandidateAutomationError('public model audio fixture was not produced');
  }
  if (stat.size <= 4_096 || stat.size > 64 * 1024 * 1024) {
    throw new CandidateAutomationError(
      'public model audio fixture is empty or outside its bounded size',
    );
  }
  let channels;
  let sampleRate;
  let audioBytes;
  let duration;
  try {
    const result = spawnSyncFn('afinfo', ['-x', filePath], {encoding: 'utf8'});
    if (result.error || result.status !== 0) {
      throw new Error('afinfo failed');
    }
    const document = parseXml(result.stdout ?? '');
    channels = parseXmlInteger(findXmlText(document, 'num_channels'));
    sampleRate = parseXmlFloat(findXmlText(document, 'sample_rate'));
    audioBytes = parseXmlInteger(findXmlText(document, 'audio_bytes'));
    duration = parseXmlFloat(findXmlText(document, 'duration'));
  } catch (error) {
    throw new CandidateAutomationError('public model audio fixture metadata is unreadable', {
      cause: error,
    });
  }
  if (
    channels !== 1
    || !Number.isFinite(sampleRate)
    || sampleRate < 10
    || audioBytes <= 4_096
    || !Number.isFinite(duration)
    || duration < minimumDurationSeconds
    || duration > maximumDurationSeconds
  ) {
    throw new CandidateAutomationError(
      'public model audio fixture has empty or unbounded PCM metadata',
    );
  }
}

function parsePcmWaveBuffer(buffer) {
  if (
    buffer.length < 44
    || buffer.toString('ascii', 0, 4) !== 'RIFF'
    || buffer.toString('ascii', 8, 12) !== 'WAVE'
  ) {
    throw new Error('not a RIFF/WAVE file');
  }
  let format = null;
  let dataChunk = null;
  let offset = 12;
  while (offset + 8 <= buffer.length) {
    const chunkId = buffer.toString('ascii', offset, offset + 4);
    const chunkSize = buffer.readUInt32LE(offset + 4);
    const dataStart = offset + 8;
    const dataEnd = dataStart + chunkSize;
    if (chunkId === 'fmt ') {
      if (chunkSize < 16 || dataEnd > buffer.length) {
        throw new Error('truncated fmt chunk');
      }
      format = {
        audioFormat: buffer.readUInt16LE(dataStart),
        channels: buffer.readUInt16LE(dataStart + 2),
        sampleRate: buffer.readUInt32LE(dataStart + 4),
        bitsPerSample: buffer.readUInt16LE(dataStart + 14),
      };
    } else if (chunkId === 'data') {
      dataChunk = {
        declaredSize: chunkSize,
        payload: buffer.subarray(dataStart, Math.min(dataEnd, buffer.length)),
      };
      break;
    }
    if (dataEnd > buffer.length) {
      throw new Error('truncated WAVE chunk');
    }
    offset = dataEnd + (chunkSize % 2);
  }
  if (!format || !dataChunk) {
    throw new Error('missing fmt or data chunk');
  }
  return {format, dataChunk};
}

function buildMono16kInt16WaveHeader(dataByteLength) {
  const header = Buffer.alloc(44);
  header.write('RIFF', 0, 4, 'ascii');
  header.writeUInt32LE(36 + dataByteLength, 4);
  header.write('WAVE', 8, 4, 'ascii');
  header.write('fmt ', 12, 4, 'ascii');
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(1, 22);
  header.writeUInt32LE(16_000, 24);
  header.writeUInt32LE(32_000, 28);
  header.writeUInt16LE(2, 32);
  header.writeUInt16LE(16, 34);
  header.write('data', 36, 4, 'ascii');
  header.writeUInt32LE(dataByteLength, 40);
  return header;
}

export function concatenatePublicWaveSegments(
  segmentPaths,
  outputPath,
  {silenceMilliseconds},
) {
  if (segmentPaths.length !== EXPECTED_CONVERSATION_SEQUENCE.length) {
    throw new CandidateAutomationError(
      'public conversation requires exactly four rendered segments',
    );
  }
  if (silenceMilliseconds !== EXPECTED_CONVERSATION_SILENCE_MILLISECONDS) {
    throw new CandidateAutomationError('public conversation silence duration drifted');
  }
  if (pathExists(outputPath)) {
    throw new CandidateAutomationError('public conversation output already exists');
  }

  const sampleWidth = 2;
  const sampleRate = 16_000;
  const chunks = [];
  for (const segmentPath of segmentPaths) {
    const stat = pathStat(segmentPath);
    if (!stat || !stat.isFile() || stat.size <= 4_096 || stat.size > 16 * 1024 * 1024) {
      throw new CandidateAutomationError(
        'public conversation segment is empty or outside its size bound',
      );
    }
    let parsed;
    try {
      parsed = parsePcmWaveBuffer(readFileSync(segmentPath));
    } catch (error) {
      throw new CandidateAutomationError('public conversation segment is unreadable', {
        cause: error,
      });
    }
    const {format, dataChunk} = parsed;
    if (
      format.audioFormat !== 1
      || format.channels !== 1
      || format.bitsPerSample !== 16
      || format.sampleRate !== sampleRate
    ) {
      throw new CandidateAutomationError(
        'public conversation segment is not mono 16 kHz Int16 PCM',
      );
    }
    if (dataChunk.declaredSize % sampleWidth !== 0) {
      throw new CandidateAutomationError('public conversation segment PCM is truncated');
    }
    const frameCount = dataChunk.declaredSize / sampleWidth;
    if (frameCount < 16_000 || frameCount > 16_000 * 180) {
      throw new CandidateAutomationError(
        'public conversation segment duration is outside its bound',
      );
    }
    if (dataChunk.payload.length !== dataChunk.declaredSize) {
      throw new CandidateAutomationError('public conversation segment PCM is truncated');
    }
    chunks.push(dataChunk.payload);
  }

  const temporary = join(dirname(outputPath), `.${basename(outputPath)}.tmp`);
  const silenceFrames = Math.round((sampleRate * silenceMilliseconds) / 1_000);
  const silence = Buffer.alloc(silenceFrames * sampleWidth);
  const totalDataBytes =
    chunks.reduce((sum, chunk) => sum + chunk.length, 0) + silence.length * (chunks.length - 1);
  const header = buildMono16kInt16WaveHeader(totalDataBytes);

  let fd = null;
  try {
    fd = openSync(temporary, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    writeSync(fd, header);
    for (let index = 0; index < chunks.length; index += 1) {
      if (index > 0) {
        writeSync(fd, silence);
      }
      writeSync(fd, chunks[index]);
    }
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    renameSync(temporary, outputPath);
    chmodSync(outputPath, 0o600);
  } catch (error) {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore close error on cleanup path.
      }
    }
    try {
      unlinkIfPresent(temporary);
    } catch {
      // Ignore cleanup error.
    }
    try {
      unlinkIfPresent(outputPath);
    } catch {
      // Ignore cleanup error.
    }
    throw new CandidateAutomationError('public conversation fixture could not be published', {
      cause: error,
    });
  }
}

export function renderPublicConversation(
  root,
  expectedCommit,
  fixture,
  outputPath,
  {
    environment,
    exactCheckoutFn = exactCheckout,
    runCommandFn = runCommand,
    validatePublicModelFixtureFn = validatePublicModelFixture,
  },
) {
  const turns = fixture.conversationTurns;
  if (
    !arraysEqual(
      turns.map(([voice]) => voice),
      EXPECTED_CONVERSATION_SEQUENCE,
    )
  ) {
    throw new CandidateAutomationError('public conversation turn sequence drifted');
  }
  const stem = basename(outputPath, extname(outputPath));
  const segments = turns.map((_, index) => join(dirname(outputPath), `.${stem}-turn-${index}.wav`));
  if (pathExists(outputPath) || segments.some((segment) => pathExists(segment))) {
    throw new CandidateAutomationError('public conversation scratch paths must start empty');
  }
  try {
    for (let index = 0; index < turns.length; index += 1) {
      const [voice, text] = turns[index];
      const segment = segments[index];
      runCommandFn(
        root,
        expectedCommit,
        `Public bilingual model fixture turn ${index + 1}`,
        [
          'say',
          '-v',
          voice,
          '-r',
          String(fixture.rateWordsPerMinute),
          '-o',
          segment,
          '--file-format=WAVE',
          '--data-format=LEI16@16000',
          text,
        ],
        {environment},
      );
      validatePublicModelFixtureFn(segment, {
        minimumDurationSeconds: 10,
        maximumDurationSeconds: 180,
      });
    }
    concatenatePublicWaveSegments(segments, outputPath, {
      silenceMilliseconds: fixture.conversationSilenceMilliseconds,
    });
    exactCheckoutFn(root, expectedCommit);
  } finally {
    for (const segment of segments) {
      unlinkIfPresent(segment);
    }
  }
}

export function candidateReceipt({version, build, commit, proofs}) {
  const expected = [...releaseReliability.QUALIFICATION_RECEIPTS['candidate-automation'].proofs];
  if (!arraysEqual([...proofs], expected)) {
    throw new CandidateAutomationError(
      'candidate receipt requires every proof in the canonical order',
    );
  }
  let release;
  try {
    release = {
      version: releaseReliability.safeString(
        version,
        'release.version',
        releaseReliability.VERSION_PATTERN,
      ),
      build: releaseReliability.safeString(
        build,
        'release.build',
        releaseReliability.BUILD_PATTERN,
      ),
      commit: releaseReliability.safeString(
        commit,
        'release.commit',
        releaseReliability.COMMIT_PATTERN,
      ),
    };
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  const receipt = {
    schemaVersion: releaseReliability.RECEIPT_SCHEMA_VERSION,
    kind: 'qualification',
    scope: 'candidate-automation',
    collectedAt: utcNow(),
    release,
    proofs: expected.map((identifier) => ({id: identifier, state: 'pass'})),
  };
  try {
    releaseReliability.validateQualificationReceipt(receipt, 'candidate qualification receipt');
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  return receipt;
}

export function prepareOutput(inputPath, {pathExistsFn = pathExists} = {}) {
  const output = resolve(expandHome(inputPath));
  if (pathExistsFn(output)) {
    throw new CandidateAutomationError(`candidate output already exists: ${output}`);
  }
  mkdirSync(dirname(output), {recursive: true});
  // Non-recursive so a directory or symlink created after the check fails closed.
  try {
    mkdirSync(output, {mode: 0o700});
  } catch (error) {
    if (error?.code === 'EEXIST') {
      throw new CandidateAutomationError(`candidate output already exists: ${output}`, {cause: error});
    }
    throw error;
  }
  chmodSync(output, 0o700);
  return output;
}

export function defaultOutput(commit) {
  const now = new Date();
  const stamp = [
    String(now.getUTCFullYear()).padStart(4, '0'),
    String(now.getUTCMonth() + 1).padStart(2, '0'),
    String(now.getUTCDate()).padStart(2, '0'),
    'T',
    String(now.getUTCHours()).padStart(2, '0'),
    String(now.getUTCMinutes()).padStart(2, '0'),
    String(now.getUTCSeconds()).padStart(2, '0'),
    'Z',
  ].join('');
  return join(DEFAULT_OUTPUT_PARENT, `candidate-${commit.slice(0, 12)}-${stamp}`);
}

export function runCandidateInternal({
  version,
  build,
  contractPath = DEFAULT_CONTRACT,
  outputPath = null,
  root = ROOT,
  deps = {},
}) {
  const {
    exactCheckoutFn = exactCheckout,
    physicalMemoryBytesFn = physicalMemoryBytes,
    runCommandFn = runCommand,
    probeActivePortavozAppCountFn = perfHostReadiness.probeActivePortavozAppCount,
    renderPublicConversationFn = renderPublicConversation,
    runSwiftTestClassesFn = runSwiftTestClasses,
    validatePublicModelFixtureFn = validatePublicModelFixture,
    validateDeterministicReceiptFn = validateDeterministicReceipt,
    sha256FileFn = sha256File,
    validateResourceReceiptFn = validateResourceReceipt,
    validateMemoryLeakReceiptFn = validateMemoryLeakReceipt,
    validateLongCaptureFn = validateLongCapture,
    validateUiReceiptsFn = validateUiReceipts,
    stdout = process.stdout,
  } = deps;
  const buildCandidatePerformanceBinaryFn =
    deps.buildCandidatePerformanceBinaryFn
    ?? ((targetRoot, targetCommit, opts) =>
      buildCandidatePerformanceBinary(targetRoot, targetCommit, {
        ...opts,
        probeActivePortavozAppCountFn,
        runCommandFn,
        sha256FileFn,
      }));
  const runCandidatePerformanceGateFn =
    deps.runCandidatePerformanceGateFn
    ?? ((targetRoot, targetCommit, targetPerfRoot, targetContract, opts) =>
      runCandidatePerformanceGate(targetRoot, targetCommit, targetPerfRoot, targetContract, {
        ...opts,
        runCommandFn,
        stdout,
      }));

  const commit = exactCheckoutFn(root);
  let safeVersion;
  let safeBuild;
  try {
    safeVersion = releaseReliability.safeString(
      version,
      'release.version',
      releaseReliability.VERSION_PATTERN,
    );
    safeBuild = releaseReliability.safeString(
      build,
      'release.build',
      releaseReliability.BUILD_PATTERN,
    );
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new CandidateAutomationError(error.message, {cause: error});
    }
    throw error;
  }
  const contract = loadContract(contractPath, root);
  const profile = detectProfile(contract, physicalMemoryBytesFn());
  const output = prepareOutput(outputPath ?? defaultOutput(commit));
  const deterministic = join(output, 'deterministic.json');
  const performanceRoot = join(output, 'performance');
  const resourceRoot = join(output, 'resource');
  const memoryLeakRoot = join(output, 'memory-leaks');
  const longCapture = join(output, 'long-capture.json');
  const uiRoot = join(output, 'ui');
  const modelAudio = join(output, 'public-model-lane.aiff');
  const modelConversation = join(output, 'public-diarization-lane.wav');

  const privateFixtureEnvironment = {
    PORTAVOZ_MODEL_TESTS: null,
    PORTAVOZ_TEST_WAV: null,
    PORTAVOZ_TEST_CONVERSATION_WAV: null,
    PORTAVOZ_TEST_AUDIO_ROOT: null,
    TEST_RUNNER_PORTAVOZ_TEST_AUDIO_ROOT: null,
  };

  // Build and measure the latency-sensitive Release CLI before XCTest, model
  // runs, leak instrumentation, or resource collection can compete with it.
  const performanceBuild = buildCandidatePerformanceBinaryFn(root, commit, {
    environment: privateFixtureEnvironment,
  });

  runCandidatePerformanceGateFn(root, commit, performanceRoot, contract, {
    binaryPath: performanceBuild.path,
    binarySha256: performanceBuild.sha256,
    buildWallMilliseconds: performanceBuild.wallMilliseconds,
    environment: privateFixtureEnvironment,
  });
  if (
    sha256FileFn(performanceBuild.path, 'exact performance Release binary after measurement', {
      maximumBytes: 512 * 1024 * 1024,
    }) !== performanceBuild.sha256
  ) {
    throw new CandidateAutomationError(
      'exact performance Release binary changed during measurement',
    );
  }

  runCommandFn(
    root,
    commit,
    'Finite deterministic release scope',
    ['scripts/run-release-reliability-gates.sh'],
    {
      environment: {
        PORTAVOZ_RELEASE_VERSION: safeVersion,
        PORTAVOZ_RELEASE_BUILD: safeBuild,
        PORTAVOZ_RELIABILITY_RECEIPT: deterministic,
        ...privateFixtureEnvironment,
      },
    },
  );
  validateDeterministicReceiptFn(deterministic, {
    version: safeVersion,
    build: safeBuild,
    commit,
  });

  runCommandFn(root, commit, 'Public bilingual autonomous validation', [
    'make',
    'test-apuntador-validation',
  ]);
  const fixture = contract.modelFixture;
  try {
    runCommandFn(
      root,
      commit,
      'Public synthetic spoken model fixture',
      [
        'say',
        '-v',
        fixture.systemVoice,
        '-r',
        String(fixture.rateWordsPerMinute),
        '-o',
        modelAudio,
        '-f',
        fixture.textPath,
      ],
      {environment: privateFixtureEnvironment},
    );
    validatePublicModelFixtureFn(modelAudio);
    renderPublicConversationFn(root, commit, fixture, modelConversation, {
      environment: privateFixtureEnvironment,
    });
    validatePublicModelFixtureFn(modelConversation, {
      minimumDurationSeconds: MINIMUM_CONVERSATION_DURATION_SECONDS,
    });
    runSwiftTestClassesFn(root, commit, 'Installed model/capability gate', contract.modelClasses, {
      environment: {
        PORTAVOZ_MODEL_TESTS: '1',
        PORTAVOZ_TEST_WAV: modelAudio,
        PORTAVOZ_TEST_CONVERSATION_WAV: modelConversation,
        PORTAVOZ_TEST_AUDIO_ROOT: null,
        TEST_RUNNER_PORTAVOZ_TEST_AUDIO_ROOT: null,
      },
    });
  } finally {
    unlinkIfPresent(modelAudio);
    unlinkIfPresent(modelConversation);
  }

  runCommandFn(
    root,
    commit,
    'Content-free real-app Apuntador leak baseline',
    [
      'scripts/run-apuntador-leak-baseline.sh',
      '--version',
      safeVersion,
      '--build',
      safeBuild,
      '--live-assist-iterations',
      String(contract.memoryLeaks.scenarioIterations['live-assist-released']),
      '--output',
      memoryLeakRoot,
    ],
    {
      environment: {
        PORTAVOZ_SIGN_IDENTITY: '-',
        ...privateFixtureEnvironment,
      },
    },
  );
  validateMemoryLeakReceiptFn(join(memoryLeakRoot, 'receipt.json'), contract, {
    version: safeVersion,
    build: safeBuild,
    commit,
  });

  runCommandFn(
    root,
    commit,
    `Release resource baseline (${profile})`,
    [
      'scripts/run-resource-baseline.sh',
      '--profile',
      profile,
      '--version',
      safeVersion,
      '--build',
      safeBuild,
      '--runs',
      String(contract.resource.samplesPerScenario),
      '--output',
      resourceRoot,
    ],
    {
      environment: {
        PORTAVOZ_SIGN_IDENTITY: '-',
        ...privateFixtureEnvironment,
      },
    },
  );
  validateResourceReceiptFn(join(resourceRoot, 'receipt.json'), contract, {
    version: safeVersion,
    build: safeBuild,
    commit,
    profile,
  });

  runCommandFn(root, commit, 'Accelerated canonical three-hour capture', [
    'scripts/run-long-capture-baseline.sh',
    longCapture,
  ]);
  validateLongCaptureFn(longCapture, commit);

  runSwiftTestClassesFn(
    root,
    commit,
    'Upgrade and recovery gate',
    contract.upgradeRecoveryClasses,
  );

  runCommandFn(
    root,
    commit,
    'Complete real-app XCUITest',
    ['make', 'test-ui-release'],
    {
      environment: {
        UI_TEST_RESULTS_DIR: uiRoot,
        ...privateFixtureEnvironment,
      },
    },
  );
  validateUiReceiptsFn(uiRoot, contract);

  exactCheckoutFn(root, commit);
  const receipt = candidateReceipt({
    version: safeVersion,
    build: safeBuild,
    commit,
    proofs: contract.proofs,
  });
  const receiptPath = join(output, 'qualification.json');
  releaseReliability.writeJson(receiptPath, receipt);
  exactCheckoutFn(root, commit);
  stdout.write(`Candidate automation qualified: ${receiptPath}\n`);
  return receiptPath;
}

export function runCandidate({
  version,
  build,
  contractPath = DEFAULT_CONTRACT,
  outputPath = null,
  root = ROOT,
  deps = {},
  runCandidateInternalFn = runCandidateInternal,
}) {
  const previousUmask = process.umask(0o077);
  try {
    return runCandidateInternalFn({
      version,
      build,
      contractPath,
      outputPath,
      root,
      deps,
    });
  } finally {
    process.umask(previousUmask);
  }
}

export function parseArgs(argv) {
  let version = null;
  let build = null;
  let output = null;
  let help = false;
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (token === '-h' || token === '--help') {
      help = true;
      continue;
    }
    const readValue = (flag) => {
      if (token.startsWith(`${flag}=`)) {
        return token.slice(flag.length + 1);
      }
      if (index + 1 >= argv.length) {
        throw new CandidateAutomationError(`${flag} requires a value`);
      }
      index += 1;
      return argv[index];
    };
    if (token === '--version' || token.startsWith('--version=')) {
      version = readValue('--version');
    } else if (token === '--build' || token.startsWith('--build=')) {
      build = readValue('--build');
    } else if (token === '--output' || token.startsWith('--output=')) {
      output = readValue('--output');
    } else {
      throw new CandidateAutomationError(`unrecognized argument: ${token}`);
    }
  }
  if (!help) {
    if (version === null) {
      throw new CandidateAutomationError('--version is required');
    }
    if (build === null) {
      throw new CandidateAutomationError('--build is required');
    }
  }
  return {version, build, output, help};
}

export function main(
  argv = process.argv.slice(2),
  {stdout = process.stdout, stderr = process.stderr, runCandidateFn = runCandidate} = {},
) {
  let args;
  try {
    args = parseArgs(argv);
  } catch (error) {
    stderr.write(`candidate automation error: ${error.message}\n`);
    return 2;
  }
  if (args.help) {
    stdout.write(
      'usage: candidate_automation.mjs --version VERSION --build BUILD [--output OUTPUT]\n',
    );
    return 0;
  }
  try {
    runCandidateFn({
      version: args.version,
      build: args.build,
      outputPath: args.output,
      deps: {stdout},
    });
  } catch (error) {
    if (
      error instanceof CandidateAutomationError
      || error instanceof releaseReliability.ReliabilityError
      || error instanceof resourceBaseline.ResourceBaselineError
      || error instanceof longCaptureEvidence.EvidenceError
      || error instanceof apuntadorLeakBaseline.ApuntadorLeakBaselineError
      || (error && typeof error.code === 'string')
    ) {
      stderr.write(`candidate automation error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
  return 0;
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
