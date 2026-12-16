#!/usr/bin/env node
// Validate and package content-free Portavoz field evidence.

import {execFileSync} from 'node:child_process';
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {homedir} from 'node:os';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {compareCodePoints} from './strict_json.mjs';
import {parseXml} from './verify_release_appcast.mjs';

export const SUPPORT_FORMAT_VERSIONS = Object.freeze([2, 3]);
export const LEGACY_PROTOCOL_VERSION = 1;
export const PROTOCOL_VERSION = 2;
export const MAX_REPORT_BYTES = 25 * 1024 * 1024;
export const RELEASE_APP = '/Applications/Portavoz.app';
export const DEFAULT_APP = '/Applications/Portavoz Dev.app';
export const CHECK_STATES = Object.freeze(['pass', 'fail', 'not-observed']);

export const LEGACY_SCENARIOS = Object.freeze({
  'callback-recovery': Object.freeze([
    'warning-within-eight-seconds',
    'microphone-continued',
    'system-timeline-resumed',
    'warning-cleared',
  ]),
  'airpods-process-tap': Object.freeze([
    'recognized-app-shown',
    'microphone-nonsilent',
    'system-nonsilent',
    'silent-channel-created-no-text',
  ]),
  'cold-live-captions': Object.freeze([
    'recording-started-before-ready',
    'captions-attached-without-restart',
    'pre-attach-audio-recovered',
    'failure-state-visible',
  ]),
  'live-translation': Object.freeze([
    'same-language-row-unchanged',
    'opposite-language-row-translated',
    'target-switch-invalidated-cache',
    'failure-state-visible',
  ]),
  'post-capture-refine': Object.freeze([
    'audio-playable-after-stop',
    'transcript-nonempty',
    'speaker-language-preserved',
    'silent-channel-created-no-text',
    'no-repeated-politeness-hallucination',
  ]),
  'companion-and-names': Object.freeze([
    'question-card-under-five-seconds',
    'directed-ping-detected',
    'calendar-suggestion-offered',
    'remembered-person-offered-not-auto-linked',
  ]),
  'app-intents-siri': Object.freeze([
    'shortcuts-action-visible',
    'spotlight-action-visible',
    'siri-phrase-started-recording',
    'recording-stopped-and-saved',
  ]),
});

export const EVIDENCE_SUBSYSTEMS = Object.freeze({
  'recording.start.committed': 'recording-start',
  'capture.route.preserved': 'capture-route',
  'capture.callback.recovered': 'callback-recovery',
  'recording.stop.durable': 'stop-durability',
  'post-capture.admission.completed': 'post-capture-admission',
  'translation.live.separated': 'live-translation',
  'refine.language.preserved': 'refine',
});

export const FIXTURES = Object.freeze({
  'built-in-speaker-mic': Object.freeze([
    'recording.start.committed',
    'capture.route.preserved',
    'recording.stop.durable',
    'post-capture.admission.completed',
  ]),
  airpods: Object.freeze([
    'recording.start.committed',
    'capture.route.preserved',
    'recording.stop.durable',
    'post-capture.admission.completed',
  ]),
  'mixed-language': Object.freeze([
    'recording.start.committed',
    'recording.stop.durable',
    'post-capture.admission.completed',
    'translation.live.separated',
    'refine.language.preserved',
  ]),
  'long-call': Object.freeze([
    'recording.start.committed',
    'capture.route.preserved',
    'recording.stop.durable',
    'post-capture.admission.completed',
  ]),
  'source-callback-interruption': Object.freeze([
    'recording.start.committed',
    'capture.route.preserved',
    'capture.callback.recovered',
    'recording.stop.durable',
    'post-capture.admission.completed',
  ]),
  'model-cold-start': Object.freeze([
    'recording.start.committed',
    'recording.stop.durable',
    'post-capture.admission.completed',
  ]),
});

export const FIXTURES_REQUIRING_AFTER_REFINE = new Set(['mixed-language']);

const CODE_PATTERN = /^[A-Za-z0-9._-]{1,120}$/;
const HOST_PATTERN = /^[a-z0-9.:[\]-]{1,253}$/;
const DIGEST_PATTERN = /^[0-9a-f]{64}$/;
const REFERENCE_PATTERN = /^meeting-[0-9a-f]{12}$/;
const LABEL_PATTERN = /^[A-Za-z0-9 ._/+()\-]{1,160}$/;
const IDENTIFIER_PATTERN = /^[A-Za-z0-9._/+()\-]{1,160}$/;
const VERSION_PATTERN = /^[A-Za-z0-9._+\-]{1,40}$/;
const OPERATING_SYSTEM_PATTERN = /^(?:Version [0-9.]+ \(Build [A-Za-z0-9]+\)|macOS [0-9.]+)$/;
const ISO_TIMESTAMP_PATTERN = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:\d{2}(?::\d{2})?)?$/;

const MAX_INT64 = (1n << 63n) - 1n;
const MAX_UINT64 = (1n << 64n) - 1n;

export class EvidenceError extends Error {
  constructor(message) {
    super(message);
    this.name = 'EvidenceError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function expandHome(inputPath) {
  const value = String(inputPath);
  if (value === '~') {
    return homedir();
  }
  if (value.startsWith('~/')) {
    return join(homedir(), value.slice(2));
  }
  return value;
}

export function objectShape(value, path, required, optional = []) {
  if (!isPlainObject(value)) {
    throw new EvidenceError(`${path} must be an object`);
  }
  const requiredSet = new Set(required);
  const allowedSet = new Set([...required, ...optional]);
  const keys = Object.keys(value);
  const keySet = new Set(keys);
  const missing = [...requiredSet].filter(key => !keySet.has(key)).sort(compareCodePoints);
  const extra = keys.filter(key => !allowedSet.has(key)).sort(compareCodePoints);
  if (missing.length > 0) {
    throw new EvidenceError(`${path} is missing keys: ${missing.join(', ')}`);
  }
  if (extra.length > 0) {
    throw new EvidenceError(`${path} contains forbidden keys: ${extra.join(', ')}`);
  }
  return value;
}

export function array(value, path, maximum = null) {
  if (!Array.isArray(value)) {
    throw new EvidenceError(`${path} must be an array`);
  }
  if (maximum !== null && value.length > maximum) {
    throw new EvidenceError(`${path} exceeds the ${maximum}-item safety limit`);
  }
  return value;
}

export function integer(value, path, minimum = 0) {
  if (typeof value === 'bigint') {
    if (value < BigInt(minimum)) {
      throw new EvidenceError(`${path} must be an integer >= ${minimum}`);
    }
    return value;
  }
  if (typeof value !== 'number' || !Number.isInteger(value) || value < minimum) {
    throw new EvidenceError(`${path} must be an integer >= ${minimum}`);
  }
  return value;
}

export function number(value, path, minimum = null, maximum = null) {
  let numeric;
  if (typeof value === 'bigint') {
    numeric = Number(value);
  } else if (typeof value === 'number') {
    numeric = value;
  } else {
    throw new EvidenceError(`${path} must be numeric`);
  }
  if (!Number.isFinite(numeric)) {
    throw new EvidenceError(`${path} must be finite`);
  }
  if (minimum !== null && numeric < minimum) {
    throw new EvidenceError(`${path} must be >= ${minimum}`);
  }
  if (maximum !== null && numeric > maximum) {
    throw new EvidenceError(`${path} must be <= ${maximum}`);
  }
  return numeric;
}

export function string(value, path, pattern = null) {
  if (typeof value !== 'string' || value.length === 0) {
    throw new EvidenceError(`${path} must be a non-empty string`);
  }
  if (pattern !== null && !pattern.test(value)) {
    throw new EvidenceError(`${path} has an unsafe value`);
  }
  return value;
}

export function label(value, path) {
  const checked = string(value, path, LABEL_PATTERN);
  if (checked.startsWith('/') || checked.includes('://') || checked.includes('\\') || checked.includes('../')) {
    throw new EvidenceError(`${path} resembles a path or URL`);
  }
  return checked;
}

export function parseTimestampNanos(value, path) {
  const checked = string(value, path);
  if (checked.length > 64) {
    throw new EvidenceError(`${path} exceeds the timestamp safety limit`);
  }
  const match = ISO_TIMESTAMP_PATTERN.exec(checked);
  if (!match) {
    throw new EvidenceError(`${path} must be an ISO-8601 timestamp`);
  }
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6]);
  const fracRaw = match[7] ?? '';
  const offset = match[8];
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) {
    throw new EvidenceError(`${path} must be an ISO-8601 timestamp`);
  }
  const probe = new Date(Date.UTC(year, month - 1, day, hour, minute, second));
  if (
    probe.getUTCFullYear() !== year
    || probe.getUTCMonth() !== month - 1
    || probe.getUTCDate() !== day
  ) {
    throw new EvidenceError(`${path} must be an ISO-8601 timestamp`);
  }
  if (!offset) {
    throw new EvidenceError(`${path} must include a UTC offset`);
  }
  let offsetSeconds = 0;
  if (offset !== 'Z') {
    const sign = offset[0] === '+' ? 1 : -1;
    const parts = offset.slice(1).split(':').map(Number);
    const [offHour, offMin, offSec = 0] = parts;
    if (offHour > 23 || offMin > 59 || offSec > 59) {
      throw new EvidenceError(`${path} must be an ISO-8601 timestamp`);
    }
    offsetSeconds = sign * (offHour * 3600 + offMin * 60 + offSec);
  }
  const fracNanos = BigInt(fracRaw.padEnd(9, '0'));
  const epochSeconds = BigInt(Math.trunc(probe.getTime() / 1000)) - BigInt(offsetSeconds);
  return epochSeconds * 1_000_000_000n + fracNanos;
}

export function timestamp(value, path) {
  parseTimestampNanos(value, path);
  return value;
}

function optional(document, key, validator, path) {
  if (Object.prototype.hasOwnProperty.call(document, key) && document[key] !== null) {
    validator(document[key], `${path}.${key}`);
  }
}

function unsignedBytes(value, path) {
  const checked = integer(value, path);
  if (BigInt(checked) > MAX_UINT64) {
    throw new EvidenceError(`${path} exceeds UInt64`);
  }
}

function closedValue(value, path, allowed) {
  if (typeof value !== 'string' || !allowed.includes(value)) {
    throw new EvidenceError(`${path} has an unsupported value`);
  }
  return value;
}

function validateHost(value, path) {
  const host = objectShape(
    value,
    path,
    ['physicalMemoryBytes', 'lowPowerModeEnabled', 'modelResidency'],
    ['processFootprintBytes', 'processCPUSeconds', 'thermalState'],
  );
  unsignedBytes(host.physicalMemoryBytes, `${path}.physicalMemoryBytes`);
  optional(host, 'processFootprintBytes', unsignedBytes, path);
  optional(host, 'processCPUSeconds', (item, itemPath) => number(item, itemPath, 0), path);
  optional(
    host,
    'thermalState',
    (item, itemPath) => closedValue(item, itemPath, ['nominal', 'fair', 'serious', 'critical']),
    path,
  );
  if (typeof host.lowPowerModeEnabled !== 'boolean') {
    throw new EvidenceError(`${path}.lowPowerModeEnabled must be a boolean`);
  }
  const families = ['liveSpeech', 'qualitySpeech', 'speakerDiarization', 'languageIntelligence', 'semanticEmbedding'];
  const states = ['unloaded', 'loading', 'resident', 'releasing'];
  const seen = new Set();
  const residency = array(host.modelResidency, `${path}.modelResidency`, families.length);
  for (let index = 0; index < residency.length; index += 1) {
    const recordPath = `${path}.modelResidency[${index}]`;
    const record = objectShape(
      residency[index],
      recordPath,
      ['family', 'status', 'activeUseCount'],
      ['measuredFootprintBytes'],
    );
    const family = closedValue(record.family, `${recordPath}.family`, families);
    if (seen.has(family)) {
      throw new EvidenceError(`${recordPath}.family must be unique`);
    }
    seen.add(family);
    closedValue(record.status, `${recordPath}.status`, states);
    const activeUseCount = integer(record.activeUseCount, `${recordPath}.activeUseCount`);
    if (BigInt(activeUseCount) > MAX_INT64) {
      throw new EvidenceError(`${recordPath}.activeUseCount exceeds Int64`);
    }
    optional(record, 'measuredFootprintBytes', unsignedBytes, recordPath);
  }
}

function validateEnvironment(value, version) {
  const path = 'report.environment';
  const environment = objectShape(
    value,
    path,
    ['appVersion', 'buildVersion', 'operatingSystem', 'models'],
    version === 3 ? ['host'] : [],
  );
  string(environment.appVersion, `${path}.appVersion`, VERSION_PATTERN);
  string(environment.buildVersion, `${path}.buildVersion`, VERSION_PATTERN);
  string(environment.operatingSystem, `${path}.operatingSystem`, OPERATING_SYSTEM_PATTERN);
  const models = array(environment.models, `${path}.models`, 100);
  for (let index = 0; index < models.length; index += 1) {
    const modelPath = `${path}.models[${index}]`;
    const model = objectShape(models[index], modelPath, ['capability', 'state']);
    string(model.capability, `${modelPath}.capability`, CODE_PATTERN);
    string(model.state, `${modelPath}.state`, CODE_PATTERN);
  }
  optional(environment, 'host', validateHost, path);
}

function validateStorage(value) {
  const path = 'report.storage';
  const storage = objectShape(
    value,
    path,
    ['schemaVersion', 'privacyTrackingStartedAt', 'meetingCount'],
  );
  integer(storage.schemaVersion, `${path}.schemaVersion`, 1);
  timestamp(storage.privacyTrackingStartedAt, `${path}.privacyTrackingStartedAt`);
  integer(storage.meetingCount, `${path}.meetingCount`);
}

function validateAudio(value, path) {
  const audio = objectShape(
    value,
    path,
    ['channel', 'role', 'healthStatus'],
    [
      'container',
      'codec',
      'sampleRate',
      'channelCount',
      'durationSeconds',
      'byteCount',
      'peakDBFS',
      'rmsDBFS',
    ],
  );
  for (const key of ['channel', 'role', 'healthStatus']) {
    string(audio[key], `${path}.${key}`, CODE_PATTERN);
  }
  for (const key of ['container', 'codec']) {
    optional(audio, key, (item, itemPath) => string(item, itemPath, CODE_PATTERN), path);
  }
  optional(audio, 'sampleRate', (item, itemPath) => number(item, itemPath, 1), path);
  optional(audio, 'channelCount', (item, itemPath) => integer(item, itemPath, 1), path);
  for (const key of ['durationSeconds', 'byteCount']) {
    optional(audio, key, (item, itemPath) => number(item, itemPath, 0), path);
  }
  for (const key of ['peakDBFS', 'rmsDBFS']) {
    optional(audio, key, number, path);
  }
}

function validateTranscript(value, path) {
  const transcript = objectShape(value, path, [
    'segmentCount',
    'microphoneSegmentCount',
    'systemSegmentCount',
    'attributedSegmentCount',
  ]);
  const counts = {};
  for (const [key, item] of Object.entries(transcript)) {
    counts[key] = BigInt(integer(item, `${path}.${key}`));
  }
  const total = counts.segmentCount;
  if (counts.microphoneSegmentCount + counts.systemSegmentCount > total) {
    throw new EvidenceError(`${path} channel counts exceed segmentCount`);
  }
  if (counts.attributedSegmentCount > total) {
    throw new EvidenceError(`${path}.attributedSegmentCount exceeds segmentCount`);
  }
}

function validateJob(value, path) {
  const job = objectShape(
    value,
    path,
    [
      'kind',
      'inputFingerprintDigest',
      'state',
      'progress',
      'attempt',
      'maxAttempts',
      'createdAt',
      'updatedAt',
    ],
    ['notBefore', 'errorCode', 'startedAt', 'finishedAt'],
  );
  for (const key of ['kind', 'state']) {
    string(job[key], `${path}.${key}`, CODE_PATTERN);
  }
  string(job.inputFingerprintDigest, `${path}.inputFingerprintDigest`, DIGEST_PATTERN);
  number(job.progress, `${path}.progress`, 0, 1);
  const attempt = BigInt(integer(job.attempt, `${path}.attempt`));
  const maximum = BigInt(integer(job.maxAttempts, `${path}.maxAttempts`, 1));
  if (attempt > maximum) {
    throw new EvidenceError(`${path}.attempt exceeds maxAttempts`);
  }
  for (const key of ['createdAt', 'updatedAt', 'notBefore', 'startedAt', 'finishedAt']) {
    optional(job, key, timestamp, path);
  }
  optional(job, 'errorCode', (item, itemPath) => string(item, itemPath, CODE_PATTERN), path);
}

function validateGeneration(value, path) {
  const run = objectShape(
    value,
    path,
    ['kind', 'providerID', 'modelID', 'inputFingerprintDigest', 'startedAt'],
    ['modelRevision', 'outputLanguage', 'finishedAt', 'outcome'],
  );
  string(run.kind, `${path}.kind`, CODE_PATTERN);
  string(run.providerID, `${path}.providerID`, IDENTIFIER_PATTERN);
  string(run.modelID, `${path}.modelID`, IDENTIFIER_PATTERN);
  string(run.inputFingerprintDigest, `${path}.inputFingerprintDigest`, DIGEST_PATTERN);
  timestamp(run.startedAt, `${path}.startedAt`);
  for (const key of ['modelRevision', 'outputLanguage']) {
    optional(run, key, (item, itemPath) => string(item, itemPath, IDENTIFIER_PATTERN), path);
  }
  optional(run, 'finishedAt', timestamp, path);
  optional(run, 'outcome', (item, itemPath) => string(item, itemPath, CODE_PATTERN), path);
}

function validatePrivacy(value, path) {
  const receipt = objectShape(value, path, [
    'status',
    'coverage',
    'syncDisclosure',
    'trackingStartedAt',
    'events',
  ]);
  for (const key of ['status', 'coverage', 'syncDisclosure']) {
    string(receipt[key], `${path}.${key}`, CODE_PATTERN);
  }
  timestamp(receipt.trackingStartedAt, `${path}.trackingStartedAt`);
  const events = array(receipt.events, `${path}.events`, 10_000);
  for (let index = 0; index < events.length; index += 1) {
    const eventPath = `${path}.events[${index}]`;
    const event = objectShape(
      events[index],
      eventPath,
      [
        'operation',
        'destinationScope',
        'destinationHost',
        'dataClassification',
        'consentSource',
        'providerID',
        'attemptedAt',
      ],
      ['modelID'],
    );
    for (const key of ['operation', 'destinationScope', 'dataClassification', 'consentSource']) {
      string(event[key], `${eventPath}.${key}`, CODE_PATTERN);
    }
    for (const key of ['destinationHost', 'providerID']) {
      string(event[key], `${eventPath}.${key}`, HOST_PATTERN);
    }
    optional(event, 'modelID', (item, itemPath) => string(item, itemPath, IDENTIFIER_PATTERN), eventPath);
    timestamp(event.attemptedAt, `${eventPath}.attemptedAt`);
  }
}

function validateMeeting(value, path) {
  const meeting = objectShape(
    value,
    path,
    [
      'reference',
      'lifecycleState',
      'transcriptRevision',
      'audioAssets',
      'transcript',
      'processingJobs',
      'generationRuns',
      'privacyReceipt',
    ],
    ['lastProcessingError'],
  );
  string(meeting.reference, `${path}.reference`, REFERENCE_PATTERN);
  string(meeting.lifecycleState, `${path}.lifecycleState`, CODE_PATTERN);
  integer(meeting.transcriptRevision, `${path}.transcriptRevision`);
  optional(meeting, 'lastProcessingError', (item, itemPath) => string(item, itemPath, CODE_PATTERN), path);
  const assets = array(meeting.audioAssets, `${path}.audioAssets`, 10);
  for (let index = 0; index < assets.length; index += 1) {
    validateAudio(assets[index], `${path}.audioAssets[${index}]`);
  }
  validateTranscript(meeting.transcript, `${path}.transcript`);
  const jobs = array(meeting.processingJobs, `${path}.processingJobs`, 10_000);
  for (let index = 0; index < jobs.length; index += 1) {
    validateJob(jobs[index], `${path}.processingJobs[${index}]`);
  }
  const runs = array(meeting.generationRuns, `${path}.generationRuns`, 10_000);
  for (let index = 0; index < runs.length; index += 1) {
    validateGeneration(runs[index], `${path}.generationRuns[${index}]`);
  }
  validatePrivacy(meeting.privacyReceipt, `${path}.privacyReceipt`);
}

export function validateReport(report) {
  const root = objectShape(report, 'report', [
    'formatVersion',
    'generatedAt',
    'environment',
    'storage',
    'meetings',
  ]);
  const version = integer(root.formatVersion, 'report.formatVersion');
  if (typeof version !== 'number' || !SUPPORT_FORMAT_VERSIONS.includes(version)) {
    throw new EvidenceError('report.formatVersion must be 2 or 3');
  }
  timestamp(root.generatedAt, 'report.generatedAt');
  validateEnvironment(root.environment, version);
  validateStorage(root.storage);
  const meetings = array(root.meetings, 'report.meetings', 100_000);
  for (let index = 0; index < meetings.length; index += 1) {
    validateMeeting(meetings[index], `report.meetings[${index}]`);
  }
  if (BigInt(root.storage.meetingCount) !== BigInt(meetings.length)) {
    throw new EvidenceError('report.storage.meetingCount does not match meetings');
  }
}

function parsePlistValue(node) {
  switch (node.localName) {
    case 'dict': {
      const result = {};
      for (let index = 0; index < node.children.length; index += 2) {
        const keyNode = node.children[index];
        const valueNode = node.children[index + 1];
        if (!keyNode || keyNode.localName !== 'key' || !valueNode) {
          throw new EvidenceError('invalid Info.plist dict structure');
        }
        result[keyNode.text] = parsePlistValue(valueNode);
      }
      return result;
    }
    case 'array':
      return node.children.map(parsePlistValue);
    case 'string':
    case 'date':
    case 'data':
      return node.text;
    case 'integer':
      return Number.parseInt(node.text, 10);
    case 'real':
      return Number.parseFloat(node.text);
    case 'true':
      return true;
    case 'false':
      return false;
    default:
      throw new EvidenceError(`unsupported Info.plist element: ${node.localName}`);
  }
}

function readInfoPlist(infoPath) {
  const raw = readFileSync(infoPath);
  if (raw.subarray(0, 8).toString('ascii') === 'bplist00') {
    const converted = execFileSync('/usr/bin/plutil', ['-convert', 'json', '-o', '-', infoPath], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    const parsed = JSON.parse(converted);
    if (!isPlainObject(parsed)) {
      throw new EvidenceError('app Info.plist root must be a dictionary');
    }
    return parsed;
  }
  const text = new TextDecoder('utf-8', {fatal: true}).decode(raw);
  const root = parseXml(text);
  if (root.localName !== 'plist' || root.children.length !== 1 || root.children[0].localName !== 'dict') {
    throw new EvidenceError('app Info.plist root must be a dictionary');
  }
  return parsePlistValue(root.children[0]);
}

function safeRealpath(pathValue) {
  try {
    return realpathSync(pathValue);
  } catch {
    return resolve(pathValue);
  }
}

export function safeAppMetadata(appPath) {
  const unresolved = expandHome(appPath);
  const resolved = safeRealpath(unresolved);
  const releaseResolved = safeRealpath(RELEASE_APP);
  if (unresolved === RELEASE_APP || resolved === RELEASE_APP || resolved === releaseResolved) {
    throw new EvidenceError('refusing to inspect /Applications/Portavoz.app; use Portavoz Dev.app');
  }
  const infoPath = join(unresolved, 'Contents', 'Info.plist');
  let infoStat;
  try {
    infoStat = statSync(infoPath);
  } catch {
    throw new EvidenceError(`app Info.plist not found: ${infoPath}`);
  }
  if (!infoStat.isFile()) {
    throw new EvidenceError(`app Info.plist not found: ${infoPath}`);
  }
  const info = readInfoPlist(infoPath);
  if (info.CFBundleIdentifier !== 'app.portavoz.mac.dev') {
    throw new EvidenceError('app bundle identifier is not app.portavoz.mac.dev');
  }
  return {
    version: string(info.CFBundleShortVersionString, 'app.version', VERSION_PATTERN),
    build: string(info.CFBundleVersion, 'app.build', VERSION_PATTERN),
  };
}

export function swVers(flag, {runner = execFileSync} = {}) {
  const stdout = runner('/usr/bin/sw_vers', [flag], {
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  return label(String(stdout).trim(), `macOS.${flag}`);
}

export function currentMacos({runner = execFileSync} = {}) {
  return {
    productVersion: swVers('-productVersion', {runner}),
    buildVersion: swVers('-buildVersion', {runner}),
  };
}

export function validateMacosObservation(value) {
  const observed = objectShape(value, 'macOS', ['productVersion', 'buildVersion']);
  return {
    productVersion: label(observed.productVersion, 'macOS.productVersion'),
    buildVersion: label(observed.buildVersion, 'macOS.buildVersion'),
  };
}

export function parseChecks(rawChecks, scenario) {
  const allowed = new Set(LEGACY_SCENARIOS[scenario]);
  const parsed = {};
  for (const raw of rawChecks) {
    const separator = raw.indexOf('=');
    if (separator < 0) {
      throw new EvidenceError(`check must use name=state: ${raw}`);
    }
    const name = raw.slice(0, separator);
    const state = raw.slice(separator + 1);
    if (!allowed.has(name)) {
      throw new EvidenceError(`unknown check for ${scenario}: ${name}`);
    }
    if (!CHECK_STATES.includes(state)) {
      throw new EvidenceError(`invalid check state for ${name}: ${state}`);
    }
    if (Object.prototype.hasOwnProperty.call(parsed, name)) {
      throw new EvidenceError(`duplicate check: ${name}`);
    }
    parsed[name] = state;
  }
  const result = {};
  for (const name of LEGACY_SCENARIOS[scenario]) {
    result[name] = parsed[name] ?? 'not-observed';
  }
  return result;
}

export function parseEvidence(rawEvidence, fixture) {
  const allowed = new Set(FIXTURES[fixture]);
  const parsed = {};
  for (const raw of rawEvidence) {
    const separator = raw.indexOf('=');
    if (separator < 0) {
      throw new EvidenceError(`evidence must use id=state: ${raw}`);
    }
    const identifier = raw.slice(0, separator);
    const state = raw.slice(separator + 1);
    if (!allowed.has(identifier)) {
      throw new EvidenceError(`unknown evidence for ${fixture}: ${identifier}`);
    }
    if (!CHECK_STATES.includes(state)) {
      throw new EvidenceError(`invalid evidence state for ${identifier}: ${state}`);
    }
    if (Object.prototype.hasOwnProperty.call(parsed, identifier)) {
      throw new EvidenceError(`duplicate evidence: ${identifier}`);
    }
    parsed[identifier] = state;
  }
  const result = {};
  for (const identifier of FIXTURES[fixture]) {
    result[identifier] = parsed[identifier] ?? 'not-observed';
  }
  return result;
}

export function outcome(checks) {
  const values = Object.values(checks);
  if (values.includes('fail')) {
    return 'fail';
  }
  if (values.every(state => state === 'pass')) {
    return 'pass';
  }
  return 'incomplete';
}

function escapeAsciiJsonString(value) {
  return JSON.stringify(value).replace(/[^\x00-\x7f]/g, char => {
    const code = char.charCodeAt(0).toString(16).padStart(4, '0');
    return `\\u${code}`;
  });
}

function serializeAsciiCanonicalJson(value, space = 2) {
  const indent = ' '.repeat(space);
  const write = (item, depth) => {
    if (typeof item === 'bigint') {
      return item.toString();
    }
    if (typeof item === 'string') {
      return escapeAsciiJsonString(item);
    }
    if (item === null || typeof item !== 'object') {
      return JSON.stringify(item);
    }
    const inner = space ? `\n${indent.repeat(depth + 1)}` : '';
    const close = space ? `\n${indent.repeat(depth)}` : '';
    const separator = space ? ': ' : ':';
    const parts = Array.isArray(item)
      ? item.map(element => write(element, depth + 1))
      : Object.keys(item)
        .sort(compareCodePoints)
        .map(key => `${escapeAsciiJsonString(key)}${separator}${write(item[key], depth + 1)}`);
    const [open, end] = Array.isArray(item) ? ['[', ']'] : ['{', '}'];
    return parts.length === 0 ? open + end : `${open}${inner}${parts.join(`,${inner}`)}${close}${end}`;
  };
  return write(value, 0);
}

export function writeJson(filePath, value) {
  const temporary = `${filePath}.tmp`;
  writeFileSync(temporary, `${serializeAsciiCanonicalJson(value, 2)}\n`, 'utf8');
  chmodSync(temporary, 0o600);
  renameSync(temporary, filePath);
}

export function loadReport(filePath, reportLabel) {
  const reportPath = expandHome(filePath);
  let info;
  try {
    info = statSync(reportPath);
  } catch {
    throw new EvidenceError(`${reportLabel} support report not found: ${reportPath}`);
  }
  if (!info.isFile()) {
    throw new EvidenceError(`${reportLabel} support report not found: ${reportPath}`);
  }
  if (info.size > MAX_REPORT_BYTES) {
    throw new EvidenceError(`${reportLabel} support report exceeds the 25 MiB safety limit`);
  }
  let report;
  try {
    const text = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(reportPath));
    report = JSON.parse(text, (_key, value, context) => {
      if (typeof value === 'number' && context?.source && /^-?\d+$/.test(context.source)) {
        const exact = BigInt(context.source);
        if (exact > BigInt(Number.MAX_SAFE_INTEGER) || exact < -BigInt(Number.MAX_SAFE_INTEGER)) {
          return exact;
        }
      }
      return value;
    });
  } catch {
    throw new EvidenceError(`${reportLabel} support report is not valid UTF-8 JSON`);
  }
  validateReport(report);
  return report;
}

function reportMeeting(report, reference, reportLabel) {
  const matches = report.meetings.filter(meeting => meeting.reference === reference);
  if (matches.length !== 1) {
    throw new EvidenceError(
      `${reportLabel} support report must contain meeting reference exactly once: ${reference}`,
    );
  }
  return matches[0];
}

function reportMetadata(report, meeting) {
  return {
    formatVersion: report.formatVersion,
    generatedAt: report.generatedAt,
    meetingCount: report.storage.meetingCount,
    selectedMeeting: {
      lifecycleState: meeting.lifecycleState,
      transcriptRevision: meeting.transcriptRevision,
      audioAssetCount: meeting.audioAssets.length,
      segmentCount: meeting.transcript.segmentCount,
      processingJobCount: meeting.processingJobs.length,
    },
  };
}

function ensureReportMatchesApp(report, app, reportLabel) {
  const {environment} = report;
  if (environment.appVersion !== app.version) {
    throw new EvidenceError(`${reportLabel} support report app version does not match bundle`);
  }
  if (environment.buildVersion !== app.build) {
    throw new EvidenceError(`${reportLabel} support report build does not match bundle`);
  }
}

function ensureEvidenceMatchesReport(evidence, meeting) {
  if (evidence['recording.stop.durable'] === 'pass' && meeting.lifecycleState === 'recording') {
    throw new EvidenceError(
      'recording.stop.durable cannot pass while the meeting is still recording',
    );
  }
  if (evidence['post-capture.admission.completed'] === 'pass' && meeting.audioAssets.length === 0) {
    throw new EvidenceError(
      'post-capture.admission.completed cannot pass without an audio asset',
    );
  }
  if (evidence['capture.route.preserved'] === 'pass') {
    const channels = new Set(meeting.audioAssets.map(asset => asset.channel));
    if (!channels.has('microphone') || !channels.has('system')) {
      throw new EvidenceError(
        'capture.route.preserved cannot pass without microphone and system assets',
      );
    }
  }
}

function publishPackage(outputPath, manifest, reports) {
  const output = expandHome(outputPath);
  if (existsSync(output)) {
    throw new EvidenceError(`output directory already exists: ${output}`);
  }
  const parent = dirname(output);
  mkdirSync(parent, {recursive: true});
  const staging = join(parent, `.${basename(output)}.field-evidence-${process.pid}`);
  if (existsSync(staging)) {
    throw new EvidenceError(`temporary evidence directory already exists: ${staging}`);
  }
  mkdirSync(staging, {mode: 0o700});
  chmodSync(staging, 0o700);
  try {
    writeJson(join(staging, 'manifest.json'), manifest);
    for (const [filename, report] of Object.entries(reports)) {
      writeJson(join(staging, filename), report);
    }
    renameSync(staging, output);
  } catch (error) {
    rmSync(staging, {recursive: true, force: true});
    throw error;
  }
  return output;
}

function collectLegacy(args, app, systemObserver) {
  if (args.evidence.length > 0 || args.afterRefineReport !== null || args.meetingReference !== null) {
    throw new EvidenceError('legacy --scenario accepts only --report and --check evidence');
  }
  const report = loadReport(args.report, 'scenario');
  const checks = parseChecks(args.check, args.scenario);
  const elapsed = args.elapsedSeconds === null
    ? null
    : number(args.elapsedSeconds, 'elapsedSeconds', 0, 86_400);

  const manifest = {
    protocolVersion: LEGACY_PROTOCOL_VERSION,
    collectedAt: new Date().toISOString(),
    scenario: args.scenario,
    outcome: outcome(checks),
    checks,
    elapsedSeconds: elapsed,
    app,
    macOS: validateMacosObservation(systemObserver()),
    supportReport: {
      formatVersion: report.formatVersion,
      generatedAt: report.generatedAt,
      meetingCount: report.storage.meetingCount,
    },
  };
  const output = publishPackage(args.output, manifest, {'support-diagnostics.json': report});
  return {output, manifest};
}

function collectFixture(args, app, systemObserver) {
  if (args.check.length > 0) {
    throw new EvidenceError('canonical --fixture accepts --evidence, not --check');
  }
  if (!args.meetingReference) {
    throw new EvidenceError('canonical --fixture requires --meeting-reference');
  }
  const reference = string(args.meetingReference, 'meetingReference', REFERENCE_PATTERN);
  const before = loadReport(args.report, 'before-Refine');
  ensureReportMatchesApp(before, app, 'before-Refine');
  const beforeMeeting = reportMeeting(before, reference, 'before-Refine');
  const evidence = parseEvidence(args.evidence, args.fixture);
  ensureEvidenceMatchesReport(evidence, beforeMeeting);

  let after = null;
  let afterMeeting = null;
  if (args.afterRefineReport !== null) {
    after = loadReport(args.afterRefineReport, 'after-Refine');
    ensureReportMatchesApp(after, app, 'after-Refine');
    afterMeeting = reportMeeting(after, reference, 'after-Refine');
    const beforeGeneratedAt = parseTimestampNanos(before.generatedAt, 'report.generatedAt');
    const afterGeneratedAt = parseTimestampNanos(after.generatedAt, 'report.generatedAt');
    if (afterGeneratedAt < beforeGeneratedAt) {
      throw new EvidenceError('after-Refine support report predates the before-Refine report');
    }
  } else if (FIXTURES_REQUIRING_AFTER_REFINE.has(args.fixture)) {
    throw new EvidenceError(`${args.fixture} requires --after-refine-report`);
  }

  if (evidence['refine.language.preserved'] === 'pass') {
    if (afterMeeting === null) {
      throw new EvidenceError('refine.language.preserved requires --after-refine-report');
    }
    if (BigInt(afterMeeting.transcriptRevision) <= BigInt(beforeMeeting.transcriptRevision)) {
      throw new EvidenceError(
        'refine.language.preserved cannot pass without a newer transcript revision',
      );
    }
  }

  const elapsed = args.elapsedSeconds === null
    ? null
    : number(args.elapsedSeconds, 'elapsedSeconds', 0, 86_400);
  const manifest = {
    protocolVersion: PROTOCOL_VERSION,
    collectedAt: new Date().toISOString(),
    fixture: args.fixture,
    meetingReference: reference,
    outcome: outcome(evidence),
    evidence: Object.entries(evidence).map(([identifier, state]) => ({
      id: identifier,
      subsystem: EVIDENCE_SUBSYSTEMS[identifier],
      state,
    })),
    elapsedSeconds: elapsed,
    app,
    macOS: validateMacosObservation(systemObserver()),
    supportReports: {
      beforeRefine: reportMetadata(before, beforeMeeting),
      afterRefine: after !== null && afterMeeting !== null
        ? reportMetadata(after, afterMeeting)
        : null,
    },
  };
  const reports = {'support-before-refine.json': before};
  if (after !== null) {
    reports['support-after-refine.json'] = after;
  }
  const output = publishPackage(args.output, manifest, reports);
  return {output, manifest};
}

export function collect(args, systemObserver = currentMacos) {
  const app = safeAppMetadata(args.app);
  if (args.fixture) {
    return collectFixture(args, app, systemObserver);
  }
  return collectLegacy(args, app, systemObserver);
}

class UsageError extends Error {}

function parseArgs(argv) {
  const args = {
    fixture: null,
    scenario: null,
    report: null,
    afterRefineReport: null,
    meetingReference: null,
    output: null,
    app: DEFAULT_APP,
    check: [],
    evidence: [],
    elapsedSeconds: null,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    const nextValue = () => {
      if (index + 1 >= argv.length) {
        throw new UsageError(`option ${token} requires a value`);
      }
      index += 1;
      return argv[index];
    };
    switch (token) {
      case '-h':
      case '--help':
        return {help: true};
      case '--fixture': {
        const value = nextValue();
        if (!Object.prototype.hasOwnProperty.call(FIXTURES, value)) {
          throw new UsageError(`invalid --fixture: ${value}`);
        }
        args.fixture = value;
        break;
      }
      case '--scenario': {
        const value = nextValue();
        if (!Object.prototype.hasOwnProperty.call(LEGACY_SCENARIOS, value)) {
          throw new UsageError(`invalid --scenario: ${value}`);
        }
        args.scenario = value;
        break;
      }
      case '--report':
        args.report = nextValue();
        break;
      case '--after-refine-report':
        args.afterRefineReport = nextValue();
        break;
      case '--meeting-reference':
        args.meetingReference = nextValue();
        break;
      case '--output':
        args.output = nextValue();
        break;
      case '--app':
        args.app = nextValue();
        break;
      case '--check':
        args.check.push(nextValue());
        break;
      case '--evidence':
        args.evidence.push(nextValue());
        break;
      case '--elapsed-seconds': {
        const raw = nextValue();
        const parsed = Number(raw);
        if (raw.trim() === '' || Number.isNaN(parsed)) {
          throw new UsageError(`invalid --elapsed-seconds value: ${raw}`);
        }
        args.elapsedSeconds = parsed;
        break;
      }
      default:
        throw new UsageError(`unrecognized argument: ${token}`);
    }
  }
  if (args.fixture && args.scenario) {
    throw new UsageError('argument --scenario: not allowed with argument --fixture');
  }
  if (!args.fixture && !args.scenario) {
    throw new UsageError('one of the arguments --fixture --scenario is required');
  }
  if (!args.report) {
    throw new UsageError('the following arguments are required: --report');
  }
  if (!args.output) {
    throw new UsageError('the following arguments are required: --output');
  }
  return args;
}

export function main(
  argv = process.argv.slice(2),
  {systemObserver = currentMacos, stdout = process.stdout, stderr = process.stderr} = {},
) {
  let args;
  try {
    args = parseArgs(argv);
  } catch (error) {
    if (error instanceof UsageError) {
      stderr.write(`usage error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
  if (args.help) {
    stdout.write('usage: collect-field-evidence.mjs (--fixture FIXTURE | --scenario SCENARIO) --report PATH --output DIR [--after-refine-report PATH] [--meeting-reference REF] [--app PATH] [--check NAME=STATE ...] [--evidence ID=STATE ...] [--elapsed-seconds SECONDS]\n');
    return 0;
  }
  try {
    const {output, manifest} = collect(args, systemObserver);
    stdout.write(`OK -> ${output}\n`);
    const mode = Object.prototype.hasOwnProperty.call(manifest, 'fixture') ? 'fixture' : 'scenario';
    stdout.write(`${mode}=${manifest[mode]} outcome=${manifest.outcome}\n`);
    return 0;
  } catch (error) {
    stderr.write(`error: ${error.message}\n`);
    return 2;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
