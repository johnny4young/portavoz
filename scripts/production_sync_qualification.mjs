#!/usr/bin/env node
// Own the staged, two-Mac production CloudKit qualification protocol.

import {execFileSync, spawnSync} from 'node:child_process';
import {createHash, randomBytes, randomUUID} from 'node:crypto';
import {
  chmodSync,
  closeSync,
  constants,
  existsSync,
  fchmodSync,
  fsyncSync,
  lstatSync,
  mkdirSync,
  openSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeSync,
} from 'node:fs';
import {homedir, tmpdir} from 'node:os';
import {basename, dirname, extname, isAbsolute, join, relative, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {resolvePathNonStrict} from './private_research_baseline.mjs';
import * as releaseReliability from './release_reliability.mjs';
import {canonicalJson as encodeCanonicalJson, compareCodePoints} from './strict_json.mjs';
import {parseXml} from './verify_release_appcast.mjs';

export {releaseReliability};

export const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(ROOT, 'docs', 'evidence', 'production-sync-qualification.json');
export const CONTRACT_SCHEMA_VERSION = 1;
export const MANIFEST_SCHEMA_VERSION = 1;
export const STAGE_RECEIPT_SCHEMA_VERSION = 1;
export const AUTHORITY_SCHEMA_VERSION = 1;
export const MANIFEST_NAME = 'run.json';
export const CONTRACT_RESOURCE_NAME = 'production-sync-qualification.json';
export const FROZEN_CONTRACT_SHA256 = '2f6fb818d79dde06f8334203a807e0f8e34d2eae926d22facbd2b7cc2a2d967b';
export const QUALIFICATION_BUNDLE_ID = 'app.portavoz.mac';
export const QUALIFICATION_DISPLAY_NAME = 'Portavoz Sync Qualification';
export const DIGEST_PATTERN = /^[0-9a-f]{64}$/;
export const MINIMUM_MACOS_MAJOR = 26;
export const OS_BUILD_PATTERN = /^[0-9]{2}[A-Z][0-9A-Za-z]{1,15}$/;
export const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
export const ROLE_PATTERN = /^[ab]$/;
export const STAGE_PATTERN = /^[a-z][a-z0-9-]{0,63}$/;
const UTC_ISO_Z = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?Z$/;

export const EXTERNAL_ACTIONS = new Set([
  'none',
  'disable-network',
  'restore-network',
  'sign-out-original-account',
  'sign-in-original-account',
  'switch-to-secondary-account',
  'restore-original-account',
]);

export const FORBIDDEN_CONTENT_KEYS = new Set([
  'accountFingerprint',
  'audio',
  'content',
  'meetingTitle',
  'note',
  'path',
  'platformUUID',
  'prompt',
  'question',
  'recordName',
  'serialNumber',
  'text',
  'transcript',
  'url',
]);

export const EXPECTED_CORPUS_STATE = Object.freeze({
  'a.prepare-existing': 'seed',
  'a.enable': 'seed',
  'b.enable': 'absent',
  'a.include-existing': 'seed',
  'b.receive-existing': 'seed',
  'a.edit-a': 'editA',
  'b.receive-a-edit': 'editA',
  'b.edit-b': 'editB',
  'a.receive-b-edit': 'editB',
  'a.offline-prepare': 'retry',
  'a.offline-attempt': 'retry',
  'a.retry-relaunch': 'retry',
  'b.receive-retry': 'retry',
  'a.push-source': 'push',
  'b.await-push': 'push',
  'b.delete-tombstone': 'deleted',
  'a.receive-tombstone': 'deleted',
  'a.observe-signout': 'deleted',
  'a.resume-signin': 'deleted',
  'a.observe-account-switch': 'deleted',
  'a.enable-switched-account': 'deleted',
  'a.observe-account-restore': 'deleted',
  'a.enable-restored-account': 'deleted',
  'a.pause': 'deleted',
  'a.remove-device': 'deleted',
  'b.pause': 'deleted',
  'b.remove-device': 'deleted',
});

export class ProductionSyncQualificationError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ProductionSyncQualificationError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function isSymlink(filePath) {
  try {
    return lstatSync(filePath).isSymbolicLink();
  } catch {
    return false;
  }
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

function isStrictDescendant(candidate, root) {
  const rel = relative(root, candidate);
  return rel !== '' && !rel.startsWith('..') && !isAbsolute(rel);
}

function isSameOrDescendant(candidate, root) {
  return candidate === root || isStrictDescendant(candidate, root);
}

function arrayEquals(left, right) {
  return Array.isArray(left)
    && Array.isArray(right)
    && left.length === right.length
    && left.every((item, index) => item === right[index]);
}

export function canonicalJson(document) {
  return Buffer.from(encodeCanonicalJson(document, 0), 'utf8');
}

export function sha256Bytes(data) {
  return createHash('sha256').update(data).digest('hex');
}

export function sha256File(filePath) {
  return createHash('sha256').update(readFileSync(filePath)).digest('hex');
}

export function utcNow() {
  return new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
}

export function exactObject(value, label, keys, optional = []) {
  if (!isPlainObject(value)) {
    throw new ProductionSyncQualificationError(`${label} must be an object`);
  }
  const expected = new Set(keys);
  const allowed = new Set([...expected, ...optional]);
  const actualKeys = Object.keys(value);
  const missing = [...expected]
    .filter(key => !Object.prototype.hasOwnProperty.call(value, key))
    .sort(compareCodePoints);
  const extra = actualKeys.filter(key => !allowed.has(key)).sort(compareCodePoints);
  if (missing.length > 0 || extra.length > 0) {
    throw new ProductionSyncQualificationError(
      `${label} has an invalid shape (missing=${JSON.stringify(missing)}, extra=${JSON.stringify(extra)})`,
    );
  }
  return value;
}

export function exactString(value, label, pattern = null) {
  if (typeof value !== 'string' || value.length === 0) {
    throw new ProductionSyncQualificationError(`${label} must be a nonempty string`);
  }
  if (pattern !== null && !pattern.test(value)) {
    throw new ProductionSyncQualificationError(`${label} has an invalid format`);
  }
  return value;
}

export function exactInteger(value, label, {minimum = 0} = {}) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < minimum) {
    throw new ProductionSyncQualificationError(`${label} must be an integer >= ${minimum}`);
  }
  return value;
}

export function exactBoolean(value, label) {
  if (typeof value !== 'boolean') {
    throw new ProductionSyncQualificationError(`${label} must be a boolean`);
  }
  return value;
}

export function validateTimestamp(value, label) {
  const text = exactString(value, label);
  if (!text.endsWith('Z')) {
    throw new ProductionSyncQualificationError(`${label} must be UTC`);
  }
  const match = UTC_ISO_Z.exec(text);
  if (!match) {
    throw new ProductionSyncQualificationError(`${label} is invalid`);
  }
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6]);
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) {
    throw new ProductionSyncQualificationError(`${label} is invalid`);
  }
  const probe = new Date(Date.UTC(year, month - 1, day, hour, minute, second));
  if (
    probe.getUTCFullYear() !== year
    || probe.getUTCMonth() !== month - 1
    || probe.getUTCDate() !== day
  ) {
    throw new ProductionSyncQualificationError(`${label} is invalid`);
  }
  return text;
}

export function loadJson(filePath, label, {maximumBytes = 1024 * 1024} = {}) {
  if (isSymlink(filePath) || !isRegularFile(filePath)) {
    throw new ProductionSyncQualificationError(`${label} must be a regular file`);
  }
  const size = statSync(filePath).size;
  if (size <= 0 || size > maximumBytes) {
    throw new ProductionSyncQualificationError(`${label} has an invalid size`);
  }
  try {
    const text = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(filePath));
    return JSON.parse(text);
  } catch {
    throw new ProductionSyncQualificationError(`${label} is not valid JSON`);
  }
}

export function requireOwnerOnly(filePath, label) {
  if (isSymlink(filePath) || !isRegularFile(filePath)) {
    throw new ProductionSyncQualificationError(`${label} must be a regular file`);
  }
  const mode = statSync(filePath).mode & 0o777;
  if (mode !== 0o600) {
    throw new ProductionSyncQualificationError(`${label} must have mode 0600`);
  }
}

export function requireOwnerDirectory(dirPath, label) {
  if (isSymlink(dirPath) || !isDirectory(dirPath)) {
    throw new ProductionSyncQualificationError(`${label} must be a directory`);
  }
  const mode = statSync(dirPath).mode & 0o777;
  if (mode !== 0o700) {
    throw new ProductionSyncQualificationError(`${label} must have mode 0700`);
  }
}

export function requireStageWorkspaceLocation(inputPath) {
  const resolved = resolvePathNonStrict(inputPath);
  const allowedRoots = [resolvePathNonStrict(homedir()), resolvePathNonStrict(tmpdir())];
  if (!allowedRoots.some(root => isStrictDescendant(resolved, root))) {
    throw new ProductionSyncQualificationError(
      'production-sync stage workspace must be below home or the temporary directory',
    );
  }
}

export function prepareOwnerSubdirectory(parent, name) {
  requireOwnerDirectory(parent, 'production-sync directory parent');
  const child = join(parent, name);
  if (isSymlink(child)) {
    throw new ProductionSyncQualificationError(`production-sync directory ${child} must not be a symbolic link`);
  }
  if (existsSync(child)) {
    requireOwnerDirectory(child, `production-sync directory ${child}`);
  } else {
    mkdirSync(child, {mode: 0o700});
    chmodSync(child, 0o700);
    requireOwnerDirectory(child, `production-sync directory ${child}`);
  }
  return child;
}

export function prepareStageDirectories(workspace, role) {
  const roles = prepareOwnerSubdirectory(workspace, 'roles');
  prepareOwnerSubdirectory(roles, role);
  const receipts = prepareOwnerSubdirectory(workspace, 'receipts');
  for (const receiptRole of ['a', 'b']) {
    prepareOwnerSubdirectory(receipts, receiptRole);
  }
  prepareOwnerSubdirectory(workspace, 'live');
  const appShell = prepareOwnerSubdirectory(workspace, 'app-shell');
  return prepareOwnerSubdirectory(appShell, role);
}

export function atomicWriteJson(filePath, document) {
  const parent = dirname(filePath);
  mkdirSync(parent, {mode: 0o700, recursive: true});
  const data = Buffer.from(`${encodeCanonicalJson(document, 2)}\n`, 'utf8');
  const token = randomBytes(6).toString('hex');
  const temporary = join(parent, `.${basename(filePath)}.${process.pid}.${token}.tmp`);
  let fd = null;
  try {
    fd = openSync(temporary, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    fchmodSync(fd, 0o600);
    let offset = 0;
    while (offset < data.length) {
      offset += writeSync(fd, data, offset, data.length - offset);
    }
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    renameSync(temporary, filePath);
    chmodSync(filePath, 0o600);
  } catch (error) {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore close failure during cleanup.
      }
    }
    try {
      unlinkSync(temporary);
    } catch {
      // Ignore missing temporary file.
    }
    throw error;
  }
}

export function releaseIdentity(value, label = 'release') {
  const root = exactObject(value, label, ['version', 'build', 'commit']);
  try {
    return {
      version: releaseReliability.safeString(root.version, `${label}.version`, releaseReliability.VERSION_PATTERN),
      build: releaseReliability.safeString(root.build, `${label}.build`, releaseReliability.BUILD_PATTERN),
      commit: releaseReliability.safeString(root.commit, `${label}.commit`, releaseReliability.COMMIT_PATTERN),
    };
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new ProductionSyncQualificationError(error.message);
    }
    throw error;
  }
}

function releaseEquals(left, right) {
  return left.version === right.version && left.build === right.build && left.commit === right.commit;
}

export function validateContract(document) {
  const root = exactObject(document, 'production-sync contract', [
    'schemaVersion',
    'kind',
    'scope',
    'proof',
    'corpus',
    'roles',
    'stages',
    'limits',
  ]);
  if (exactInteger(root.schemaVersion, 'contract.schemaVersion', {minimum: 1}) !== 1) {
    throw new ProductionSyncQualificationError('contract.schemaVersion must be 1');
  }
  if (root.kind !== 'production-sync-qualification-contract') {
    throw new ProductionSyncQualificationError('contract.kind is invalid');
  }
  if (root.scope !== 'production-sync' || root.proof !== 'admission') {
    throw new ProductionSyncQualificationError('contract release authority is invalid');
  }
  const corpus = exactObject(root.corpus, 'contract.corpus', ['schemaVersion', 'sha256', 'languages']);
  if (exactInteger(corpus.schemaVersion, 'contract.corpus.schemaVersion', {minimum: 1}) !== 1) {
    throw new ProductionSyncQualificationError('contract corpus schema is invalid');
  }
  exactString(corpus.sha256, 'contract.corpus.sha256', DIGEST_PATTERN);
  if (!arrayEquals(corpus.languages, ['en', 'es'])) {
    throw new ProductionSyncQualificationError('contract corpus must be bilingual EN/ES');
  }
  if (!arrayEquals(root.roles, ['a', 'b'])) {
    throw new ProductionSyncQualificationError('contract roles must be a then b');
  }
  if (!Array.isArray(root.stages) || root.stages.length === 0) {
    throw new ProductionSyncQualificationError('contract.stages must be nonempty');
  }
  const stages = new Map();
  const roleSequences = {a: [], b: []};
  for (let index = 0; index < root.stages.length; index += 1) {
    const stage = exactObject(
      root.stages[index],
      `contract.stages[${index}]`,
      ['id', 'role', 'roleSequence', 'requires', 'externalAction'],
      ['requiresLiveStage'],
    );
    const stageId = exactString(stage.id, `contract.stages[${index}].id`, STAGE_PATTERN);
    const role = exactString(stage.role, `contract.stages[${index}].role`, ROLE_PATTERN);
    const sequence = exactInteger(stage.roleSequence, `contract.stages[${index}].roleSequence`, {minimum: 1});
    const key = `${role}.${stageId}`;
    if (stages.has(key)) {
      throw new ProductionSyncQualificationError(`contract repeats stage ${key}`);
    }
    if (!Array.isArray(stage.requires) || stage.requires.some(item => typeof item !== 'string')) {
      throw new ProductionSyncQualificationError(`contract stage ${key} requires is invalid`);
    }
    const action = exactString(stage.externalAction, `contract.stages[${index}].externalAction`, STAGE_PATTERN);
    if (!EXTERNAL_ACTIONS.has(action)) {
      throw new ProductionSyncQualificationError(`contract stage ${key} has unknown external action ${action}`);
    }
    stages.set(key, stage);
    roleSequences[role].push(sequence);
  }
  for (const [role, sequences] of Object.entries(roleSequences)) {
    const sorted = [...sequences].sort((left, right) => left - right);
    const expected = Array.from({length: sorted.length}, (_, index) => index + 1);
    if (!arrayEquals(sorted, expected)) {
      throw new ProductionSyncQualificationError(`contract role ${role} stages are not contiguous`);
    }
  }
  for (const [key, stage] of stages.entries()) {
    if (new Set(stage.requires).size !== stage.requires.length) {
      throw new ProductionSyncQualificationError(`contract stage ${key} repeats a requirement`);
    }
    for (const requirement of stage.requires) {
      if (!stages.has(requirement) || requirement === key) {
        throw new ProductionSyncQualificationError(`contract stage ${key} has invalid requirement ${requirement}`);
      }
    }
    if (Object.prototype.hasOwnProperty.call(stage, 'requiresLiveStage') && stage.requiresLiveStage !== null) {
      if (typeof stage.requiresLiveStage !== 'string' || !stages.has(stage.requiresLiveStage)) {
        throw new ProductionSyncQualificationError(`contract stage ${key} has invalid live-stage requirement`);
      }
    }
  }
  const liveRequirements = {};
  for (const [key, stage] of stages.entries()) {
    if (Object.prototype.hasOwnProperty.call(stage, 'requiresLiveStage')) {
      liveRequirements[key] = stage.requiresLiveStage;
    }
  }
  const liveKeys = Object.keys(liveRequirements);
  if (liveKeys.length !== 1 || liveRequirements['a.push-source'] !== 'b.await-push') {
    throw new ProductionSyncQualificationError('contract must freeze the silent-push live-stage boundary');
  }
  const unresolved = new Map([...stages.entries()].map(([key, stage]) => [key, new Set(stage.requires)]));
  const resolved = new Set();
  while (unresolved.size > 0) {
    const ready = [...unresolved.entries()]
      .filter(([, requirements]) => [...requirements].every(item => resolved.has(item)))
      .map(([key]) => key)
      .sort(compareCodePoints);
    if (ready.length === 0) {
      throw new ProductionSyncQualificationError('contract stage graph is cyclic');
    }
    for (const key of ready) {
      resolved.add(key);
      unresolved.delete(key);
    }
  }
  const limits = exactObject(root.limits, 'contract.limits', [
    'maximumReceiptBytes',
    'maximumPushWakes',
    'defaultStageTimeoutSeconds',
    'pushStageTimeoutSeconds',
  ]);
  for (const key of Object.keys(limits)) {
    exactInteger(limits[key], `contract.limits.${key}`, {minimum: 1});
  }
  if (limits.maximumReceiptBytes > 1024 * 1024) {
    throw new ProductionSyncQualificationError('contract receipt ceiling is too large');
  }
  if (limits.pushStageTimeoutSeconds < limits.defaultStageTimeoutSeconds) {
    throw new ProductionSyncQualificationError('contract push timeout is too small');
  }
  return root;
}

export function loadContract(contractPath = DEFAULT_CONTRACT) {
  let data;
  let document;
  if (isSymlink(contractPath) || !isRegularFile(contractPath)) {
    throw new ProductionSyncQualificationError('production-sync contract must be a regular file');
  }
  try {
    data = readFileSync(contractPath);
  } catch {
    throw new ProductionSyncQualificationError('production-sync contract is not valid JSON');
  }
  if (data.length === 0 || data.length > 1024 * 1024) {
    throw new ProductionSyncQualificationError('production-sync contract has an invalid size');
  }
  try {
    document = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(data));
  } catch {
    throw new ProductionSyncQualificationError('production-sync contract is not valid JSON');
  }
  const digest = sha256Bytes(data);
  if (digest !== FROZEN_CONTRACT_SHA256) {
    throw new ProductionSyncQualificationError('production-sync contract digest is not the frozen contract');
  }
  return [validateContract(document), digest];
}

export function stageCatalog(contract) {
  const catalog = {};
  for (const stage of contract.stages) {
    catalog[`${stage.role}.${stage.id}`] = stage;
  }
  return catalog;
}

export function validateManifest(document) {
  const root = exactObject(document, 'production-sync manifest', [
    'schemaVersion',
    'kind',
    'runID',
    'createdAt',
    'release',
    'contractSHA256',
    'executableSHA256',
    'codeResourcesSHA256',
    'provisioningProfileSHA256',
    'runNonce',
    'corpus',
  ]);
  if (exactInteger(root.schemaVersion, 'manifest.schemaVersion', {minimum: 1}) !== 1) {
    throw new ProductionSyncQualificationError('manifest.schemaVersion must be 1');
  }
  if (root.kind !== 'production-sync-qualification-run') {
    throw new ProductionSyncQualificationError('manifest.kind is invalid');
  }
  exactString(root.runID, 'manifest.runID', UUID_PATTERN);
  validateTimestamp(root.createdAt, 'manifest.createdAt');
  root.release = releaseIdentity(root.release, 'manifest.release');
  exactString(root.contractSHA256, 'manifest.contractSHA256', DIGEST_PATTERN);
  exactString(root.executableSHA256, 'manifest.executableSHA256', DIGEST_PATTERN);
  exactString(root.codeResourcesSHA256, 'manifest.codeResourcesSHA256', DIGEST_PATTERN);
  exactString(root.provisioningProfileSHA256, 'manifest.provisioningProfileSHA256', DIGEST_PATTERN);
  exactString(root.runNonce, 'manifest.runNonce', DIGEST_PATTERN);
  const corpus = exactObject(root.corpus, 'manifest.corpus', ['sha256', 'meetingID', 'speakerIDs', 'segmentIDs']);
  exactString(corpus.sha256, 'manifest.corpus.sha256', DIGEST_PATTERN);
  exactString(corpus.meetingID, 'manifest.corpus.meetingID', UUID_PATTERN);
  if (!Array.isArray(corpus.speakerIDs) || corpus.speakerIDs.length !== 2) {
    throw new ProductionSyncQualificationError('manifest corpus requires two speakers');
  }
  if (!Array.isArray(corpus.segmentIDs) || corpus.segmentIDs.length !== 2) {
    throw new ProductionSyncQualificationError('manifest corpus requires two segments');
  }
  const identities = [corpus.meetingID, ...corpus.speakerIDs, ...corpus.segmentIDs];
  for (let index = 0; index < identities.length; index += 1) {
    exactString(identities[index], `manifest.corpus identity ${index}`, UUID_PATTERN);
  }
  if (new Set(identities).size !== identities.length) {
    throw new ProductionSyncQualificationError('manifest corpus identities must be unique');
  }
  return root;
}

function parsePlistValue(node) {
  switch (node.localName) {
    case 'dict': {
      const result = {};
      for (let index = 0; index < node.children.length; index += 2) {
        const keyNode = node.children[index];
        const valueNode = node.children[index + 1];
        if (!keyNode || keyNode.localName !== 'key' || !valueNode) {
          throw new ProductionSyncQualificationError('qualification app Info.plist is invalid');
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
      throw new ProductionSyncQualificationError('qualification app Info.plist is invalid');
  }
}

export function readInfoPlist(infoPath) {
  let raw;
  try {
    raw = readFileSync(infoPath);
  } catch {
    throw new ProductionSyncQualificationError('qualification app Info.plist is invalid');
  }
  if (raw.subarray(0, 8).toString('ascii') === 'bplist00') {
    try {
      const converted = execFileSync('/usr/bin/plutil', ['-convert', 'json', '-o', '-', infoPath], {
        encoding: 'utf8',
        stdio: ['ignore', 'pipe', 'pipe'],
      });
      const parsed = JSON.parse(converted);
      if (!isPlainObject(parsed)) {
        throw new ProductionSyncQualificationError('qualification app Info.plist is invalid');
      }
      return parsed;
    } catch {
      throw new ProductionSyncQualificationError('qualification app Info.plist is invalid');
    }
  }
  try {
    const text = new TextDecoder('utf-8', {fatal: true}).decode(raw);
    const root = parseXml(text);
    if (root.localName !== 'plist' || root.children.length !== 1 || root.children[0].localName !== 'dict') {
      throw new ProductionSyncQualificationError('qualification app Info.plist is invalid');
    }
    return parsePlistValue(root.children[0]);
  } catch {
    throw new ProductionSyncQualificationError('qualification app Info.plist is invalid');
  }
}

export function inspectQualificationApp(appPath) {
  if (!isAbsolute(appPath) || isSymlink(appPath) || !isDirectory(appPath) || extname(appPath) !== '.app') {
    throw new ProductionSyncQualificationError('qualification app must be an absolute app path');
  }
  const info = readInfoPlist(join(appPath, 'Contents', 'Info.plist'));
  const expected = {
    CFBundleIdentifier: QUALIFICATION_BUNDLE_ID,
    CFBundleDisplayName: QUALIFICATION_DISPLAY_NAME,
    CFBundleName: QUALIFICATION_DISPLAY_NAME,
  };
  for (const [key, value] of Object.entries(expected)) {
    if (info[key] !== value) {
      throw new ProductionSyncQualificationError(`qualification app has invalid ${key}`);
    }
  }
  const release = releaseIdentity(
    {
      version: info.CFBundleShortVersionString,
      build: info.CFBundleVersion,
      commit: info.PortavozSourceCommit,
    },
    'qualification app release',
  );
  const executableName = exactString(info.CFBundleExecutable, 'CFBundleExecutable');
  const executable = join(appPath, 'Contents', 'MacOS', executableName);
  if (isSymlink(executable) || !isRegularFile(executable)) {
    throw new ProductionSyncQualificationError('qualification app executable is invalid');
  }
  const resource = join(appPath, 'Contents', 'Resources', CONTRACT_RESOURCE_NAME);
  if (isSymlink(resource) || !isRegularFile(resource)) {
    throw new ProductionSyncQualificationError('qualification app lacks its contract resource');
  }
  const [bundledContract, bundledDigest] = loadContract(resource);
  const codeResources = join(appPath, 'Contents', '_CodeSignature', 'CodeResources');
  const profile = join(appPath, 'Contents', 'embedded.provisionprofile');
  for (const [filePath, label] of [
    [codeResources, 'qualification app code resources'],
    [profile, 'qualification app provisioning profile'],
  ]) {
    if (isSymlink(filePath) || !isRegularFile(filePath)) {
      throw new ProductionSyncQualificationError(`${label} is invalid`);
    }
  }
  return {
    release,
    executable,
    executableSHA256: sha256File(executable),
    codeResourcesSHA256: sha256File(codeResources),
    provisioningProfileSHA256: sha256File(profile),
    contract: bundledContract,
    contractSHA256: bundledDigest,
  };
}

export function requireExactCheckout(commit) {
  const headResult = spawnSync('git', ['rev-parse', 'HEAD'], {cwd: ROOT, encoding: 'utf8'});
  if (headResult.error || headResult.status !== 0) {
    throw new ProductionSyncQualificationError('could not resolve checked-out Git commit');
  }
  if (headResult.stdout.trim() !== commit) {
    throw new ProductionSyncQualificationError('checked-out Git commit differs from the run');
  }
  const statusResult = spawnSync('git', ['status', '--porcelain', '--untracked-files=all'], {
    cwd: ROOT,
    encoding: 'utf8',
  });
  if (statusResult.error || statusResult.status !== 0) {
    throw new ProductionSyncQualificationError('could not inspect Git worktree status');
  }
  if (statusResult.stdout) {
    throw new ProductionSyncQualificationError('production-sync qualification requires clean tracked source');
  }
}

export function initialize(options, {checkout = requireExactCheckout, stdout = process.stdout} = {}) {
  const workspace = resolvePathNonStrict(options.workspace);
  requireStageWorkspaceLocation(workspace);
  if (existsSync(workspace)) {
    if (!isDirectory(workspace) || readdirSync(workspace).length > 0) {
      throw new ProductionSyncQualificationError('qualification workspace must be absent or empty');
    }
  }
  const appInfo = inspectQualificationApp(resolvePathNonStrict(options.app));
  const [localContract, localDigest] = loadContract();
  if (
    appInfo.contractSHA256 !== localDigest
    || encodeCanonicalJson(appInfo.contract, 0) !== encodeCanonicalJson(localContract, 0)
  ) {
    throw new ProductionSyncQualificationError('app contract differs from tracked source');
  }
  const {release} = appInfo;
  const requested = releaseIdentity(
    {version: options.version, build: options.build, commit: options.commit},
    'requested release',
  );
  if (!releaseEquals(release, requested)) {
    throw new ProductionSyncQualificationError('qualification app release identity differs from requested release');
  }
  checkout(release.commit);
  if (!existsSync(workspace)) {
    mkdirSync(workspace, {mode: 0o700, recursive: true});
  }
  chmodSync(workspace, 0o700);
  requireOwnerDirectory(workspace, 'production-sync workspace');
  const manifest = {
    schemaVersion: MANIFEST_SCHEMA_VERSION,
    kind: 'production-sync-qualification-run',
    runID: randomUUID(),
    createdAt: utcNow(),
    release,
    contractSHA256: localDigest,
    executableSHA256: appInfo.executableSHA256,
    codeResourcesSHA256: appInfo.codeResourcesSHA256,
    provisioningProfileSHA256: appInfo.provisioningProfileSHA256,
    runNonce: randomBytes(32).toString('hex'),
    corpus: {
      sha256: localContract.corpus.sha256,
      meetingID: randomUUID(),
      speakerIDs: [randomUUID(), randomUUID()],
      segmentIDs: [randomUUID(), randomUUID()],
    },
  };
  validateManifest(manifest);
  atomicWriteJson(join(workspace, MANIFEST_NAME), manifest);
  stdout.write(`Initialized production-sync run ${manifest.runID}\n`);
  stdout.write(`Manifest: ${join(workspace, MANIFEST_NAME)}\n`);
}

export function validateNoContentKeys(value, label) {
  if (isPlainObject(value)) {
    for (const [key, child] of Object.entries(value)) {
      if (FORBIDDEN_CONTENT_KEYS.has(key)) {
        throw new ProductionSyncQualificationError(`${label} contains forbidden content key ${key}`);
      }
      validateNoContentKeys(child, `${label}.${key}`);
    }
  } else if (Array.isArray(value)) {
    for (let index = 0; index < value.length; index += 1) {
      validateNoContentKeys(value[index], `${label}[${index}]`);
    }
  }
}

export function validateStageSemantics(receipt, stageKey, contract) {
  const {corpus, lifecycle} = receipt;
  if (corpus.state !== EXPECTED_CORPUS_STATE[stageKey]) {
    throw new ProductionSyncQualificationError(`${stageKey} has the wrong corpus state`);
  }
  let expectedCounts;
  if (corpus.state === 'absent') {
    expectedCounts = [0, 0];
  } else if (corpus.state === 'deleted') {
    expectedCounts = [0, 1];
  } else {
    expectedCounts = [1, 0];
  }
  if (corpus.liveMeetings !== expectedCounts[0] || corpus.deletedMeetings !== expectedCounts[1]) {
    throw new ProductionSyncQualificationError(`${stageKey} has invalid corpus counts`);
  }
  let expected = null;
  if (stageKey === 'a.prepare-existing') {
    if (receipt.accountScopeSHA256 !== null) {
      throw new ProductionSyncQualificationError('prepare-existing cannot carry account scope');
    }
    expected = ['localOnly', 'unknown', false, 'blocked'];
  } else if (stageKey === 'a.offline-prepare') {
    expected = ['pending', 'available', true, 'complete'];
    if (lifecycle.pendingLocalChanges < 1) {
      throw new ProductionSyncQualificationError('offline preparation lacks a pending change');
    }
  } else if (stageKey === 'a.offline-attempt') {
    if (lifecycle.phase !== 'failed' && lifecycle.phase !== 'retrying') {
      throw new ProductionSyncQualificationError('offline attempt did not fail or retry');
    }
    if (
      lifecycle.accountStatus !== 'available'
      || lifecycle.isEnabled !== true
      || lifecycle.initialSeedState !== 'complete'
    ) {
      throw new ProductionSyncQualificationError('offline attempt has invalid account or seed state');
    }
    if (lifecycle.pendingLocalChanges + lifecycle.queuedTransfers < 1) {
      throw new ProductionSyncQualificationError('offline attempt retained no durable work');
    }
  } else if (stageKey === 'a.observe-signout') {
    expected = ['paused', 'signedOut', true, 'blocked'];
  } else if (stageKey === 'a.observe-account-switch' || stageKey === 'a.observe-account-restore') {
    expected = ['localOnly', 'available', false, 'blocked'];
  } else if (stageKey === 'a.pause' || stageKey === 'b.pause') {
    expected = ['localOnly', 'available', false, 'blocked'];
  } else if (stageKey === 'a.remove-device' || stageKey === 'b.remove-device') {
    expected = ['localOnly', 'unknown', false, 'blocked'];
  } else {
    let initialSeed = stageKey === 'a.include-existing' ? 'complete' : 'notRequested';
    if (
      stageKey.startsWith('a.')
      && stageKey !== 'a.enable'
      && stageKey !== 'a.enable-switched-account'
      && stageKey !== 'a.enable-restored-account'
    ) {
      initialSeed = 'complete';
    }
    expected = ['synchronized', 'available', true, initialSeed];
  }
  if (expected !== null) {
    const actual = [lifecycle.phase, lifecycle.accountStatus, lifecycle.isEnabled, lifecycle.initialSeedState];
    if (!arrayEquals(actual, expected)) {
      throw new ProductionSyncQualificationError(`${stageKey} has invalid lifecycle state ${JSON.stringify(actual)}`);
    }
  }
  if (stageKey === 'b.await-push') {
    if (receipt.pushWakes < 1 || receipt.pushWakes > contract.limits.maximumPushWakes) {
      throw new ProductionSyncQualificationError('silent-push stage lacks an APNs wake');
    }
  } else if (receipt.pushWakes !== 0) {
    throw new ProductionSyncQualificationError(`${stageKey} cannot carry push wakes`);
  }
  if (stageKey === 'a.push-source' || stageKey === 'b.await-push') {
    if (receipt.liveStageMarkerSHA256 === null) {
      throw new ProductionSyncQualificationError(`${stageKey} lacks its live-stage marker`);
    }
  } else if (receipt.liveStageMarkerSHA256 !== null) {
    throw new ProductionSyncQualificationError(`${stageKey} cannot carry a live-stage marker`);
  }
  if (stageKey !== 'a.prepare-existing' && receipt.accountScopeSHA256 === null) {
    throw new ProductionSyncQualificationError(`${stageKey} lacks account scope`);
  }
  if (stageKey !== 'a.offline-prepare' && stageKey !== 'a.offline-attempt') {
    if (
      lifecycle.phase === 'synchronized'
      && ['pendingLocalChanges', 'queuedTransfers', 'retryingTransfers', 'failedTransfers'].some(
        key => lifecycle[key] !== 0,
      )
    ) {
      throw new ProductionSyncQualificationError(`${stageKey} did not converge`);
    }
  }
}

export function validateStageReceipt(document, {manifest, contract, label}) {
  validateNoContentKeys(document, label);
  const root = exactObject(document, label, [
    'schemaVersion',
    'kind',
    'collectedAt',
    'runID',
    'contractSHA256',
    'release',
    'executableSHA256',
    'codeResourcesSHA256',
    'provisioningProfileSHA256',
    'role',
    'stage',
    'roleSequence',
    'processNonce',
    'hostScopeSHA256',
    'accountScopeSHA256',
    'predecessorSHA256',
    'liveStageMarkerSHA256',
    'corpus',
    'lifecycle',
    'pushWakes',
    'os',
  ]);
  if (exactInteger(root.schemaVersion, `${label}.schemaVersion`, {minimum: 1}) !== 1) {
    throw new ProductionSyncQualificationError(`${label}.schemaVersion must be 1`);
  }
  if (root.kind !== 'production-sync-stage') {
    throw new ProductionSyncQualificationError(`${label}.kind is invalid`);
  }
  validateTimestamp(root.collectedAt, `${label}.collectedAt`);
  if (root.runID !== manifest.runID) {
    throw new ProductionSyncQualificationError(`${label}.runID differs`);
  }
  if (root.contractSHA256 !== manifest.contractSHA256) {
    throw new ProductionSyncQualificationError(`${label}.contractSHA256 differs`);
  }
  if (!releaseEquals(releaseIdentity(root.release, `${label}.release`), manifest.release)) {
    throw new ProductionSyncQualificationError(`${label}.release differs`);
  }
  if (root.executableSHA256 !== manifest.executableSHA256) {
    throw new ProductionSyncQualificationError(`${label}.executableSHA256 differs`);
  }
  if (root.codeResourcesSHA256 !== manifest.codeResourcesSHA256) {
    throw new ProductionSyncQualificationError(`${label}.codeResourcesSHA256 differs`);
  }
  if (root.provisioningProfileSHA256 !== manifest.provisioningProfileSHA256) {
    throw new ProductionSyncQualificationError(`${label}.provisioningProfileSHA256 differs`);
  }
  const role = exactString(root.role, `${label}.role`, ROLE_PATTERN);
  const stage = exactString(root.stage, `${label}.stage`, STAGE_PATTERN);
  const stageKey = `${role}.${stage}`;
  const catalog = stageCatalog(contract);
  const descriptor = Object.prototype.hasOwnProperty.call(catalog, stageKey) ? catalog[stageKey] : null;
  if (descriptor === null) {
    throw new ProductionSyncQualificationError(`${label} names unknown stage ${stageKey}`);
  }
  const sequence = exactInteger(root.roleSequence, `${label}.roleSequence`, {minimum: 1});
  if (sequence !== descriptor.roleSequence) {
    throw new ProductionSyncQualificationError(`${label}.roleSequence differs`);
  }
  exactString(root.processNonce, `${label}.processNonce`, UUID_PATTERN);
  exactString(root.hostScopeSHA256, `${label}.hostScopeSHA256`, DIGEST_PATTERN);
  if (root.accountScopeSHA256 !== null) {
    exactString(root.accountScopeSHA256, `${label}.accountScopeSHA256`, DIGEST_PATTERN);
  }
  if (root.predecessorSHA256 !== null) {
    exactString(root.predecessorSHA256, `${label}.predecessorSHA256`, DIGEST_PATTERN);
  }
  if (root.liveStageMarkerSHA256 !== null) {
    exactString(root.liveStageMarkerSHA256, `${label}.liveStageMarkerSHA256`, DIGEST_PATTERN);
  }
  const corpus = exactObject(root.corpus, `${label}.corpus`, ['sha256', 'state', 'liveMeetings', 'deletedMeetings']);
  if (corpus.sha256 !== manifest.corpus.sha256) {
    throw new ProductionSyncQualificationError(`${label}.corpus.sha256 differs`);
  }
  if (!new Set(['absent', 'seed', 'editA', 'editB', 'retry', 'push', 'deleted']).has(corpus.state)) {
    throw new ProductionSyncQualificationError(`${label}.corpus.state is invalid`);
  }
  exactInteger(corpus.liveMeetings, `${label}.corpus.liveMeetings`);
  exactInteger(corpus.deletedMeetings, `${label}.corpus.deletedMeetings`);
  const lifecycle = exactObject(root.lifecycle, `${label}.lifecycle`, [
    'phase',
    'accountStatus',
    'isEnabled',
    'initialSeedState',
    'pendingLocalChanges',
    'queuedTransfers',
    'retryingTransfers',
    'failedTransfers',
  ]);
  if (!new Set(['localOnly', 'pending', 'synchronized', 'paused', 'retrying', 'failed']).has(lifecycle.phase)) {
    throw new ProductionSyncQualificationError(`${label}.lifecycle.phase is invalid`);
  }
  if (
    !new Set(['unknown', 'available', 'signedOut', 'restricted', 'temporarilyUnavailable']).has(lifecycle.accountStatus)
  ) {
    throw new ProductionSyncQualificationError(`${label}.lifecycle.accountStatus is invalid`);
  }
  exactBoolean(lifecycle.isEnabled, `${label}.lifecycle.isEnabled`);
  if (!new Set(['blocked', 'notRequested', 'requested', 'complete']).has(lifecycle.initialSeedState)) {
    throw new ProductionSyncQualificationError(`${label}.lifecycle.initialSeedState is invalid`);
  }
  for (const key of ['pendingLocalChanges', 'queuedTransfers', 'retryingTransfers', 'failedTransfers']) {
    exactInteger(lifecycle[key], `${label}.lifecycle.${key}`);
  }
  const pushes = exactInteger(root.pushWakes, `${label}.pushWakes`);
  if (pushes > contract.limits.maximumPushWakes) {
    throw new ProductionSyncQualificationError(`${label}.pushWakes exceeds contract`);
  }
  const osValue = exactObject(root.os, `${label}.os`, ['major', 'minor', 'patch', 'build', 'architecture']);
  for (const key of ['major', 'minor', 'patch']) {
    exactInteger(osValue[key], `${label}.os.${key}`);
  }
  exactString(osValue.build, `${label}.os.build`, OS_BUILD_PATTERN);
  if (osValue.major < MINIMUM_MACOS_MAJOR) {
    throw new ProductionSyncQualificationError(`${label}.os.major is not Tahoe or newer`);
  }
  if (osValue.architecture !== 'arm64' && osValue.architecture !== 'x86_64') {
    throw new ProductionSyncQualificationError(`${label}.os.architecture is invalid`);
  }
  validateStageSemantics(root, stageKey, contract);
  return root;
}

export function receiptPath(workspace, role, sequence, stage) {
  return join(workspace, 'receipts', role, `${String(sequence).padStart(2, '0')}-${stage}.json`);
}

export function liveStageMarkerPath(workspace, stageKey) {
  return join(workspace, 'live', `${stageKey.replaceAll('.', '-')}.json`);
}

export function validateLiveStageMarker(workspace, stageKey, {manifest, contract}) {
  const catalog = stageCatalog(contract);
  const descriptor = Object.prototype.hasOwnProperty.call(catalog, stageKey) ? catalog[stageKey] : null;
  if (descriptor === null) {
    throw new ProductionSyncQualificationError('live-stage marker names unknown stage');
  }
  const filePath = liveStageMarkerPath(workspace, stageKey);
  requireOwnerOnly(filePath, `live-stage marker ${stageKey}`);
  const marker = exactObject(
    loadJson(filePath, `live-stage marker ${stageKey}`, {maximumBytes: contract.limits.maximumReceiptBytes}),
    `live-stage marker ${stageKey}`,
    [
      'schemaVersion',
      'kind',
      'collectedAt',
      'runID',
      'contractSHA256',
      'release',
      'executableSHA256',
      'codeResourcesSHA256',
      'provisioningProfileSHA256',
      'role',
      'stage',
      'processNonce',
      'hostScopeSHA256',
    ],
  );
  if (exactInteger(marker.schemaVersion, 'live-stage marker.schemaVersion', {minimum: 1}) !== 1) {
    throw new ProductionSyncQualificationError('live-stage marker schema is invalid');
  }
  if (marker.kind !== 'production-sync-live-stage') {
    throw new ProductionSyncQualificationError('live-stage marker kind is invalid');
  }
  validateTimestamp(marker.collectedAt, 'live-stage marker.collectedAt');
  if (marker.runID !== manifest.runID) {
    throw new ProductionSyncQualificationError('live-stage marker run differs');
  }
  if (marker.contractSHA256 !== manifest.contractSHA256) {
    throw new ProductionSyncQualificationError('live-stage marker contract differs');
  }
  if (!releaseEquals(releaseIdentity(marker.release, 'live-stage marker.release'), manifest.release)) {
    throw new ProductionSyncQualificationError('live-stage marker release differs');
  }
  if (marker.executableSHA256 !== manifest.executableSHA256) {
    throw new ProductionSyncQualificationError('live-stage marker executable differs');
  }
  if (marker.codeResourcesSHA256 !== manifest.codeResourcesSHA256) {
    throw new ProductionSyncQualificationError('live-stage marker code resources differ');
  }
  if (marker.provisioningProfileSHA256 !== manifest.provisioningProfileSHA256) {
    throw new ProductionSyncQualificationError('live-stage marker provisioning profile differs');
  }
  if (marker.role !== descriptor.role || marker.stage !== descriptor.id) {
    throw new ProductionSyncQualificationError('live-stage marker identity differs');
  }
  exactString(marker.processNonce, 'live-stage marker.processNonce', UUID_PATTERN);
  exactString(marker.hostScopeSHA256, 'live-stage marker.hostScopeSHA256', DIGEST_PATTERN);
  return [marker, sha256File(filePath)];
}

export function validateStagePrerequisites(workspace, {descriptor, manifest, contract}) {
  const catalog = stageCatalog(contract);
  for (const requirement of descriptor.requires) {
    const required = catalog[requirement];
    const dot = requirement.indexOf('.');
    const role = requirement.slice(0, dot);
    const stage = requirement.slice(dot + 1);
    const filePath = receiptPath(workspace, role, required.roleSequence, stage);
    if (!existsSync(filePath)) {
      throw new ProductionSyncQualificationError(`requested stage requires completed receipt ${requirement}`);
    }
    requireOwnerOnly(filePath, `stage prerequisite ${requirement}`);
    const receipt = validateStageReceipt(
      loadJson(filePath, `stage prerequisite ${requirement}`, {maximumBytes: contract.limits.maximumReceiptBytes}),
      {manifest, contract, label: `stage prerequisite ${requirement}`},
    );
    if (receipt.role !== role || receipt.stage !== stage) {
      throw new ProductionSyncQualificationError(`stage prerequisite ${requirement} has wrong identity`);
    }
  }
}

export function validateExternalAction(stageKey, descriptor, confirmation) {
  const expected = descriptor.externalAction;
  if (expected === 'none') {
    if (confirmation !== null && confirmation !== undefined) {
      throw new ProductionSyncQualificationError(`stage ${stageKey} accepts no external-action confirmation`);
    }
    return;
  }
  if (confirmation !== expected) {
    throw new ProductionSyncQualificationError(`stage ${stageKey} requires --confirm-external-action ${expected}`);
  }
}

export function qualificationEnvironment(shellDatabase, env = process.env) {
  const environment = {};
  for (const [key, value] of Object.entries(env)) {
    if (!key.startsWith('PORTAVOZ_') && value !== undefined) {
      environment[key] = value;
    }
  }
  environment.PORTAVOZ_UI_TEST_DATABASE_PATH = String(shellDatabase);
  return environment;
}

export function withStageReservation(workspace, role, stage, fn) {
  const reservation = join(workspace, `.production-sync-${role}-${stage}.lock`);
  try {
    const fd = openSync(reservation, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    closeSync(fd);
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      throw new ProductionSyncQualificationError(`stage ${role}.${stage} is already running`);
    }
    throw error;
  }
  try {
    return fn();
  } finally {
    try {
      unlinkSync(reservation);
    } catch {
      // Ignore missing lock during cleanup.
    }
  }
}

function runAdmittedStage(
  options,
  {workspace, manifestPath, manifest, appInfo, role, stage, descriptor, runProcess, stdout, env},
) {
  const shellRoot = prepareStageDirectories(workspace, role);
  const output = receiptPath(workspace, role, descriptor.roleSequence, stage);
  if (existsSync(output)) {
    throw new ProductionSyncQualificationError('requested stage already has a receipt');
  }
  validateStagePrerequisites(workspace, {descriptor, manifest, contract: appInfo.contract});
  const liveRequirement = descriptor.requiresLiveStage ?? null;
  if (liveRequirement !== null) {
    validateLiveStageMarker(workspace, liveRequirement, {manifest, contract: appInfo.contract});
  } else if (`${role}.${stage}` === 'b.await-push' && existsSync(liveStageMarkerPath(workspace, 'b.await-push'))) {
    throw new ProductionSyncQualificationError('await-push cannot reuse an earlier live-stage marker');
  }
  const defaultTimeout = stage === 'await-push'
    ? appInfo.contract.limits.pushStageTimeoutSeconds
    : appInfo.contract.limits.defaultStageTimeoutSeconds;
  const timeout = options.timeout ?? defaultTimeout;
  if (!Number.isInteger(timeout) || timeout < 30 || timeout > 3600) {
    throw new ProductionSyncQualificationError('stage timeout must be between 30 and 3600 seconds');
  }
  const shellDatabase = join(shellRoot, `${randomUUID()}.sqlite`);
  const environment = qualificationEnvironment(shellDatabase, env);
  const args = [
    '-NSTreatUnknownArgumentsAsOpen',
    'NO',
    '-ApplePersistenceIgnoreState',
    'YES',
    '-use-temp-store',
    '--production-sync-qualification',
    '--production-sync-manifest',
    manifestPath,
    '--production-sync-workspace',
    workspace,
    '--production-sync-role',
    role,
    '--production-sync-stage',
    stage,
    '--production-sync-timeout-seconds',
    String(timeout),
  ];
  let result;
  try {
    result = runProcess(appInfo.executable, args, {
      env: environment,
      timeout: (timeout + 15) * 1000,
      stdio: 'inherit',
    });
  } finally {
    for (const candidate of [shellDatabase, `${shellDatabase}-shm`, `${shellDatabase}-wal`]) {
      try {
        unlinkSync(candidate);
      } catch {
        // Ignore absent temporary sqlite files.
      }
    }
  }
  if (result.error && result.error.code === 'ETIMEDOUT') {
    throw new ProductionSyncQualificationError('qualification app exceeded the external stage timeout');
  }
  if (result.error) {
    throw result.error;
  }
  if (result.status !== 0) {
    throw new ProductionSyncQualificationError(`qualification app failed with status ${result.status}`);
  }
  if (!existsSync(output)) {
    throw new ProductionSyncQualificationError('qualification app wrote no stage receipt');
  }
  requireOwnerOnly(output, 'stage receipt');
  const receipt = validateStageReceipt(
    loadJson(output, 'stage receipt', {maximumBytes: appInfo.contract.limits.maximumReceiptBytes}),
    {manifest, contract: appInfo.contract, label: 'stage receipt'},
  );
  if (receipt.role !== role || receipt.stage !== stage) {
    throw new ProductionSyncQualificationError('stage receipt differs from request');
  }
  stdout.write(`PASS ${role}.${stage} -> ${output}\n`);
}

export function runStage(options, {runProcess = spawnSync, stdout = process.stdout, env = process.env} = {}) {
  const app = resolvePathNonStrict(options.app);
  const workspace = resolvePathNonStrict(options.workspace);
  requireStageWorkspaceLocation(workspace);
  requireOwnerDirectory(workspace, 'production-sync workspace');
  const manifestPath = join(workspace, MANIFEST_NAME);
  const manifest = validateManifest(loadJson(manifestPath, 'production-sync manifest'));
  requireOwnerOnly(manifestPath, 'production-sync manifest');
  const appInfo = inspectQualificationApp(app);
  if (!releaseEquals(appInfo.release, manifest.release)) {
    throw new ProductionSyncQualificationError('qualification app release differs from manifest');
  }
  if (appInfo.executableSHA256 !== manifest.executableSHA256) {
    throw new ProductionSyncQualificationError('qualification app executable differs from manifest');
  }
  if (appInfo.codeResourcesSHA256 !== manifest.codeResourcesSHA256) {
    throw new ProductionSyncQualificationError('qualification app code resources differ from manifest');
  }
  if (appInfo.provisioningProfileSHA256 !== manifest.provisioningProfileSHA256) {
    throw new ProductionSyncQualificationError('qualification app provisioning profile differs from manifest');
  }
  if (appInfo.contractSHA256 !== manifest.contractSHA256) {
    throw new ProductionSyncQualificationError('qualification app contract differs from manifest');
  }
  const role = exactString(options.role, 'role', ROLE_PATTERN);
  const stage = exactString(options.stage, 'stage', STAGE_PATTERN);
  const catalog = stageCatalog(appInfo.contract);
  const stageKey = `${role}.${stage}`;
  const descriptor = Object.prototype.hasOwnProperty.call(catalog, stageKey) ? catalog[stageKey] : null;
  if (descriptor === null) {
    throw new ProductionSyncQualificationError('requested stage is not in the contract');
  }
  validateExternalAction(stageKey, descriptor, options.confirmExternalAction ?? null);
  withStageReservation(workspace, role, stage, () => {
    runAdmittedStage(options, {
      workspace,
      manifestPath,
      manifest,
      appInfo,
      role,
      stage,
      descriptor,
      runProcess,
      stdout,
      env,
    });
  });
}

function listReceiptJsonFiles(evidenceRoot) {
  const receiptsRoot = join(evidenceRoot, 'receipts');
  const files = new Set();
  if (!isDirectory(receiptsRoot)) {
    return files;
  }
  for (const roleEntry of readdirSync(receiptsRoot, {withFileTypes: true})) {
    const rolePath = join(receiptsRoot, roleEntry.name);
    if (!isDirectory(rolePath)) {
      continue;
    }
    for (const fileEntry of readdirSync(rolePath, {withFileTypes: true})) {
      if (!fileEntry.name.endsWith('.json')) {
        continue;
      }
      const full = join(rolePath, fileEntry.name);
      if (isRegularFile(full)) {
        files.add(resolvePathNonStrict(full));
      }
    }
  }
  return files;
}

export function collectReceipts(evidenceRoot, {manifest, contract}) {
  const receipts = {};
  const digests = {};
  const catalog = stageCatalog(contract);
  for (const [key, descriptor] of Object.entries(catalog)) {
    const dot = key.indexOf('.');
    const role = key.slice(0, dot);
    const stage = key.slice(dot + 1);
    const filePath = receiptPath(evidenceRoot, role, descriptor.roleSequence, stage);
    if (!existsSync(filePath)) {
      throw new ProductionSyncQualificationError(`missing stage receipt ${key}`);
    }
    requireOwnerOnly(filePath, `stage receipt ${key}`);
    const receipt = validateStageReceipt(
      loadJson(filePath, `stage receipt ${key}`, {maximumBytes: contract.limits.maximumReceiptBytes}),
      {manifest, contract, label: `stage receipt ${key}`},
    );
    if (receipt.role !== role || receipt.stage !== stage) {
      throw new ProductionSyncQualificationError(`stage receipt ${key} has wrong identity`);
    }
    receipts[key] = receipt;
    digests[key] = sha256File(filePath);
  }
  const receiptFiles = listReceiptJsonFiles(evidenceRoot);
  const expectedFiles = new Set(
    Object.entries(catalog).map(([key, value]) => {
      const dot = key.indexOf('.');
      return resolvePathNonStrict(receiptPath(evidenceRoot, key.slice(0, dot), value.roleSequence, key.slice(dot + 1)));
    }),
  );
  if (
    receiptFiles.size !== expectedFiles.size
    || [...receiptFiles].some(filePath => !expectedFiles.has(filePath))
  ) {
    throw new ProductionSyncQualificationError('evidence root has unexpected stage receipts');
  }
  for (const role of contract.roles) {
    const roleItems = Object.entries(receipts)
      .filter(([, receipt]) => receipt.role === role)
      .sort((left, right) => left[1].roleSequence - right[1].roleSequence);
    let predecessor = null;
    for (const [key, receipt] of roleItems) {
      if (receipt.predecessorSHA256 !== predecessor) {
        throw new ProductionSyncQualificationError(`stage chain breaks at ${key}`);
      }
      predecessor = digests[key];
    }
  }
  for (const [key, descriptor] of Object.entries(catalog)) {
    for (const requirement of descriptor.requires) {
      if (!Object.prototype.hasOwnProperty.call(receipts, requirement)) {
        throw new ProductionSyncQualificationError(`stage ${key} lacks ${requirement}`);
      }
    }
  }
  const processNonces = Object.values(receipts).map(receipt => receipt.processNonce);
  if (new Set(processNonces).size !== processNonces.length) {
    throw new ProductionSyncQualificationError('each stage must run in a distinct app process');
  }
  return [receipts, digests];
}

export function validateAuthorityRelationships(receipts) {
  const values = Object.values(receipts);
  const hostA = new Set(values.filter(receipt => receipt.role === 'a').map(receipt => receipt.hostScopeSHA256));
  const hostB = new Set(values.filter(receipt => receipt.role === 'b').map(receipt => receipt.hostScopeSHA256));
  if (hostA.size !== 1 || hostB.size !== 1) {
    throw new ProductionSyncQualificationError('each role must retain one Mac host scope');
  }
  const [hostAValue] = hostA;
  const [hostBValue] = hostB;
  if (hostAValue === hostBValue) {
    throw new ProductionSyncQualificationError('production sync requires two distinct Mac host scopes');
  }
  const roleOsMajors = {};
  for (const role of ['a', 'b']) {
    const operatingSystems = new Set(
      values
        .filter(receipt => receipt.role === role)
        .map(receipt => JSON.stringify([
          receipt.os.major,
          receipt.os.minor,
          receipt.os.patch,
          receipt.os.build,
          receipt.os.architecture,
        ])),
    );
    if (operatingSystems.size !== 1) {
      throw new ProductionSyncQualificationError(`role ${role} changed operating system during qualification`);
    }
    const [onlyOs] = operatingSystems;
    roleOsMajors[role] = JSON.parse(onlyOs)[0];
  }
  if (Object.values(roleOsMajors).some(major => major < MINIMUM_MACOS_MAJOR)) {
    throw new ProductionSyncQualificationError('every production sync role must run Tahoe or newer');
  }
  const excludedOriginal = new Set(['a.prepare-existing', 'a.observe-account-switch', 'a.enable-switched-account']);
  const originalAccounts = new Set(
    Object.entries(receipts)
      .filter(([key]) => !excludedOriginal.has(key))
      .map(([, receipt]) => receipt.accountScopeSHA256),
  );
  if (originalAccounts.has(null) || originalAccounts.size !== 1) {
    throw new ProductionSyncQualificationError('original iCloud account scope is inconsistent');
  }
  const switchedAccounts = new Set(
    ['a.observe-account-switch', 'a.enable-switched-account'].map(key => receipts[key].accountScopeSHA256),
  );
  if (switchedAccounts.has(null) || switchedAccounts.size !== 1) {
    throw new ProductionSyncQualificationError('switched iCloud account scope is inconsistent');
  }
  const [original] = originalAccounts;
  const [switched] = switchedAccounts;
  if (original === switched) {
    throw new ProductionSyncQualificationError('account-switch stages did not use another account');
  }
  return {
    hostA: hostAValue,
    hostB: hostBValue,
    originalAccount: original,
    switchedAccount: switched,
  };
}

export function validateLiveStageRelationship(evidenceRoot, {manifest, contract, receipts}) {
  const [marker, digest] = validateLiveStageMarker(evidenceRoot, 'b.await-push', {manifest, contract});
  const source = receipts['a.push-source'];
  const waiter = receipts['b.await-push'];
  if (source.liveStageMarkerSHA256 !== digest) {
    throw new ProductionSyncQualificationError('push-source did not consume the live await-push marker');
  }
  if (waiter.liveStageMarkerSHA256 !== digest) {
    throw new ProductionSyncQualificationError('await-push receipt differs from its live-stage marker');
  }
  if (marker.processNonce !== waiter.processNonce) {
    throw new ProductionSyncQualificationError('await-push marker came from another app process');
  }
  if (marker.hostScopeSHA256 !== waiter.hostScopeSHA256) {
    throw new ProductionSyncQualificationError('await-push marker came from another host scope');
  }
  return digest;
}

function walkTree(root) {
  const entries = [];
  const stack = [root];
  while (stack.length > 0) {
    const current = stack.pop();
    for (const entry of readdirSync(current, {withFileTypes: true})) {
      const full = join(current, entry.name);
      entries.push(full);
      if (!entry.isSymbolicLink() && entry.isDirectory()) {
        stack.push(full);
      }
    }
  }
  return entries;
}

export function validateEvidenceInventory(evidenceRoot, {contract}) {
  const resolvedRoot = resolvePathNonStrict(evidenceRoot);
  const catalog = stageCatalog(contract);
  const expectedFiles = new Set([
    resolvePathNonStrict(join(resolvedRoot, MANIFEST_NAME)),
    resolvePathNonStrict(liveStageMarkerPath(resolvedRoot, 'b.await-push')),
  ]);
  for (const [key, descriptor] of Object.entries(catalog)) {
    const dot = key.indexOf('.');
    expectedFiles.add(
      resolvePathNonStrict(receiptPath(resolvedRoot, key.slice(0, dot), descriptor.roleSequence, key.slice(dot + 1))),
    );
  }
  const expectedEntries = new Set(expectedFiles);
  for (const filePath of expectedFiles) {
    let parent = dirname(filePath);
    while (parent !== resolvedRoot) {
      expectedEntries.add(parent);
      const next = dirname(parent);
      if (next === parent) {
        break;
      }
      parent = next;
    }
  }
  const entries = walkTree(resolvedRoot);
  for (const entry of entries) {
    const info = lstatSync(entry);
    if (info.isSymbolicLink()) {
      throw new ProductionSyncQualificationError('evidence root contains a symbolic link');
    }
    if (!info.isFile() && !info.isDirectory()) {
      throw new ProductionSyncQualificationError('evidence root has an invalid entry type');
    }
  }
  const actualEntries = new Set(entries.map(entry => resolvePathNonStrict(entry)));
  if (
    actualEntries.size !== expectedEntries.size
    || [...actualEntries].some(entry => !expectedEntries.has(entry))
  ) {
    throw new ProductionSyncQualificationError('evidence root has unexpected files');
  }
}

export function qualificationReceipt(release, collectedAt, authoritySha256) {
  try {
    const receipt = {
      schemaVersion: releaseReliability.RECEIPT_SCHEMA_VERSION,
      kind: 'qualification',
      scope: 'production-sync',
      authoritySHA256: releaseReliability.safeString(
        authoritySha256,
        'production sync authority digest',
        releaseReliability.DIGEST_PATTERN,
      ),
      collectedAt,
      release,
      proofs: [{id: 'admission', state: 'pass'}],
    };
    releaseReliability.validateQualificationReceipt(receipt, 'production sync qualification receipt');
    return receipt;
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new ProductionSyncQualificationError(error.message);
    }
    throw error;
  }
}

export function finalize(
  options,
  {checkout = requireExactCheckout, writeJsonImpl = atomicWriteJson, stdout = process.stdout} = {},
) {
  const evidenceRoot = resolvePathNonStrict(options.evidenceRoot);
  const output = resolvePathNonStrict(options.output);
  if (isSameOrDescendant(output, evidenceRoot)) {
    throw new ProductionSyncQualificationError('qualification output must be outside the evidence root');
  }
  requireOwnerDirectory(evidenceRoot, 'production-sync evidence root');
  const manifestPath = join(evidenceRoot, MANIFEST_NAME);
  const manifest = validateManifest(loadJson(manifestPath, 'production-sync manifest'));
  requireOwnerOnly(manifestPath, 'production-sync manifest');
  const [contract, contractDigest] = loadContract();
  if (manifest.contractSHA256 !== contractDigest) {
    throw new ProductionSyncQualificationError('manifest contract differs from tracked source');
  }
  if (manifest.corpus.sha256 !== contract.corpus.sha256) {
    throw new ProductionSyncQualificationError('manifest corpus differs from contract');
  }
  checkout(manifest.release.commit);
  const [receipts, digests] = collectReceipts(evidenceRoot, {manifest, contract});
  const scopes = validateAuthorityRelationships(receipts);
  const liveMarkerDigest = validateLiveStageRelationship(evidenceRoot, {manifest, contract, receipts});
  validateEvidenceInventory(evidenceRoot, {contract});
  const collectedAt = utcNow();
  const authority = {
    schemaVersion: AUTHORITY_SCHEMA_VERSION,
    kind: 'production-sync-authority',
    collectedAt,
    release: manifest.release,
    runID: manifest.runID,
    contractSHA256: contractDigest,
    executableSHA256: manifest.executableSHA256,
    codeResourcesSHA256: manifest.codeResourcesSHA256,
    provisioningProfileSHA256: manifest.provisioningProfileSHA256,
    corpusSHA256: manifest.corpus.sha256,
    liveStageMarkerSHA256: liveMarkerDigest,
    hostScopes: [scopes.hostA, scopes.hostB],
    accountScopes: {
      original: scopes.originalAccount,
      switched: scopes.switchedAccount,
    },
    stages: contract.stages.map(stage => {
      const key = `${stage.role}.${stage.id}`;
      return {
        role: stage.role,
        id: stage.id,
        receiptSHA256: digests[key],
        osMajor: receipts[key].os.major,
      };
    }),
  };
  const receipt = qualificationReceipt(
    manifest.release,
    collectedAt,
    releaseReliability.canonicalDocumentSha256(authority),
  );
  const parent = dirname(output);
  mkdirSync(parent, {mode: 0o700, recursive: true});
  const lock = join(parent, `.${basename(output)}.publish.lock`);
  try {
    const fd = openSync(lock, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    closeSync(fd);
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      throw new ProductionSyncQualificationError('qualification publication is already in progress');
    }
    throw error;
  }
  const staging = join(parent, `.${basename(output)}.${randomUUID()}`);
  try {
    if (existsSync(output)) {
      throw new ProductionSyncQualificationError('qualification output must be absent');
    }
    mkdirSync(staging, {mode: 0o700});
    chmodSync(staging, 0o700);
    writeJsonImpl(join(staging, 'authority.json'), authority);
    writeJsonImpl(join(staging, 'qualification.json'), receipt);
    if (existsSync(output)) {
      throw new ProductionSyncQualificationError('qualification output must be absent');
    }
    renameSync(staging, output);
  } catch (error) {
    rmSync(staging, {recursive: true, force: true});
    throw error;
  } finally {
    try {
      unlinkSync(lock);
    } catch {
      // Ignore cleanup failure for lock file.
    }
  }
  stdout.write(`PASS production-sync admission -> ${join(output, 'qualification.json')}\n`);
}

export function status(options, {stdout = process.stdout} = {}) {
  const evidenceRoot = resolvePathNonStrict(options.evidenceRoot);
  requireOwnerDirectory(evidenceRoot, 'production-sync evidence root');
  const manifestPath = join(evidenceRoot, MANIFEST_NAME);
  const manifest = validateManifest(loadJson(manifestPath, 'production-sync manifest'));
  requireOwnerOnly(manifestPath, 'production-sync manifest');
  const [contract, digest] = loadContract();
  if (manifest.contractSHA256 !== digest) {
    throw new ProductionSyncQualificationError('manifest contract differs from tracked source');
  }
  const invalid = [];
  for (const stage of contract.stages) {
    const filePath = receiptPath(evidenceRoot, stage.role, stage.roleSequence, stage.id);
    let marker = 'MISSING';
    if (existsSync(filePath)) {
      const key = `${stage.role}.${stage.id}`;
      try {
        requireOwnerOnly(filePath, `stage receipt ${key}`);
        const receipt = validateStageReceipt(
          loadJson(filePath, `stage receipt ${key}`, {maximumBytes: contract.limits.maximumReceiptBytes}),
          {manifest, contract, label: `stage receipt ${key}`},
        );
        if (receipt.role !== stage.role || receipt.stage !== stage.id) {
          throw new ProductionSyncQualificationError(`stage receipt ${key} has wrong identity`);
        }
        marker = 'PASS';
      } catch (error) {
        if (!(error instanceof ProductionSyncQualificationError)) {
          throw error;
        }
        marker = 'INVALID';
        invalid.push(key);
      }
    }
    stdout.write(`${marker.padEnd(7)} ${stage.role}.${stage.id}\n`);
  }
  if (invalid.length > 0) {
    throw new ProductionSyncQualificationError(`invalid stage receipts: ${invalid.join(', ')}`);
  }
}

function parseFlagLoop(argv, flags, target) {
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!Object.prototype.hasOwnProperty.call(flags, token)) {
      throw new ProductionSyncQualificationError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= argv.length) {
      throw new ProductionSyncQualificationError(`option ${token} requires a value`);
    }
    target[flags[token]] = argv[index + 1];
    index += 1;
  }
}

function requireFields(options, fields) {
  for (const field of fields) {
    if (options[field] === null) {
      throw new ProductionSyncQualificationError(`missing required option: --${field}`);
    }
  }
}

export function parseArguments(argv) {
  if (!Array.isArray(argv) || argv.length === 0) {
    throw new ProductionSyncQualificationError('command is required: init, stage, status, or finalize');
  }
  const command = argv[0];
  const rest = argv.slice(1);
  if (command === 'init') {
    const options = {command, app: null, workspace: null, version: null, build: null, commit: null};
    parseFlagLoop(
      rest,
      {'--app': 'app', '--workspace': 'workspace', '--version': 'version', '--build': 'build', '--commit': 'commit'},
      options,
    );
    requireFields(options, ['app', 'workspace', 'version', 'build', 'commit']);
    return options;
  }
  if (command === 'stage') {
    const options = {
      command,
      app: null,
      workspace: null,
      role: null,
      stage: null,
      timeout: null,
      confirmExternalAction: null,
    };
    parseFlagLoop(
      rest,
      {
        '--app': 'app',
        '--workspace': 'workspace',
        '--role': 'role',
        '--stage': 'stage',
        '--timeout': 'timeout',
        '--confirm-external-action': 'confirmExternalAction',
      },
      options,
    );
    requireFields(options, ['app', 'workspace', 'role', 'stage']);
    if (options.timeout !== null) {
      if (!/^-?\d+$/.test(options.timeout)) {
        throw new ProductionSyncQualificationError('--timeout must be an integer');
      }
      options.timeout = Number(options.timeout);
    }
    return options;
  }
  if (command === 'status') {
    const options = {command, evidenceRoot: null};
    parseFlagLoop(rest, {'--evidence-root': 'evidenceRoot'}, options);
    requireFields(options, ['evidenceRoot']);
    return options;
  }
  if (command === 'finalize') {
    const options = {command, evidenceRoot: null, output: null};
    parseFlagLoop(rest, {'--evidence-root': 'evidenceRoot', '--output': 'output'}, options);
    requireFields(options, ['evidenceRoot', 'output']);
    return options;
  }
  throw new ProductionSyncQualificationError(`unknown command: ${command}`);
}

export function main(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr} = {}) {
  try {
    const options = parseArguments(argv);
    if (options.command === 'init') {
      initialize(options, {stdout});
    } else if (options.command === 'stage') {
      runStage(options, {stdout});
    } else if (options.command === 'status') {
      status(options, {stdout});
    } else {
      finalize(options, {stdout});
    }
    return 0;
  } catch (error) {
    if (error instanceof ProductionSyncQualificationError || (error && typeof error.code === 'string')) {
      stderr.write(`production-sync qualification failed: ${error.message}\n`);
      return 1;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
