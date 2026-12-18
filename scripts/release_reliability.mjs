#!/usr/bin/env node
// Create and evaluate privacy-safe Portavoz release reliability receipts.

import {createHash} from 'node:crypto';
import {
  chmodSync,
  lstatSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {homedir} from 'node:os';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson, compareCodePoints} from './strict_json.mjs';

export const RECEIPT_SCHEMA_VERSION = 1;
export const CONTRACT_SCHEMA_VERSION = 2;
export const SCORECARD_SCHEMA_VERSION = 2;
export const MINIMUM_MACOS_MAJOR = 26;
export const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(REPOSITORY, 'docs', 'evidence', 'reliability-gates.json');

export const PROOF_CLASSES = new Set([
  'deterministic-automated',
  'candidate-automated',
  'source-integration',
  'signed-build',
  'production-sync',
  'real-hardware',
  'assistive-technology',
  'user-field',
]);

export const DETERMINISTIC_PROOFS = Object.freeze([
  'repository-hygiene',
  'swift-gates',
  'recording-stress',
  'language-corpus',
  'reliability-ui',
]);

export const DISTRIBUTION_PROOFS = Object.freeze(['distribution']);

export const QUALIFICATION_RECEIPTS = Object.freeze({
  'candidate-automation': Object.freeze({
    class: 'candidate-automated',
    proofs: Object.freeze([
      'finite-scope',
      'autonomous-validation',
      'model-gated',
      'performance-ledger',
      'resource-baseline',
      'long-capture',
      'upgrade-recovery',
      'complete-bilingual-ui',
    ]),
  }),
  'source-integration': Object.freeze({
    class: 'source-integration',
    proofs: Object.freeze(['reviewed', 'hosted-ci']),
    authorityKind: 'source-integration-authority',
  }),
  'production-sync': Object.freeze({
    class: 'production-sync',
    proofs: Object.freeze(['admission']),
    authorityKind: 'production-sync-authority',
  }),
  'assistive-technology': Object.freeze({
    class: 'assistive-technology',
    proofs: Object.freeze(['voiceover-tahoe', 'voice-control-tahoe']),
    authorityKind: 'assistive-technology-authority',
  }),
});

export const CONTRACT_PROOF_IDS = Object.freeze([
  'deterministic.repository-hygiene',
  'deterministic.swift-gates',
  'deterministic.recording-stress',
  'deterministic.language-corpus',
  'deterministic.reliability-ui',
  'candidate.finite-scope',
  'candidate.autonomous-validation',
  'candidate.model-gated',
  'candidate.performance-ledger',
  'candidate.resource-baseline',
  'candidate.long-capture',
  'candidate.upgrade-recovery',
  'candidate.complete-bilingual-ui',
  'integration.reviewed',
  'integration.hosted-ci',
  'signed.distribution',
  'sync.production-admission',
  'hardware.built-in.tahoe',
  'hardware.airpods.tahoe',
  'hardware.callback-recovery',
  'hardware.long-call',
  'hardware.model-cold-start',
  'assistive.voiceover.tahoe',
  'assistive.voice-control.tahoe',
  'field.mixed-language',
]);

export const FIXTURES = new Set([
  'built-in-speaker-mic',
  'airpods',
  'mixed-language',
  'long-call',
  'source-callback-interruption',
  'model-cold-start',
]);

export const EVIDENCE_SUBSYSTEMS = Object.freeze({
  'recording.start.committed': 'recording-start',
  'capture.route.preserved': 'capture-route',
  'capture.callback.recovered': 'callback-recovery',
  'recording.stop.durable': 'stop-durability',
  'post-capture.admission.completed': 'post-capture-admission',
  'translation.live.separated': 'live-translation',
  'refine.language.preserved': 'refine',
});

export const FIXTURE_EVIDENCE = Object.freeze({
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

export const STATE_VALUES = new Set(['pass', 'fail', 'not-observed']);
export const FIELD_OUTCOME_VALUES = new Set(['pass', 'fail', 'incomplete']);
export const VERSION_PATTERN = /^[A-Za-z0-9._+-]{1,40}$/;
export const BUILD_PATTERN = /^[A-Za-z0-9._+-]{1,80}$/;
export const COMMIT_PATTERN = /^[0-9a-f]{40}$/;
export const DIGEST_PATTERN = /^[0-9a-f]{64}$/;
export const TIMESTAMP_PATTERN = /^[0-9T:.+\-Z]{10,64}$/;
export const REFERENCE_PATTERN = /^meeting-[0-9a-f]{12}$/;

const ISO_TIMESTAMP_PARTS = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(Z|[+-]\d{2}:\d{2})?$/;

export class ReliabilityError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ReliabilityError';
  }
}

export function expandHome(inputPath) {
  const value = String(inputPath);
  if (value === '~') {
    return homedir();
  }
  if (value.startsWith('~/')) {
    return join(homedir(), value.slice(2));
  }
  return value;
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function isRegularFile(filePath) {
  try {
    return statSync(filePath).isFile();
  } catch {
    return false;
  }
}

function isDirectory(filePath) {
  try {
    return statSync(filePath).isDirectory();
  } catch {
    return false;
  }
}

function isSymlink(filePath) {
  try {
    return lstatSync(filePath).isSymbolicLink();
  } catch {
    return false;
  }
}

function formatRepr(value) {
  if (typeof value === 'string') {
    return `'${value}'`;
  }
  if (value === null || value === undefined) {
    return 'None';
  }
  return String(value);
}

export function utcNow() {
  return new Date().toISOString();
}

export function canonicalDocumentSha256(document) {
  let payload;
  try {
    payload = Buffer.from(canonicalJson(document, 0), 'utf8');
  } catch {
    throw new ReliabilityError('authority document is not canonical JSON');
  }
  return createHash('sha256').update(payload).digest('hex');
}

export function objectShape(value, pathLabel, required, optional = []) {
  if (!isPlainObject(value)) {
    throw new ReliabilityError(`${pathLabel} must be an object`);
  }
  const requiredSet = new Set(required);
  const allowedSet = new Set([...requiredSet, ...optional]);
  const actualKeys = Object.keys(value);
  const missing = [...requiredSet].filter(key => !Object.prototype.hasOwnProperty.call(value, key)).sort(compareCodePoints);
  const extra = actualKeys.filter(key => !allowedSet.has(key)).sort(compareCodePoints);
  if (missing.length > 0) {
    throw new ReliabilityError(`${pathLabel} is missing keys: ${missing.join(', ')}`);
  }
  if (extra.length > 0) {
    throw new ReliabilityError(`${pathLabel} contains forbidden keys: ${extra.join(', ')}`);
  }
  return value;
}

export function safeString(value, pathLabel, pattern) {
  if (typeof value !== 'string' || !pattern.test(value)) {
    throw new ReliabilityError(`${pathLabel} has an unsafe value`);
  }
  return value;
}

export function integer(value, pathLabel, minimum = 0) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < minimum) {
    throw new ReliabilityError(`${pathLabel} must be an integer >= ${minimum}`);
  }
  return value;
}

export function number(value, pathLabel, minimum = 0, maximum = null) {
  if (typeof value !== 'number') {
    throw new ReliabilityError(`${pathLabel} must be numeric`);
  }
  if (!Number.isFinite(value)) {
    throw new ReliabilityError(`${pathLabel} must be finite`);
  }
  if (value < minimum || (maximum !== null && value > maximum)) {
    const limit = maximum !== null ? ` and <= ${maximum}` : '';
    throw new ReliabilityError(`${pathLabel} must be >= ${minimum}${limit}`);
  }
  return value;
}

export function timestamp(value, pathLabel) {
  const text = safeString(value, pathLabel, TIMESTAMP_PATTERN);
  const match = ISO_TIMESTAMP_PARTS.exec(text);
  if (!match) {
    throw new ReliabilityError(`${pathLabel} must be an ISO-8601 timestamp`);
  }
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6]);
  const offset = match[7];
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) {
    throw new ReliabilityError(`${pathLabel} must be an ISO-8601 timestamp`);
  }
  const probe = new Date(Date.UTC(year, month - 1, day, hour, minute, second));
  if (
    probe.getUTCFullYear() !== year
    || probe.getUTCMonth() !== month - 1
    || probe.getUTCDate() !== day
  ) {
    throw new ReliabilityError(`${pathLabel} must be an ISO-8601 timestamp`);
  }
  if (!offset) {
    throw new ReliabilityError(`${pathLabel} must include a UTC offset`);
  }
  if (offset !== 'Z') {
    const offsetHour = Number(offset.slice(1, 3));
    const offsetMinute = Number(offset.slice(4, 6));
    if (offsetHour > 23 || offsetMinute > 59) {
      throw new ReliabilityError(`${pathLabel} must be an ISO-8601 timestamp`);
    }
  }
  return text;
}

export function loadJson(inputPath, label, maximumBytes = 2 * 1024 * 1024) {
  const expanded = expandHome(inputPath);
  if (!isRegularFile(expanded)) {
    throw new ReliabilityError(`${label} not found: ${expanded}`);
  }
  if (statSync(expanded).size > maximumBytes) {
    throw new ReliabilityError(`${label} exceeds the size limit`);
  }
  let text;
  try {
    text = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(expanded));
  } catch {
    throw new ReliabilityError(`${label} is not valid UTF-8 JSON`);
  }
  try {
    return JSON.parse(text);
  } catch {
    throw new ReliabilityError(`${label} is not valid UTF-8 JSON`);
  }
}

export function writeJson(filePath, payload) {
  const target = expandHome(filePath);
  const parent = dirname(target);
  mkdirSync(parent, {recursive: true, mode: 0o700});
  chmodSync(parent, 0o700);
  const temporary = join(parent, `.${basename(target)}.${process.pid}.tmp`);
  writeFileSync(temporary, `${canonicalJson(payload, 2)}\n`, 'utf8');
  chmodSync(temporary, 0o600);
  renameSync(temporary, target);
}

export function writeText(filePath, text) {
  const target = expandHome(filePath);
  const parent = dirname(target);
  mkdirSync(parent, {recursive: true, mode: 0o700});
  chmodSync(parent, 0o700);
  const temporary = join(parent, `.${basename(target)}.${process.pid}.tmp`);
  writeFileSync(temporary, text, 'utf8');
  chmodSync(temporary, 0o600);
  renameSync(temporary, target);
}

export function receiptIdentity(document, label) {
  const identity = objectShape(
    document,
    label,
    ['schemaVersion', 'kind', 'collectedAt', 'release', 'proofs'],
  );
  if (integer(identity.schemaVersion, `${label}.schemaVersion`) !== RECEIPT_SCHEMA_VERSION) {
    throw new ReliabilityError(`${label}.schemaVersion must be ${RECEIPT_SCHEMA_VERSION}`);
  }
  timestamp(identity.collectedAt, `${label}.collectedAt`);
  const release = objectShape(
    identity.release,
    `${label}.release`,
    ['version', 'build'],
    ['commit'],
  );
  safeString(release.version, `${label}.release.version`, VERSION_PATTERN);
  safeString(release.build, `${label}.release.build`, BUILD_PATTERN);
  if (Object.prototype.hasOwnProperty.call(release, 'commit')) {
    safeString(release.commit, `${label}.release.commit`, COMMIT_PATTERN);
  }
  if (!Array.isArray(identity.proofs)) {
    throw new ReliabilityError(`${label}.proofs must be an array`);
  }
  return [identity, release];
}

export function validateProofs(rawProofs, expected, label, {requireComplete = false} = {}) {
  const proofs = {};
  for (let index = 0; index < rawProofs.length; index += 1) {
    const proof = objectShape(rawProofs[index], `${label}.proofs[${index}]`, ['id', 'state']);
    const identifier = safeString(proof.id, `${label}.proofs[${index}].id`, BUILD_PATTERN);
    if (Object.prototype.hasOwnProperty.call(proofs, identifier)) {
      throw new ReliabilityError(`${label} repeats proof: ${identifier}`);
    }
    if (!STATE_VALUES.has(proof.state)) {
      throw new ReliabilityError(`${label}.proofs[${index}].state must be pass, fail, or not-observed`);
    }
    proofs[identifier] = proof.state;
  }
  const expectedSet = new Set(expected);
  const actualKeys = Object.keys(proofs);
  const unknown = actualKeys.filter(key => !expectedSet.has(key)).sort(compareCodePoints);
  if (unknown.length > 0) {
    throw new ReliabilityError(`${label} has unknown proofs: ${unknown.join(', ')}`);
  }
  if (requireComplete) {
    const missing = [...expectedSet]
      .filter(key => !Object.prototype.hasOwnProperty.call(proofs, key))
      .sort(compareCodePoints);
    if (missing.length > 0) {
      throw new ReliabilityError(`${label} is missing proofs: ${missing.join(', ')}`);
    }
  }
  return proofs;
}

export function validateDeterministicReceipt(document) {
  const [receipt, release] = receiptIdentity(document, 'deterministic receipt');
  if (receipt.kind !== 'deterministic') {
    throw new ReliabilityError('deterministic receipt.kind must be deterministic');
  }
  if (!Object.prototype.hasOwnProperty.call(release, 'commit')) {
    throw new ReliabilityError('deterministic receipt.release.commit is required');
  }
  const proofs = validateProofs(
    receipt.proofs,
    DETERMINISTIC_PROOFS,
    'deterministic receipt',
    {requireComplete: true},
  );
  return [receipt, release, proofs];
}

export function validateDistributionReceipt(document) {
  const receipt = objectShape(
    document,
    'distribution receipt',
    ['schemaVersion', 'kind', 'collectedAt', 'release', 'artifact', 'proofs'],
  );
  const [identity, release] = receiptIdentity(
    {
      schemaVersion: receipt.schemaVersion,
      kind: receipt.kind,
      collectedAt: receipt.collectedAt,
      release: receipt.release,
      proofs: receipt.proofs,
    },
    'distribution receipt',
  );
  if (identity.kind !== 'distribution') {
    throw new ReliabilityError('distribution receipt.kind must be distribution');
  }
  if (!Object.prototype.hasOwnProperty.call(release, 'commit')) {
    throw new ReliabilityError('distribution receipt.release.commit is required');
  }
  const artifact = objectShape(receipt.artifact, 'distribution receipt.artifact', ['sha256']);
  safeString(artifact.sha256, 'distribution receipt.artifact.sha256', DIGEST_PATTERN);
  const proofs = validateProofs(
    receipt.proofs,
    DISTRIBUTION_PROOFS,
    'distribution receipt',
    {requireComplete: true},
  );
  return [receipt, release, proofs];
}

export function validateQualificationReceipt(document, label) {
  if (!isPlainObject(document)) {
    throw new ReliabilityError(`${label} must be an object`);
  }
  const rawScope = document.scope;
  const descriptor = Object.prototype.hasOwnProperty.call(QUALIFICATION_RECEIPTS, rawScope)
    ? QUALIFICATION_RECEIPTS[rawScope]
    : null;
  if (!descriptor) {
    throw new ReliabilityError(`${label}.scope is unknown`);
  }
  const authorityKeys = descriptor.authorityKind ? ['authoritySHA256'] : [];
  const receipt = objectShape(
    document,
    label,
    ['schemaVersion', 'kind', 'scope', 'collectedAt', 'release', 'proofs', ...authorityKeys],
  );
  const [identity, release] = receiptIdentity(
    {
      schemaVersion: receipt.schemaVersion,
      kind: receipt.kind,
      collectedAt: receipt.collectedAt,
      release: receipt.release,
      proofs: receipt.proofs,
    },
    label,
  );
  if (identity.kind !== 'qualification') {
    throw new ReliabilityError(`${label}.kind must be qualification`);
  }
  if (!Object.prototype.hasOwnProperty.call(release, 'commit')) {
    throw new ReliabilityError(`${label}.release.commit is required`);
  }
  const scope = safeString(receipt.scope, `${label}.scope`, BUILD_PATTERN);
  if (authorityKeys.length > 0) {
    safeString(receipt.authoritySHA256, `${label}.authoritySHA256`, DIGEST_PATTERN);
  }
  const proofs = validateProofs(
    receipt.proofs,
    descriptor.proofs,
    label,
    {requireComplete: true},
  );
  return [receipt, release, scope, proofs];
}

export function validateQualificationAuthority(receiptPath, receipt, scope, label) {
  const descriptor = QUALIFICATION_RECEIPTS[scope];
  const expectedKind = descriptor.authorityKind ?? null;
  if (expectedKind === null) {
    return;
  }
  if (basename(receiptPath) !== 'qualification.json') {
    throw new ReliabilityError(`${label} must retain its owner directory and qualification.json name`);
  }
  const authorityPath = join(dirname(receiptPath), 'authority.json');
  if (isSymlink(authorityPath)) {
    throw new ReliabilityError(`${label} authority must not be a symbolic link`);
  }
  const authority = loadJson(authorityPath, `${label} authority`);
  if (!isPlainObject(authority)) {
    throw new ReliabilityError(`${label} authority must be an object`);
  }
  for (const key of ['schemaVersion', 'kind', 'collectedAt', 'release']) {
    if (!Object.prototype.hasOwnProperty.call(authority, key)) {
      throw new ReliabilityError(`${label} authority is missing ${key}`);
    }
  }
  if (integer(authority.schemaVersion, `${label} authority.schemaVersion`) !== 1) {
    throw new ReliabilityError(`${label} authority.schemaVersion must be 1`);
  }
  if (authority.kind !== expectedKind) {
    throw new ReliabilityError(`${label} authority.kind is invalid`);
  }
  timestamp(authority.collectedAt, `${label} authority.collectedAt`);
  if (authority.collectedAt !== receipt.collectedAt) {
    throw new ReliabilityError(`${label} authority collection time differs`);
  }
  const authorityRelease = objectShape(
    authority.release,
    `${label} authority.release`,
    ['version', 'build', 'commit'],
  );
  for (const [key, pattern] of [
    ['version', VERSION_PATTERN],
    ['build', BUILD_PATTERN],
    ['commit', COMMIT_PATTERN],
  ]) {
    safeString(authorityRelease[key], `${label} authority.release.${key}`, pattern);
  }
  if (
    authorityRelease.version !== receipt.release.version
    || authorityRelease.build !== receipt.release.build
    || authorityRelease.commit !== receipt.release.commit
  ) {
    throw new ReliabilityError(`${label} authority release differs`);
  }
  const digest = canonicalDocumentSha256(authority);
  if (digest !== receipt.authoritySHA256) {
    throw new ReliabilityError(`${label} authority digest differs`);
  }
}

export function validateContract(document) {
  const root = objectShape(document, 'contract', ['schemaVersion', 'proofs']);
  if (integer(root.schemaVersion, 'contract.schemaVersion') !== CONTRACT_SCHEMA_VERSION) {
    throw new ReliabilityError(`contract.schemaVersion must be ${CONTRACT_SCHEMA_VERSION}`);
  }
  if (!Array.isArray(root.proofs) || root.proofs.length === 0) {
    throw new ReliabilityError('contract.proofs must be a non-empty array');
  }
  const proofs = [];
  const identifiers = new Set();
  const sourceAuthorities = new Set();
  for (let index = 0; index < root.proofs.length; index += 1) {
    const proof = objectShape(root.proofs[index], `contract.proofs[${index}]`, ['id', 'class', 'source']);
    const identifier = safeString(proof.id, `contract.proofs[${index}].id`, BUILD_PATTERN);
    if (identifiers.has(identifier)) {
      throw new ReliabilityError(`contract repeats proof: ${identifier}`);
    }
    identifiers.add(identifier);
    if (!PROOF_CLASSES.has(proof.class)) {
      throw new ReliabilityError(`contract proof ${identifier} has unknown class`);
    }
    const {source} = proof;
    if (!isPlainObject(source)) {
      throw new ReliabilityError(`contract proof ${identifier} source must be an object`);
    }
    const {kind} = source;
    let sourceAuthority;
    if (kind === 'deterministic-receipt' || kind === 'distribution-receipt') {
      objectShape(source, `contract proof ${identifier}.source`, ['kind', 'proof']);
      const sourceProof = safeString(source.proof, `contract proof ${identifier}.source.proof`, BUILD_PATTERN);
      const allowedProofs = kind === 'deterministic-receipt' ? DETERMINISTIC_PROOFS : DISTRIBUTION_PROOFS;
      if (!allowedProofs.includes(sourceProof)) {
        throw new ReliabilityError(`contract proof ${identifier} references unknown ${kind} proof: ${sourceProof}`);
      }
      const expectedClass = kind === 'deterministic-receipt' ? 'deterministic-automated' : 'signed-build';
      if (proof.class !== expectedClass) {
        throw new ReliabilityError(
          `contract proof ${identifier} has class ${formatRepr(proof.class)}; ${kind} requires ${formatRepr(expectedClass)}`,
        );
      }
      sourceAuthority = JSON.stringify([kind, sourceProof]);
    } else if (kind === 'qualification-receipt') {
      objectShape(source, `contract proof ${identifier}.source`, ['kind', 'scope', 'proof']);
      const scope = safeString(source.scope, `contract proof ${identifier}.source.scope`, BUILD_PATTERN);
      const descriptor = Object.prototype.hasOwnProperty.call(QUALIFICATION_RECEIPTS, scope)
        ? QUALIFICATION_RECEIPTS[scope]
        : null;
      if (!descriptor) {
        throw new ReliabilityError(
          `contract proof ${identifier} references unknown qualification scope: ${scope}`,
        );
      }
      const sourceProof = safeString(source.proof, `contract proof ${identifier}.source.proof`, BUILD_PATTERN);
      if (!descriptor.proofs.includes(sourceProof)) {
        throw new ReliabilityError(`contract proof ${identifier} references unknown ${scope} proof: ${sourceProof}`);
      }
      if (proof.class !== descriptor.class) {
        throw new ReliabilityError(
          `contract proof ${identifier} has class ${formatRepr(proof.class)}; ${scope} requires ${formatRepr(descriptor.class)}`,
        );
      }
      sourceAuthority = JSON.stringify([kind, scope, sourceProof]);
    } else if (kind === 'field-fixture') {
      objectShape(source, `contract proof ${identifier}.source`, ['kind', 'fixture'], ['macOSMajor']);
      if (!FIXTURES.has(source.fixture)) {
        throw new ReliabilityError(`contract proof ${identifier} has unknown fixture`);
      }
      const hasMajor = Object.prototype.hasOwnProperty.call(source, 'macOSMajor');
      if (hasMajor) {
        integer(source.macOSMajor, `contract proof ${identifier}.source.macOSMajor`, 1);
      }
      const expectedClass = source.fixture === 'mixed-language' ? 'user-field' : 'real-hardware';
      if (proof.class !== expectedClass) {
        throw new ReliabilityError(
          `contract proof ${identifier} has class ${formatRepr(proof.class)}; `
          + `field fixture ${source.fixture} requires ${formatRepr(expectedClass)}`,
        );
      }
      sourceAuthority = JSON.stringify([kind, source.fixture, hasMajor ? source.macOSMajor : null]);
    } else {
      throw new ReliabilityError(`contract proof ${identifier} has unknown source kind`);
    }
    if (sourceAuthorities.has(sourceAuthority)) {
      throw new ReliabilityError(`contract reuses one evidence authority for proof ${identifier}`);
    }
    sourceAuthorities.add(sourceAuthority);
    proofs.push(proof);
  }
  const expectedIdentifiers = new Set(CONTRACT_PROOF_IDS);
  const missing = [...expectedIdentifiers].filter(id => !identifiers.has(id)).sort(compareCodePoints);
  const extra = [...identifiers].filter(id => !expectedIdentifiers.has(id)).sort(compareCodePoints);
  if (missing.length > 0 || extra.length > 0) {
    const details = [];
    if (missing.length > 0) {
      details.push(`missing ${missing.join(', ')}`);
    }
    if (extra.length > 0) {
      details.push(`unknown ${extra.join(', ')}`);
    }
    throw new ReliabilityError(`contract proof inventory is invalid: ${details.join('; ')}`);
  }
  return proofs;
}

export function validateSupportReport(value, pathLabel) {
  const report = objectShape(
    value,
    pathLabel,
    ['formatVersion', 'generatedAt', 'meetingCount', 'selectedMeeting'],
  );
  const formatVersion = integer(report.formatVersion, `${pathLabel}.formatVersion`);
  if (formatVersion !== 2 && formatVersion !== 3) {
    throw new ReliabilityError(`${pathLabel}.formatVersion must be 2 or 3`);
  }
  timestamp(report.generatedAt, `${pathLabel}.generatedAt`);
  integer(report.meetingCount, `${pathLabel}.meetingCount`);
  const meeting = objectShape(
    report.selectedMeeting,
    `${pathLabel}.selectedMeeting`,
    ['lifecycleState', 'transcriptRevision', 'audioAssetCount', 'segmentCount', 'processingJobCount'],
  );
  safeString(meeting.lifecycleState, `${pathLabel}.selectedMeeting.lifecycleState`, BUILD_PATTERN);
  for (const key of ['transcriptRevision', 'audioAssetCount', 'segmentCount', 'processingJobCount']) {
    integer(meeting[key], `${pathLabel}.selectedMeeting.${key}`);
  }
}

export function validateSupportReports(value, pathLabel) {
  const reports = objectShape(value, pathLabel, ['beforeRefine', 'afterRefine']);
  validateSupportReport(reports.beforeRefine, `${pathLabel}.beforeRefine`);
  if (reports.afterRefine !== null) {
    validateSupportReport(reports.afterRefine, `${pathLabel}.afterRefine`);
  }
  return reports;
}

export function validateFieldManifest(document, label) {
  const root = objectShape(document, label, [
    'protocolVersion',
    'collectedAt',
    'fixture',
    'meetingReference',
    'outcome',
    'evidence',
    'elapsedSeconds',
    'app',
    'macOS',
    'supportReports',
  ]);
  if (integer(root.protocolVersion, `${label}.protocolVersion`) !== 2) {
    throw new ReliabilityError(`${label}.protocolVersion must be 2`);
  }
  timestamp(root.collectedAt, `${label}.collectedAt`);
  if (!FIXTURES.has(root.fixture)) {
    throw new ReliabilityError(`${label}.fixture is unknown`);
  }
  safeString(root.meetingReference, `${label}.meetingReference`, REFERENCE_PATTERN);
  if (!FIELD_OUTCOME_VALUES.has(root.outcome)) {
    throw new ReliabilityError(`${label}.outcome is invalid`);
  }
  if (root.elapsedSeconds !== null) {
    number(root.elapsedSeconds, `${label}.elapsedSeconds`, 0, 86_400);
  }
  const app = objectShape(root.app, `${label}.app`, ['version', 'build']);
  safeString(app.version, `${label}.app.version`, VERSION_PATTERN);
  safeString(app.build, `${label}.app.build`, BUILD_PATTERN);
  const operatingSystem = objectShape(root.macOS, `${label}.macOS`, ['productVersion', 'buildVersion']);
  const productVersion = safeString(operatingSystem.productVersion, `${label}.macOS.productVersion`, VERSION_PATTERN);
  safeString(operatingSystem.buildVersion, `${label}.macOS.buildVersion`, BUILD_PATTERN);
  const majorToken = productVersion.split('.')[0];
  if (!/^\d+$/.test(majorToken)) {
    throw new ReliabilityError(`${label}.macOS.productVersion must begin with a major version`);
  }
  const osMajor = Number(majorToken);
  if (osMajor < MINIMUM_MACOS_MAJOR) {
    throw new ReliabilityError(`${label}.macOS must be Tahoe or newer`);
  }
  if (!Array.isArray(root.evidence) || root.evidence.length === 0) {
    throw new ReliabilityError(`${label}.evidence must be a non-empty array`);
  }
  const evidenceById = {};
  for (let index = 0; index < root.evidence.length; index += 1) {
    const evidence = objectShape(root.evidence[index], `${label}.evidence[${index}]`, ['id', 'subsystem', 'state']);
    const identifier = safeString(evidence.id, `${label}.evidence[${index}].id`, BUILD_PATTERN);
    const subsystem = safeString(evidence.subsystem, `${label}.evidence[${index}].subsystem`, BUILD_PATTERN);
    if (Object.prototype.hasOwnProperty.call(evidenceById, identifier)) {
      throw new ReliabilityError(`${label} repeats evidence: ${identifier}`);
    }
    if (EVIDENCE_SUBSYSTEMS[identifier] !== subsystem) {
      throw new ReliabilityError(`${label}.evidence[${index}] has an invalid subsystem for ${identifier}`);
    }
    if (!STATE_VALUES.has(evidence.state)) {
      throw new ReliabilityError(`${label}.evidence[${index}].state is invalid`);
    }
    evidenceById[identifier] = evidence.state;
  }
  const expectedEvidence = new Set(FIXTURE_EVIDENCE[root.fixture]);
  const actualIds = Object.keys(evidenceById);
  const missing = [...expectedEvidence]
    .filter(id => !Object.prototype.hasOwnProperty.call(evidenceById, id))
    .sort(compareCodePoints);
  const extra = actualIds.filter(id => !expectedEvidence.has(id)).sort(compareCodePoints);
  if (missing.length > 0 || extra.length > 0) {
    const details = [];
    if (missing.length > 0) {
      details.push(`missing ${missing.join(', ')}`);
    }
    if (extra.length > 0) {
      details.push(`unknown ${extra.join(', ')}`);
    }
    throw new ReliabilityError(`${label}.evidence is invalid: ${details.join('; ')}`);
  }

  const states = Object.values(evidenceById);
  let calculatedOutcome = 'incomplete';
  if (states.includes('fail')) {
    calculatedOutcome = 'fail';
  } else if (states.every(state => state === 'pass')) {
    calculatedOutcome = 'pass';
  }
  if (root.outcome !== calculatedOutcome) {
    throw new ReliabilityError(`${label}.outcome does not match its evidence states`);
  }

  const reports = validateSupportReports(root.supportReports, `${label}.supportReports`);
  if (root.fixture === 'mixed-language' && reports.afterRefine === null) {
    throw new ReliabilityError(`${label}.supportReports.afterRefine is required for mixed-language`);
  }
  return {
    fixture: root.fixture,
    outcome: root.outcome === 'incomplete' ? 'not-observed' : root.outcome,
    version: app.version,
    build: app.build,
    osMajor,
    osVersion: productVersion,
    collectedAt: root.collectedAt,
  };
}

export function releaseMatches(actual, expected, label, includeCommit = false) {
  const keys = includeCommit ? ['version', 'build', 'commit'] : ['version', 'build'];
  for (const key of keys) {
    if (actual[key] !== expected[key]) {
      throw new ReliabilityError(
        `${label} ${key} ${formatRepr(actual[key])} does not match requested release ${formatRepr(expected[key])}`,
      );
    }
  }
}

export function markdown(scorecard) {
  const {artifact} = scorecard;
  const artifactLabel = artifact ? artifact.sha256.slice(0, 12) : 'not provided';
  const lines = [
    '# Portavoz release reliability',
    '',
    `Release \`${scorecard.release.version}\` (build \`${scorecard.release.build}\`, `
      + `commit \`${scorecard.release.commit.slice(0, 12)}\`): **${scorecard.outcome.toUpperCase()}**`,
    `Artifact SHA-256: \`${artifactLabel}\``,
    '',
    '| Proof class | Gate | State | Evidence |',
    '|---|---|---:|---|',
  ];
  for (const proof of scorecard.proofs) {
    lines.push(`| ${proof.class} | \`${proof.id}\` | **${proof.state}** | ${proof.evidence} |`);
  }
  lines.push(
    '',
    'Missing, failed, and not-observed evidence are release-blocking. The scorecard contains no meeting content.',
    '',
  );
  return lines.join('\n');
}

export function evaluate(options, {stdout = process.stdout} = {}) {
  const expectedRelease = {
    version: safeString(options.version, 'release.version', VERSION_PATTERN),
    build: safeString(options.build, 'release.build', BUILD_PATTERN),
    commit: safeString(options.commit, 'release.commit', COMMIT_PATTERN),
  };
  const contract = validateContract(loadJson(options.contract, 'reliability contract'));

  let deterministicProofs = {};
  if (options.deterministicReceipt && isRegularFile(expandHome(options.deterministicReceipt))) {
    const [, release, proofs] = validateDeterministicReceipt(
      loadJson(options.deterministicReceipt, 'deterministic receipt'),
    );
    releaseMatches(release, expectedRelease, 'deterministic receipt', true);
    deterministicProofs = proofs;
  }

  let distributionProofs = {};
  let distributionDigest = null;
  if (options.distributionReceipt && isRegularFile(expandHome(options.distributionReceipt))) {
    const [receipt, release, proofs] = validateDistributionReceipt(
      loadJson(options.distributionReceipt, 'distribution receipt'),
    );
    releaseMatches(release, expectedRelease, 'distribution receipt', true);
    distributionProofs = proofs;
    distributionDigest = receipt.artifact.sha256;
  }

  const qualificationProofs = {};
  const qualificationSources = {};
  for (let index = 0; index < options.qualificationReceipt.length; index += 1) {
    const expanded = expandHome(options.qualificationReceipt[index]);
    if (!isRegularFile(expanded)) {
      continue;
    }
    const label = `qualification receipt ${index + 1}`;
    if (isSymlink(expanded)) {
      throw new ReliabilityError(`${label} must not be a symbolic link`);
    }
    const [receipt, release, scope, proofs] = validateQualificationReceipt(loadJson(expanded, label), label);
    validateQualificationAuthority(expanded, receipt, scope, label);
    releaseMatches(release, expectedRelease, label, true);
    if (Object.prototype.hasOwnProperty.call(qualificationProofs, scope)) {
      throw new ReliabilityError(`qualification receipts repeat scope: ${scope}`);
    }
    qualificationProofs[scope] = proofs;
    qualificationSources[scope] = label;
  }

  const fieldManifests = [];
  const seen = new Set();
  for (let index = 0; index < options.fieldEvidence.length; index += 1) {
    const expanded = expandHome(options.fieldEvidence[index]);
    const manifestPath = isDirectory(expanded) ? join(expanded, 'manifest.json') : expanded;
    const field = validateFieldManifest(loadJson(manifestPath, `field evidence ${index + 1}`), `field evidence ${index + 1}`);
    releaseMatches(field, expectedRelease, `field evidence ${index + 1}`);
    const key = JSON.stringify([field.fixture, field.osMajor]);
    if (seen.has(key)) {
      throw new ReliabilityError(
        `field evidence repeats fixture/platform: ${field.fixture} on macOS ${field.osMajor}`,
      );
    }
    seen.add(key);
    fieldManifests.push(field);
  }

  const rows = [];
  for (const proof of contract) {
    const {source} = proof;
    let state = 'missing';
    let evidence = 'not provided';
    if (source.kind === 'deterministic-receipt') {
      state = Object.prototype.hasOwnProperty.call(deterministicProofs, source.proof)
        ? deterministicProofs[source.proof]
        : 'missing';
      if (state !== 'missing') {
        evidence = 'deterministic receipt';
      }
    } else if (source.kind === 'qualification-receipt') {
      const scopeProofs = Object.prototype.hasOwnProperty.call(qualificationProofs, source.scope)
        ? qualificationProofs[source.scope]
        : {};
      state = Object.prototype.hasOwnProperty.call(scopeProofs, source.proof)
        ? scopeProofs[source.proof]
        : 'missing';
      if (state !== 'missing') {
        evidence = qualificationSources[source.scope];
      }
    } else if (source.kind === 'distribution-receipt') {
      state = Object.prototype.hasOwnProperty.call(distributionProofs, source.proof)
        ? distributionProofs[source.proof]
        : 'missing';
      if (state !== 'missing' && distributionDigest) {
        evidence = `DMG ${distributionDigest.slice(0, 12)}`;
      }
    } else {
      const candidates = fieldManifests.filter(
        field => field.fixture === source.fixture
          && (!Object.prototype.hasOwnProperty.call(source, 'macOSMajor') || field.osMajor === source.macOSMajor),
      );
      if (candidates.length > 1) {
        throw new ReliabilityError(`multiple field packages satisfy proof ${proof.id}`);
      }
      if (candidates.length === 1) {
        const candidate = candidates[0];
        state = candidate.outcome;
        evidence = `${candidate.fixture} · macOS ${candidate.osVersion} · ${candidate.collectedAt}`;
      }
    }
    rows.push({
      id: proof.id,
      class: proof.class,
      state,
      evidence,
    });
  }

  const outcome = rows.every(row => row.state === 'pass') ? 'pass' : 'blocked';
  const scorecard = {
    schemaVersion: SCORECARD_SCHEMA_VERSION,
    generatedAt: utcNow(),
    release: expectedRelease,
    artifact: distributionDigest ? {sha256: distributionDigest} : null,
    outcome,
    proofs: rows,
  };
  const output = expandHome(options.output);
  writeJson(join(output, 'readiness.json'), scorecard);
  writeText(join(output, 'readiness.md'), markdown(scorecard));
  stdout.write(`${outcome.toUpperCase()} -> ${join(output, 'readiness.md')}\n`);
  return outcome === 'pass' ? 0 : 1;
}

export function recordDeterministic(options, {stdout = process.stdout} = {}) {
  const release = {
    version: safeString(options.version, 'release.version', VERSION_PATTERN),
    build: safeString(options.build, 'release.build', BUILD_PATTERN),
    commit: safeString(options.commit, 'release.commit', COMMIT_PATTERN),
  };
  const receipt = {
    schemaVersion: RECEIPT_SCHEMA_VERSION,
    kind: 'deterministic',
    collectedAt: utcNow(),
    release,
    proofs: DETERMINISTIC_PROOFS.map(identifier => ({id: identifier, state: 'pass'})),
  };
  writeJson(options.output, receipt);
  stdout.write(`OK -> ${options.output}\n`);
  return 0;
}

export function recordDistribution(options, {stdout = process.stdout} = {}) {
  const release = {
    version: safeString(options.version, 'release.version', VERSION_PATTERN),
    build: safeString(options.build, 'release.build', BUILD_PATTERN),
    commit: safeString(options.commit, 'release.commit', COMMIT_PATTERN),
  };
  const digest = safeString(options.sha256, 'artifact.sha256', DIGEST_PATTERN);
  const receipt = {
    schemaVersion: RECEIPT_SCHEMA_VERSION,
    kind: 'distribution',
    collectedAt: utcNow(),
    release,
    artifact: {sha256: digest},
    proofs: [{id: 'distribution', state: 'pass'}],
  };
  writeJson(options.output, receipt);
  stdout.write(`OK -> ${options.output}\n`);
  return 0;
}

function parseArguments(argv) {
  if (!Array.isArray(argv) || argv.length === 0) {
    throw new ReliabilityError('command is required: record-deterministic, record-distribution, or evaluate');
  }
  const command = argv[0];
  const rest = argv.slice(1);
  if (command === 'record-deterministic') {
    const options = {command, version: null, build: null, commit: null, output: null};
    const flags = {'--version': 'version', '--build': 'build', '--commit': 'commit', '--output': 'output'};
    parseFlagLoop(rest, flags, new Set(), options);
    requireFields(options, ['version', 'build', 'commit', 'output']);
    return options;
  }
  if (command === 'record-distribution') {
    const options = {command, version: null, build: null, commit: null, sha256: null, output: null};
    const flags = {
      '--version': 'version',
      '--build': 'build',
      '--commit': 'commit',
      '--sha256': 'sha256',
      '--output': 'output',
    };
    parseFlagLoop(rest, flags, new Set(), options);
    requireFields(options, ['version', 'build', 'commit', 'sha256', 'output']);
    return options;
  }
  if (command === 'evaluate') {
    const options = {
      command,
      version: null,
      build: null,
      commit: null,
      contract: DEFAULT_CONTRACT,
      deterministicReceipt: null,
      distributionReceipt: null,
      qualificationReceipt: [],
      fieldEvidence: [],
      output: null,
    };
    const flags = {
      '--version': 'version',
      '--build': 'build',
      '--commit': 'commit',
      '--contract': 'contract',
      '--deterministic-receipt': 'deterministicReceipt',
      '--distribution-receipt': 'distributionReceipt',
      '--qualification-receipt': 'qualificationReceipt',
      '--field-evidence': 'fieldEvidence',
      '--output': 'output',
    };
    parseFlagLoop(rest, flags, new Set(['qualificationReceipt', 'fieldEvidence']), options);
    requireFields(options, ['version', 'build', 'commit', 'output']);
    return options;
  }
  throw new ReliabilityError(`unknown command: ${command}`);
}

function parseFlagLoop(argv, flags, multiFields, target) {
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!Object.prototype.hasOwnProperty.call(flags, token)) {
      throw new ReliabilityError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= argv.length) {
      throw new ReliabilityError(`option ${token} requires a value`);
    }
    const field = flags[token];
    const value = argv[index + 1];
    if (multiFields.has(field)) {
      target[field].push(value);
    } else {
      target[field] = value;
    }
    index += 1;
  }
}

function requireFields(options, fields) {
  for (const field of fields) {
    if (options[field] === null) {
      throw new ReliabilityError(`missing required option: --${field}`);
    }
  }
}

export function execute(argv = process.argv.slice(2), io = {}) {
  const options = parseArguments(argv);
  if (options.command === 'record-deterministic') {
    return recordDeterministic(options, io);
  }
  if (options.command === 'record-distribution') {
    return recordDistribution(options, io);
  }
  return evaluate(options, io);
}

export function evaluateNamespace(argv, io = {}) {
  const options = parseArguments(argv);
  if (options.command !== 'evaluate') {
    throw new ReliabilityError('evaluateNamespace requires the evaluate command');
  }
  return evaluate(options, io);
}

export function mainFromArgs(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr} = {}) {
  try {
    return execute(argv, {stdout});
  } catch (error) {
    if (error instanceof ReliabilityError || (error && typeof error.code === 'string')) {
      stderr.write(`error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

export function main(argv = process.argv.slice(2), io = {}) {
  return mainFromArgs(argv, io);
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
