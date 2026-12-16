#!/usr/bin/env node
/** Own the fixed physical VoiceOver and Voice Control qualification matrix. */

import {createHash, randomBytes, randomUUID} from 'node:crypto';
import {spawn, spawnSync} from 'node:child_process';
import {
  chmodSync,
  closeSync,
  constants,
  fchmodSync,
  fsyncSync,
  linkSync,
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
  writeFileSync,
} from 'node:fs';
import {homedir, tmpdir} from 'node:os';
import {basename, dirname, extname, isAbsolute, join, relative, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {expandHome, resolvePathNonStrict} from './private_research_baseline.mjs';
import * as releaseReliability from './release_reliability.mjs';
import {
  canonicalJson as strictCanonicalJson,
  compareCodePoints,
  parseStrictJson,
} from './strict_json.mjs';
import {parseXml} from './verify_release_appcast.mjs';

export const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(
  ROOT,
  'docs',
  'evidence',
  'assistive-technology-qualification.json',
);
export const CONTRACT_SCHEMA_VERSION = 1;
export const RUN_SCHEMA_VERSION = 1;
export const CELL_SCHEMA_VERSION = 1;
export const SESSION_SCHEMA_VERSION = 1;
export const OBSERVATION_SCHEMA_VERSION = 1;
export const COMPLETION_SCHEMA_VERSION = 1;
export const AUTHORITY_SCHEMA_VERSION = 1;
export const RUN_NAME = 'run.json';
export const QUALIFICATION_BUNDLE_ID = 'app.portavoz.mac.dev';
export const QUALIFICATION_DISPLAY_NAME = 'Portavoz Dev';
export const FORBIDDEN_RELEASE_APP = '/Applications/Portavoz.app';

export const DIGEST_PATTERN = /^[0-9a-f]{64}$/;
export const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
export const CODE_PATTERN = /^[a-z][a-z0-9-]{0,63}$/;
export const LOCALE_PATTERN = /^[a-z]{2}$/;
export const OS_BUILD_PATTERN = /^[0-9]{2}[A-Z][0-9A-Za-z]{1,15}$/;
export const TEAM_PATTERN = /^[A-Z0-9]{4,20}$/;
export const SELECTOR_PATTERN =
  /^PortavozUITests\/[A-Za-z][A-Za-z0-9]+UITests\/test[A-Za-z0-9]+$/;

export const EXPECTED_PLATFORMS = Object.freeze([
  Object.freeze(['tahoe', 26, null]),
]);
// Each cell runs English only; a Spanish session is never part of the proof.
export const EXPECTED_LOCALES = Object.freeze([
  Object.freeze(['en', 'en_US']),
]);
export const EXPECTED_LOCALE_IDS = Object.freeze(
  EXPECTED_LOCALES.map(([identifier]) => identifier),
);
export const PLATFORM_IDENTIFIERS = Object.freeze(
  EXPECTED_PLATFORMS.map(([identifier]) => identifier),
);
export const EXPECTED_TECHNOLOGIES = Object.freeze([
  Object.freeze([
    'voiceover',
    'nsworkspace-and-human',
    Object.freeze({tahoe: 'voiceover-tahoe'}),
  ]),
  Object.freeze([
    'voice-control',
    'human-observed',
    Object.freeze({tahoe: 'voice-control-tahoe'}),
  ]),
]);
export const EXPECTED_CHECKPOINTS = Object.freeze([
  Object.freeze([
    'library-navigation',
    Object.freeze([
      'PortavozUITests/LibraryUITests/testLibraryRendersRecordButtonAndActionChips',
      'PortavozUITests/LibraryUITests/testSeededMeetingsGroupByRecency',
    ]),
  ]),
  Object.freeze([
    'meeting-evidence-navigation',
    Object.freeze([
      'PortavozUITests/MeetingDetailUITests/testEvidenceSourcesJumpToTheirExactTranscriptAndAudio',
      'PortavozUITests/MeetingDetailUITests/testMeetingReviewSurfacesRemainCompleteAndActionable',
    ]),
  ]),
  Object.freeze([
    'ask-citation-navigation',
    Object.freeze([
      'PortavozUITests/LibraryUITests/testAskConversationAnswersAndSeeksToExactCitation',
    ]),
  ]),
  Object.freeze([
    'skills-review-and-focus',
    Object.freeze([
      'PortavozUITests/SkillsSettingsUITests/testSameSkillProposalsHaveDistinctAccessibleActions',
      'PortavozUITests/SkillsSettingsUITests/testSkillReceiptRestoresKeyboardFocusAndPassesAccessibilityAudit',
    ]),
  ]),
  Object.freeze([
    'interview-assist-navigation',
    Object.freeze([
      'PortavozUITests/InterviewAssistUITests/testInterviewAssistGroundsTheCurrentQuestionInExactEvidence',
    ]),
  ]),
  Object.freeze([
    'recording-stop-recovery',
    Object.freeze([
      'PortavozUITests/AutomationUITests/testRecordingAutomationRoutesStartAndStopThroughVisibleApp',
    ]),
  ]),
]);
export const FORBIDDEN_CONTENT_KEYS = new Set([
  'answer',
  'audio',
  'content',
  'meeting',
  'meetingTitle',
  'note',
  'operator',
  'path',
  'prompt',
  'question',
  'screenRecording',
  'screenshot',
  'speaker',
  'text',
  'transcript',
  'url',
]);

export class AssistiveQualificationError extends Error {
  constructor(message, options) {
    super(message, options);
    this.name = 'AssistiveQualificationError';
  }
}

export class AssistiveInterruptedError extends Error {
  constructor(signal) {
    super(`interrupted by ${signal}`);
    this.name = 'AssistiveInterruptedError';
    this.signal = signal;
    this.exitCode = signal === 'SIGINT' ? 130 : 143;
  }
}

export class CommandError extends Error {
  constructor(message, {status = null, signal = null, stdout = '', stderr = '', timedOut = false} = {}) {
    super(message);
    this.name = 'CommandError';
    this.status = status;
    this.signal = signal;
    this.stdout = stdout;
    this.stderr = stderr;
    this.timedOut = timedOut;
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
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

function pathLstat(targetPath) {
  try {
    return lstatSync(targetPath);
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      return null;
    }
    throw error;
  }
}

function pathExistsOrSymlink(targetPath) {
  return pathLstat(targetPath) !== null;
}

function pathExistsFollowingSymlinks(targetPath) {
  try {
    statSync(targetPath);
    return true;
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      return false;
    }
    throw error;
  }
}

function isSymlink(targetPath) {
  const st = pathLstat(targetPath);
  return st !== null && st.isSymbolicLink();
}

function isRelativeTo(candidate, ancestor) {
  const rel = relative(ancestor, candidate);
  return rel === '' || (!rel.startsWith('..') && !isAbsolute(rel));
}

function listRecursiveEntries(rootDir) {
  const entries = [];
  const stack = [rootDir];
  while (stack.length > 0) {
    const current = stack.pop();
    for (const name of readdirSync(current)) {
      const child = join(current, name);
      entries.push(child);
      const st = pathLstat(child);
      if (st && st.isDirectory() && !st.isSymbolicLink()) {
        stack.push(child);
      }
    }
  }
  return entries;
}

function sortKeysDeep(value) {
  if (value === null) {
    return null;
  }
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) {
      throw new AssistiveQualificationError('document is not canonical JSON');
    }
    return value;
  }
  if (typeof value === 'boolean' || typeof value === 'string') {
    return value;
  }
  if (Array.isArray(value)) {
    return value.map((item) => sortKeysDeep(item));
  }
  if (isPlainObject(value)) {
    const sorted = {};
    for (const key of Object.keys(value).sort(compareCodePoints)) {
      sorted[key] = sortKeysDeep(value[key]);
    }
    return sorted;
  }
  throw new AssistiveQualificationError('document is not canonical JSON');
}

export function defaultRunCommand(command, options = {}) {
  const {
    cwd,
    env,
    timeout = 60,
    check = true,
  } = options;
  const result = spawnSync(command[0], command.slice(1), {
    cwd,
    env,
    encoding: 'utf8',
    timeout: timeout * 1000,
    maxBuffer: 16 * 1024 * 1024,
  });
  const stdout = result.stdout ?? '';
  const stderr = result.stderr ?? '';
  if (result.error) {
    if (result.error.code === 'ETIMEDOUT') {
      throw new CommandError(`command timed out after ${timeout}s: ${command[0]}`, {
        stdout,
        stderr,
        timedOut: true,
      });
    }
    throw result.error;
  }
  if (check && (result.status !== 0 || result.signal !== null)) {
    const detail = result.signal ? `signal ${result.signal}` : `exit ${result.status}`;
    throw new CommandError(`command failed (${detail}): ${command[0]}`, {
      status: result.status,
      signal: result.signal,
      stdout,
      stderr,
    });
  }
  return {
    status: result.status,
    signal: result.signal,
    stdout,
    stderr,
  };
}

export function utcNow() {
  return new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
}

export function canonicalJson(document) {
  try {
    // sortKeysDeep refuses NaN, Infinity and undefined, which JSON.stringify would rewrite.
    return Buffer.from(strictCanonicalJson(sortKeysDeep(document)), 'utf8');
  } catch (error) {
    throw new AssistiveQualificationError('document is not canonical JSON', {cause: error});
  }
}

export function sha256Bytes(data) {
  return createHash('sha256').update(data).digest('hex');
}

export function sha256File(filePath) {
  return createHash('sha256').update(readFileSync(filePath)).digest('hex');
}

export function exactObject(value, label, required, optional = []) {
  if (!isPlainObject(value)) {
    throw new AssistiveQualificationError(`${label} must be an object`);
  }
  const requiredKeys = new Set(required);
  const allowedKeys = new Set([...required, ...optional]);
  const actualKeys = Object.keys(value);
  const missing = [...requiredKeys].filter((key) => !Object.prototype.hasOwnProperty.call(value, key)).sort();
  const extra = actualKeys.filter((key) => !allowedKeys.has(key)).sort();
  if (missing.length > 0 || extra.length > 0) {
    throw new AssistiveQualificationError(
      `${label} has an invalid shape (missing=[${missing.join(', ')}], extra=[${extra.join(', ')}])`,
    );
  }
  return value;
}

export function exactString(value, label, pattern = null, {maximum = 240} = {}) {
  if (typeof value !== 'string' || value.length === 0 || value.length > maximum) {
    throw new AssistiveQualificationError(
      `${label} must be a nonempty string of at most ${maximum} characters`,
    );
  }
  for (let index = 0; index < value.length; index += 1) {
    if (value.charCodeAt(index) < 0x20) {
      throw new AssistiveQualificationError(`${label} contains control characters`);
    }
  }
  if (pattern !== null && !pattern.test(value)) {
    throw new AssistiveQualificationError(`${label} has an invalid format`);
  }
  return value;
}

export function exactInteger(value, label, {minimum = 0} = {}) {
  if (!Number.isSafeInteger(value) || value < minimum) {
    throw new AssistiveQualificationError(`${label} must be an integer >= ${minimum}`);
  }
  return value;
}

export function exactBoolean(value, label) {
  if (typeof value !== 'boolean') {
    throw new AssistiveQualificationError(`${label} must be a boolean`);
  }
  return value;
}

export function exactDigest(value, label) {
  return exactString(value, label, DIGEST_PATTERN);
}

export function exactUuid(value, label) {
  return exactString(value, label, UUID_PATTERN);
}

export function validateTimestamp(value, label) {
  const text = exactString(value, label, null, {maximum: 64});
  if (!text.endsWith('Z')) {
    throw new AssistiveQualificationError(`${label} must be UTC`);
  }
  const isoPattern = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/;
  if (!isoPattern.test(text)) {
    throw new AssistiveQualificationError(`${label} is invalid`);
  }
  const parsed = Date.parse(text);
  if (Number.isNaN(parsed)) {
    throw new AssistiveQualificationError(`${label} is invalid`);
  }
  const [year, month, day] = text.slice(0, 10).split('-').map(Number);
  const date = new Date(parsed);
  if (
    date.getUTCFullYear() !== year
    || date.getUTCMonth() + 1 !== month
    || date.getUTCDate() !== day
  ) {
    throw new AssistiveQualificationError(`${label} is invalid`);
  }
  return text;
}

// Harness documents are integer-only, matching Python's int schemas; the candidate receipt
// belongs to the release-reliability schema and may carry fractional seconds.
export function loadJson(filePath, label, {maximumBytes = 1024 * 1024, integersOnly = true} = {}) {
  const st = pathLstat(filePath);
  if (!st || st.isSymbolicLink() || !st.isFile()) {
    throw new AssistiveQualificationError(`${label} must be a regular file`);
  }
  if (st.size <= 0 || st.size > maximumBytes) {
    throw new AssistiveQualificationError(`${label} has an invalid size`);
  }
  try {
    const text = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(filePath));
    return parseStrictJson(text, {integersOnly});
  } catch (error) {
    throw new AssistiveQualificationError(`${label} is not valid JSON`, {cause: error});
  }
}

export function requireOwnerFile(filePath, label) {
  const st = pathLstat(filePath);
  if (!st || st.isSymbolicLink() || !st.isFile()) {
    throw new AssistiveQualificationError(`${label} must be a regular file`);
  }
  if ((st.mode & 0o7777) !== 0o600) {
    throw new AssistiveQualificationError(`${label} must have mode 0600`);
  }
}

export function requireOwnerDirectory(dirPath, label) {
  const st = pathLstat(dirPath);
  if (!st || st.isSymbolicLink() || !st.isDirectory()) {
    throw new AssistiveQualificationError(`${label} must be a directory`);
  }
  if ((st.mode & 0o7777) !== 0o700) {
    throw new AssistiveQualificationError(`${label} must have mode 0700`);
  }
}

export function requireEvidenceLocation(targetPath) {
  const resolved = resolvePathNonStrict(targetPath);
  const allowedRoots = [
    resolvePathNonStrict(homedir()),
    resolvePathNonStrict(tmpdir()),
  ];
  const inside = allowedRoots.some(
    (root) => resolved !== root && isRelativeTo(resolved, root),
  );
  if (!inside) {
    throw new AssistiveQualificationError(
      'assistive evidence must be below home or the temporary directory',
    );
  }
}

/** Return an absolute path without dereferencing a caller-supplied symlink. */
export function normalizedLocalPath(rawPath) {
  return resolve(expandHome(String(rawPath)));
}

export function prepareOwnerDirectory(dirPath, label) {
  if (isSymlink(dirPath)) {
    throw new AssistiveQualificationError(`${label} must not be a symbolic link`);
  }
  if (pathExistsFollowingSymlinks(dirPath)) {
    requireOwnerDirectory(dirPath, label);
  } else {
    mkdirSync(dirPath, {mode: 0o700});
    requireOwnerDirectory(dirPath, label);
  }
  return dirPath;
}

export function prepareOwnerSubdirectory(parent, name) {
  requireOwnerDirectory(parent, 'assistive evidence parent');
  return prepareOwnerDirectory(join(parent, name), `assistive directory ${name}`);
}

export function atomicWriteJson(filePath, document) {
  const parent = dirname(filePath);
  const fileName = basename(filePath);
  requireOwnerDirectory(parent, `parent of ${fileName}`);
  const data = Buffer.from(`${JSON.stringify(sortKeysDeep(document), null, 2)}\n`, 'utf8');
  let fd = null;
  let temporaryPath = null;
  for (let attempt = 0; attempt < 16; attempt += 1) {
    const candidate = join(parent, `.${fileName}.${randomBytes(6).toString('hex')}`);
    try {
      fd = openSync(candidate, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
      temporaryPath = candidate;
      break;
    } catch (error) {
      if (error && error.code === 'EEXIST') {
        continue;
      }
      throw error;
    }
  }
  if (fd === null || temporaryPath === null) {
    throw new AssistiveQualificationError(`could not create staging file for ${fileName}`);
  }
  try {
    fchmodSync(fd, 0o600);
    writeFileSync(fd, data);
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    try {
      linkSync(temporaryPath, filePath);
    } catch (error) {
      if (error && error.code === 'EEXIST') {
        throw new AssistiveQualificationError(`${fileName} already exists`, {cause: error});
      }
      throw error;
    }
    unlinkSync(temporaryPath);
  } catch (error) {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore cleanup close errors.
      }
    }
    rmSync(temporaryPath, {force: true});
    throw error;
  }
}

export function exclusiveReservation(parent, name, callback) {
  requireOwnerDirectory(parent, 'reservation parent');
  const reservation = join(parent, `.${name}.lock`);
  const flags =
    constants.O_WRONLY
    | constants.O_CREAT
    | constants.O_EXCL
    | (constants.O_NOFOLLOW ?? 0);
  let fd;
  try {
    fd = openSync(reservation, flags, 0o600);
    closeSync(fd);
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      throw new AssistiveQualificationError(
        `assistive operation ${name} is already in progress`,
        {cause: error},
      );
    }
    throw error;
  }
  const release = () => {
    rmSync(reservation, {force: true});
  };
  let result;
  try {
    result = callback();
  } catch (error) {
    release();
    throw error;
  }
  if (result && typeof result.then === 'function') {
    return result.finally(release);
  }
  release();
  return result;
}

export function validateNoContentKeys(value, label) {
  if (isPlainObject(value)) {
    for (const [key, child] of Object.entries(value)) {
      if (FORBIDDEN_CONTENT_KEYS.has(key)) {
        throw new AssistiveQualificationError(
          `${label} contains forbidden content key ${key}`,
        );
      }
      validateNoContentKeys(child, label);
    }
  } else if (Array.isArray(value)) {
    for (const child of value) {
      validateNoContentKeys(child, label);
    }
  }
}

export function releaseIdentity(value, label = 'release') {
  const root = exactObject(value, label, ['version', 'build', 'commit']);
  try {
    return {
      version: releaseReliability.safeString(
        root.version,
        `${label}.version`,
        releaseReliability.VERSION_PATTERN,
      ),
      build: releaseReliability.safeString(
        root.build,
        `${label}.build`,
        releaseReliability.BUILD_PATTERN,
      ),
      commit: releaseReliability.safeString(
        root.commit,
        `${label}.commit`,
        releaseReliability.COMMIT_PATTERN,
      ),
    };
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new AssistiveQualificationError(error.message, {cause: error});
    }
    throw error;
  }
}

export function validateAppIdentity(value, label = 'app') {
  const root = exactObject(value, label, [
    'bundleIdentifier',
    'executableSHA256',
    'infoPlistSHA256',
    'codeResourcesSHA256',
    'signingKind',
    'signingTeamScopeSHA256',
  ]);
  if (root.bundleIdentifier !== QUALIFICATION_BUNDLE_ID) {
    throw new AssistiveQualificationError(`${label}.bundleIdentifier is invalid`);
  }
  for (const key of [
    'executableSHA256',
    'infoPlistSHA256',
    'codeResourcesSHA256',
    'signingTeamScopeSHA256',
  ]) {
    exactDigest(root[key], `${label}.${key}`);
  }
  if (root.signingKind !== 'developer-id') {
    throw new AssistiveQualificationError(`${label}.signingKind is invalid`);
  }
  return root;
}

export function validateOs(value, label = 'os') {
  const root = exactObject(value, label, [
    'major',
    'minor',
    'patch',
    'build',
    'architecture',
  ]);
  for (const key of ['major', 'minor', 'patch']) {
    exactInteger(root[key], `${label}.${key}`);
  }
  exactString(root.build, `${label}.build`, OS_BUILD_PATTERN);
  if (root.architecture !== 'arm64') {
    throw new AssistiveQualificationError(
      `${label}.architecture must be arm64 for Portavoz 1.0`,
    );
  }
  return root;
}

export function validateContract(document) {
  const root = exactObject(document, 'assistive contract', [
    'schemaVersion',
    'kind',
    'scope',
    'candidateScope',
    'app',
    'platforms',
    'technologies',
    'locales',
    'launch',
    'checkpoints',
    'limits',
  ]);
  if (exactInteger(root.schemaVersion, 'contract.schemaVersion') !== 1) {
    throw new AssistiveQualificationError('contract.schemaVersion must be 1');
  }
  if (root.kind !== 'assistive-technology-qualification-contract') {
    throw new AssistiveQualificationError('contract.kind is invalid');
  }
  if (root.scope !== 'assistive-technology') {
    throw new AssistiveQualificationError('contract.scope is invalid');
  }
  if (root.candidateScope !== 'candidate-automation') {
    throw new AssistiveQualificationError('contract.candidateScope is invalid');
  }

  const app = exactObject(root.app, 'contract.app', [
    'bundleIdentifier',
    'displayName',
    'forbiddenPath',
    'requireDeveloperID',
  ]);
  if (
    !deepEqual(app, {
      bundleIdentifier: QUALIFICATION_BUNDLE_ID,
      displayName: QUALIFICATION_DISPLAY_NAME,
      forbiddenPath: FORBIDDEN_RELEASE_APP,
      requireDeveloperID: true,
    })
  ) {
    throw new AssistiveQualificationError('contract.app is not the Dev qualification app');
  }

  const platforms = root.platforms;
  if (!Array.isArray(platforms) || platforms.length !== EXPECTED_PLATFORMS.length) {
    throw new AssistiveQualificationError(
      'contract.platforms must match the supported platform matrix',
    );
  }
  const observedPlatforms = [];
  for (let index = 0; index < platforms.length; index += 1) {
    const platform = exactObject(platforms[index], `contract.platforms[${index}]`, [
      'id',
      'minimumMajor',
      'maximumMajor',
    ]);
    const identifier = exactString(
      platform.id,
      `contract.platforms[${index}].id`,
      CODE_PATTERN,
    );
    const minimum = exactInteger(
      platform.minimumMajor,
      `contract.platforms[${index}].minimumMajor`,
      {minimum: 1},
    );
    let maximum = platform.maximumMajor;
    if (maximum !== null) {
      maximum = exactInteger(
        maximum,
        `contract.platforms[${index}].maximumMajor`,
        {minimum},
      );
    }
    observedPlatforms.push([identifier, minimum, maximum]);
  }
  if (!deepEqual(observedPlatforms, EXPECTED_PLATFORMS)) {
    throw new AssistiveQualificationError('contract platform matrix is invalid');
  }

  const technologies = root.technologies;
  if (!Array.isArray(technologies) || technologies.length !== 2) {
    throw new AssistiveQualificationError(
      'contract.technologies must contain VoiceOver and Voice Control',
    );
  }
  const expectedProofs = new Set(
    releaseReliability.QUALIFICATION_RECEIPTS['assistive-technology'].proofs,
  );
  const observedProofs = new Set();
  const observedTechnologies = [];
  for (let index = 0; index < technologies.length; index += 1) {
    const technology = exactObject(
      technologies[index],
      `contract.technologies[${index}]`,
      ['id', 'activationAuthority', 'proofs'],
    );
    const identifier = exactString(
      technology.id,
      `contract.technologies[${index}].id`,
      CODE_PATTERN,
    );
    const authority = exactString(
      technology.activationAuthority,
      `contract.technologies[${index}].activationAuthority`,
      CODE_PATTERN,
    );
    const proofs = exactObject(
      technology.proofs,
      `contract.technologies[${index}].proofs`,
      PLATFORM_IDENTIFIERS,
    );
    const normalizedProofs = {};
    for (const [platformIdentifier, proof] of Object.entries(proofs)) {
      normalizedProofs[platformIdentifier] = exactString(
        proof,
        'contract assistive proof',
        CODE_PATTERN,
      );
      observedProofs.add(normalizedProofs[platformIdentifier]);
    }
    observedTechnologies.push([identifier, authority, normalizedProofs]);
  }
  if (!deepEqual(observedTechnologies, EXPECTED_TECHNOLOGIES)) {
    throw new AssistiveQualificationError('contract technology matrix is invalid');
  }
  if (
    observedProofs.size !== expectedProofs.size
    || [...observedProofs].some((item) => !expectedProofs.has(item))
  ) {
    throw new AssistiveQualificationError(
      'contract assistive proofs differ from the release ledger',
    );
  }

  const locales = root.locales;
  if (!Array.isArray(locales) || locales.length !== EXPECTED_LOCALES.length) {
    throw new AssistiveQualificationError('contract.locales must be English only');
  }
  const localePairs = [];
  for (let index = 0; index < locales.length; index += 1) {
    const locale = exactObject(locales[index], `contract.locales[${index}]`, [
      'id',
      'appleLocale',
    ]);
    localePairs.push([locale.id, locale.appleLocale]);
  }
  if (!deepEqual(localePairs, EXPECTED_LOCALES)) {
    throw new AssistiveQualificationError('contract locales must be exactly EN');
  }

  const launch = exactObject(root.launch, 'contract.launch', [
    'arguments',
    'environmentKeys',
  ]);
  const expectedArguments = [
    '-NSTreatUnknownArgumentsAsOpen',
    'NO',
    '-ApplePersistenceIgnoreState',
    'YES',
    '-use-temp-store',
    '-reset-app-language',
    '-seed-demo',
    '-seed-duplicate-skill-proposals',
    '-seed-skill-waiting',
    '-simulate-interview-assist',
  ];
  if (!deepEqual(launch.arguments, expectedArguments)) {
    throw new AssistiveQualificationError('contract launch arguments are not frozen');
  }
  const expectedEnvironment = [
    'PORTAVOZ_AUDIO_ROOT',
    'PORTAVOZ_UI_TEST_DATABASE_PATH',
    'PORTAVOZ_UI_TEST_DEFAULTS',
    'PORTAVOZ_UI_TEST_SEED_READY_PATH',
    'TMPDIR',
  ];
  if (!deepEqual(launch.environmentKeys, expectedEnvironment)) {
    throw new AssistiveQualificationError('contract launch environment is not frozen');
  }

  const checkpoints = root.checkpoints;
  if (!Array.isArray(checkpoints) || checkpoints.length < 1) {
    throw new AssistiveQualificationError('contract.checkpoints must be nonempty');
  }
  const sequences = [];
  const identifiers = new Set();
  const selectors = new Set();
  for (let index = 0; index < checkpoints.length; index += 1) {
    const checkpoint = exactObject(
      checkpoints[index],
      `contract.checkpoints[${index}]`,
      ['id', 'sequence', 'automationSelectors'],
    );
    const identifier = exactString(
      checkpoint.id,
      `contract.checkpoints[${index}].id`,
      CODE_PATTERN,
    );
    if (identifiers.has(identifier)) {
      throw new AssistiveQualificationError('contract repeats a checkpoint');
    }
    identifiers.add(identifier);
    sequences.push(
      exactInteger(
        checkpoint.sequence,
        `contract.checkpoints[${index}].sequence`,
        {minimum: 1},
      ),
    );
    const rawSelectors = checkpoint.automationSelectors;
    if (!Array.isArray(rawSelectors) || rawSelectors.length === 0) {
      throw new AssistiveQualificationError(
        `contract checkpoint ${identifier} lacks automation evidence`,
      );
    }
    for (const rawSelector of rawSelectors) {
      const selector = exactString(
        rawSelector,
        `contract checkpoint ${identifier} selector`,
        SELECTOR_PATTERN,
      );
      if (selectors.has(selector)) {
        throw new AssistiveQualificationError(
          `contract repeats automation selector ${selector}`,
        );
      }
      selectors.add(selector);
    }
  }
  const expectedSequences = Array.from({length: checkpoints.length}, (_, index) => index + 1);
  if (!deepEqual(sequences, expectedSequences)) {
    throw new AssistiveQualificationError(
      'contract checkpoint sequence must be contiguous and ordered',
    );
  }
  const observedCheckpoints = checkpoints.map((checkpoint) => [
    checkpoint.id,
    checkpoint.automationSelectors,
  ]);
  if (!deepEqual(observedCheckpoints, EXPECTED_CHECKPOINTS)) {
    throw new AssistiveQualificationError(
      'contract checkpoints differ from the fixed assistive journey',
    );
  }

  const limits = exactObject(root.limits, 'contract.limits', [
    'seedReadyTimeoutSeconds',
    'processExitTimeoutSeconds',
    'maximumReceiptBytes',
  ]);
  const seedTimeout = exactInteger(
    limits.seedReadyTimeoutSeconds,
    'contract.limits.seedReadyTimeoutSeconds',
    {minimum: 15},
  );
  const exitTimeout = exactInteger(
    limits.processExitTimeoutSeconds,
    'contract.limits.processExitTimeoutSeconds',
    {minimum: 5},
  );
  const maximumBytes = exactInteger(
    limits.maximumReceiptBytes,
    'contract.limits.maximumReceiptBytes',
    {minimum: 4096},
  );
  if (seedTimeout > 300 || exitTimeout > 60 || maximumBytes > 256 * 1024) {
    throw new AssistiveQualificationError('contract limits are not bounded');
  }
  return root;
}

export function loadContract(contractPath = DEFAULT_CONTRACT) {
  const document = loadJson(contractPath, 'assistive contract');
  const contract = validateContract(document);
  return [contract, sha256Bytes(canonicalJson(document))];
}

export function platformCatalog(contract) {
  return Object.fromEntries(contract.platforms.map((item) => [item.id, item]));
}

export function technologyCatalog(contract) {
  return Object.fromEntries(contract.technologies.map((item) => [item.id, item]));
}

export function localeCatalog(contract) {
  return Object.fromEntries(contract.locales.map((item) => [item.id, item]));
}

export function checkpointCatalog(contract) {
  return Object.fromEntries(contract.checkpoints.map((item) => [item.id, item]));
}

export function platformForMajor(contract, major) {
  const matches = [];
  for (const [identifier, descriptor] of Object.entries(platformCatalog(contract))) {
    const maximum = descriptor.maximumMajor;
    if (major >= descriptor.minimumMajor && (maximum === null || major <= maximum)) {
      matches.push(identifier);
    }
  }
  if (matches.length !== 1) {
    throw new AssistiveQualificationError(
      'host must run physical macOS Tahoe or newer (macOS 26+)',
    );
  }
  return matches[0];
}

export function proofFor(contract, technology, platformIdentifier) {
  const descriptor = technologyCatalog(contract)[technology];
  if (!descriptor) {
    throw new AssistiveQualificationError('technology is not in the contract');
  }
  return descriptor.proofs[platformIdentifier];
}

export function validateCandidateReceipt(receiptPath) {
  requireOwnerFile(receiptPath, 'candidate qualification receipt');
  const document = loadJson(receiptPath, 'candidate qualification receipt', {
    integersOnly: false,
  });
  let receipt;
  let release;
  let scope;
  let proofs;
  try {
    [receipt, release, scope, proofs] =
      releaseReliability.validateQualificationReceipt(
        document,
        'candidate qualification receipt',
      );
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new AssistiveQualificationError(error.message, {cause: error});
    }
    throw error;
  }
  if (scope !== 'candidate-automation') {
    throw new AssistiveQualificationError(
      'assistive qualification requires candidate-automation evidence',
    );
  }
  if (Object.values(proofs).some((state) => state !== 'pass')) {
    throw new AssistiveQualificationError(
      'candidate qualification receipt must pass every proof',
    );
  }
  return [receipt, releaseIdentity(release, 'candidate release')];
}

export function requireExactCheckout(commit, {runner = defaultRunCommand} = {}) {
  const head = runner(['git', 'rev-parse', 'HEAD'], {
    cwd: ROOT,
    timeout: 60,
  }).stdout.trim();
  if (head !== commit) {
    throw new AssistiveQualificationError('checked-out Git commit differs');
  }
  const statusOutput = runner(
    ['git', 'status', '--porcelain', '--untracked-files=all'],
    {
      cwd: ROOT,
      timeout: 60,
    },
  ).stdout;
  if (statusOutput) {
    throw new AssistiveQualificationError(
      'assistive qualification requires a clean exact checkout',
    );
  }
}

function parsePlistElement(node) {
  switch (node.localName) {
    case 'dict': {
      const result = {};
      const children = node.children;
      if (children.length % 2 !== 0) {
        throw new Error('plist dict has odd child count');
      }
      for (let index = 0; index < children.length; index += 2) {
        const keyNode = children[index];
        if (keyNode.localName !== 'key') {
          throw new Error(`expected <key> in plist dict, got <${keyNode.localName}>`);
        }
        result[keyNode.text] = parsePlistElement(children[index + 1]);
      }
      return result;
    }
    case 'array':
      return node.children.map((child) => parsePlistElement(child));
    case 'string':
    case 'date':
      return node.text;
    case 'integer': {
      const parsed = Number.parseInt(node.text.trim(), 10);
      if (Number.isNaN(parsed)) {
        throw new Error('invalid plist integer');
      }
      return parsed;
    }
    case 'real': {
      const parsed = Number.parseFloat(node.text.trim());
      if (Number.isNaN(parsed)) {
        throw new Error('invalid plist real');
      }
      return parsed;
    }
    case 'true':
      return true;
    case 'false':
      return false;
    case 'data':
      return Buffer.from(node.text.replace(/\s+/g, ''), 'base64');
    default:
      throw new Error(`unsupported plist element <${node.localName}>`);
  }
}

function readInfoPlist(infoPath, runner) {
  let rawBytes;
  try {
    rawBytes = readFileSync(infoPath);
  } catch (error) {
    throw new AssistiveQualificationError('candidate Info.plist is invalid', {cause: error});
  }
  if (rawBytes.subarray(0, 8).toString('ascii') === 'bplist00') {
    try {
      const converted = runner(['/usr/bin/plutil', '-convert', 'json', '-o', '-', infoPath], {
        timeout: 15,
      });
      const parsed = JSON.parse(converted.stdout);
      if (!isPlainObject(parsed)) {
        throw new Error('binary plist root is not an object');
      }
      return parsed;
    } catch (error) {
      throw new AssistiveQualificationError('candidate Info.plist is invalid', {cause: error});
    }
  }
  try {
    const text = new TextDecoder('utf-8', {fatal: true}).decode(rawBytes);
    const document = parseXml(text);
    if (document.localName !== 'plist' || document.children.length !== 1) {
      throw new Error('unexpected plist root');
    }
    const parsed = parsePlistElement(document.children[0]);
    if (!isPlainObject(parsed)) {
      throw new Error('plist root is not a dict');
    }
    return parsed;
  } catch (error) {
    throw new AssistiveQualificationError('candidate Info.plist is invalid', {cause: error});
  }
}

export function inspectCandidateApp(app, runNonce, {runner = defaultRunCommand} = {}) {
  const appPath = String(app);
  if (!isAbsolute(appPath) || isSymlink(appPath)) {
    throw new AssistiveQualificationError('candidate app must be an absolute real path');
  }
  const resolved = resolvePathNonStrict(appPath);
  if (resolved === resolvePathNonStrict(FORBIDDEN_RELEASE_APP)) {
    throw new AssistiveQualificationError(
      'assistive qualification must never inspect /Applications/Portavoz.app',
    );
  }
  const appStat = pathLstat(resolved);
  if (!appStat || !appStat.isDirectory() || extname(resolved) !== '.app') {
    throw new AssistiveQualificationError('candidate app must be an app bundle');
  }
  const infoPath = join(resolved, 'Contents', 'Info.plist');
  const codeResources = join(resolved, 'Contents', '_CodeSignature', 'CodeResources');
  for (const [target, label] of [
    [infoPath, 'candidate Info.plist'],
    [codeResources, 'candidate CodeResources'],
  ]) {
    const st = pathLstat(target);
    if (!st || st.isSymbolicLink() || !st.isFile()) {
      throw new AssistiveQualificationError(`${label} is invalid`);
    }
  }
  const info = readInfoPlist(infoPath, runner);
  const expectedInfo = {
    CFBundleIdentifier: QUALIFICATION_BUNDLE_ID,
    CFBundleDisplayName: QUALIFICATION_DISPLAY_NAME,
    CFBundleName: QUALIFICATION_DISPLAY_NAME,
  };
  for (const [key, expected] of Object.entries(expectedInfo)) {
    if (info[key] !== expected) {
      throw new AssistiveQualificationError(`candidate app has invalid ${key}`);
    }
  }
  const release = releaseIdentity(
    {
      version: info.CFBundleShortVersionString,
      build: info.CFBundleVersion,
      commit: info.PortavozSourceCommit,
    },
    'candidate app release',
  );
  const executableName = exactString(
    info.CFBundleExecutable,
    'candidate CFBundleExecutable',
  );
  const executable = join(resolved, 'Contents', 'MacOS', executableName);
  const executableStat = pathLstat(executable);
  if (!executableStat || executableStat.isSymbolicLink() || !executableStat.isFile()) {
    throw new AssistiveQualificationError('candidate executable is invalid');
  }

  runner(
    ['codesign', '--verify', '--deep', '--strict', '--verbose=2', resolved],
    {check: true, timeout: 120},
  );
  const details = runner(
    ['codesign', '-dvvv', '--verbose=4', resolved],
    {check: true, timeout: 120},
  );
  const signatureText = `${details.stdout}\n${details.stderr}`;
  const lines = signatureText.split(/\r?\n/);
  const authorities = lines
    .filter((line) => line.startsWith('Authority='))
    .map((line) => line.slice('Authority='.length));
  if (!authorities.some((value) => value.startsWith('Developer ID Application:'))) {
    throw new AssistiveQualificationError(
      'candidate app must carry a real Developer ID Application signature',
    );
  }
  const teamLines = lines
    .filter((line) => line.startsWith('TeamIdentifier='))
    .map((line) => line.slice('TeamIdentifier='.length));
  if (teamLines.length !== 1 || !TEAM_PATTERN.test(teamLines[0])) {
    throw new AssistiveQualificationError('candidate signing team is unavailable');
  }
  const teamScope = sha256Bytes(Buffer.from(`${runNonce}:${teamLines[0]}`, 'utf8'));
  const appIdentity = {
    bundleIdentifier: QUALIFICATION_BUNDLE_ID,
    executableSHA256: sha256File(executable),
    infoPlistSHA256: sha256File(infoPath),
    codeResourcesSHA256: sha256File(codeResources),
    signingKind: 'developer-id',
    signingTeamScopeSHA256: teamScope,
  };
  validateAppIdentity(appIdentity, 'candidate app');
  return {
    path: resolved,
    executable,
    release,
    identity: appIdentity,
  };
}

function commandText(commandArgs, label, {runner = defaultRunCommand, env = process.env} = {}) {
  const result = runner(commandArgs, {
    check: true,
    env: {...env, LC_ALL: 'C', LANG: 'C'},
    timeout: 15,
  });
  return exactString(result.stdout.trim(), label, null, {maximum: 512});
}

export function currentSystemObservation(runNonce, {runner = defaultRunCommand, env = process.env} = {}) {
  const productVersion = commandText(
    ['/usr/bin/sw_vers', '-productVersion'],
    'macOS product version',
    {runner, env},
  );
  const parts = productVersion.split('.');
  if (parts.length < 2 || parts.length > 3 || parts.some((part) => !/^\d+$/.test(part))) {
    throw new AssistiveQualificationError('macOS product version is invalid');
  }
  const major = Number.parseInt(parts[0], 10);
  const minor = Number.parseInt(parts[1], 10);
  const patch = parts.length === 3 ? Number.parseInt(parts[2], 10) : 0;
  const build = commandText(
    ['/usr/bin/sw_vers', '-buildVersion'],
    'macOS build version',
    {runner, env},
  );
  exactString(build, 'macOS build version', OS_BUILD_PATTERN);
  const architecture = commandText(
    ['/usr/bin/uname', '-m'],
    'host architecture',
    {runner, env},
  );
  if (architecture !== 'arm64') {
    throw new AssistiveQualificationError(
      'assistive qualification requires Apple Silicon',
    );
  }
  const ioregResult = runner(
    ['/usr/sbin/ioreg', '-rd1', '-c', 'IOPlatformExpertDevice'],
    {
      check: true,
      env: {...env, LC_ALL: 'C', LANG: 'C'},
      timeout: 15,
    },
  );
  const ioreg = ioregResult.stdout;
  if (!ioreg || Buffer.byteLength(ioreg, 'utf8') > 64 * 1024) {
    throw new AssistiveQualificationError('platform registry output is invalid');
  }
  const match = ioreg.match(/"IOPlatformUUID"\s*=\s*"([0-9A-Fa-f-]{36})"/);
  if (!match) {
    throw new AssistiveQualificationError('Mac host scope is unavailable');
  }
  const rawUuid = match[1].toLowerCase();
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(rawUuid)) {
    throw new AssistiveQualificationError('Mac host scope is invalid');
  }
  const observation = {
    hostScopeSHA256: sha256Bytes(Buffer.from(`${runNonce}:${rawUuid}`, 'utf8')),
    os: {
      major,
      minor,
      patch,
      build,
      architecture,
    },
  };
  exactDigest(observation.hostScopeSHA256, 'host scope');
  validateOs(observation.os);
  return observation;
}

export function voiceoverEnabled({runner = defaultRunCommand} = {}) {
  const script =
    'ObjC.import("AppKit"); '
    + '$.NSWorkspace.sharedWorkspace.isVoiceOverEnabled ? "enabled" : "disabled"';
  const result = runner(
    ['/usr/bin/osascript', '-l', 'JavaScript', '-e', script],
    {check: true, timeout: 15},
  );
  const state = result.stdout.trim();
  if (state !== 'enabled' && state !== 'disabled') {
    throw new AssistiveQualificationError('VoiceOver state probe returned invalid output');
  }
  return state === 'enabled';
}

export function requireTechnologyActive(
  technology,
  confirmation,
  {voiceoverProbe = voiceoverEnabled} = {},
) {
  if (confirmation !== technology) {
    throw new AssistiveQualificationError(
      `${technology} requires --confirm-technology-active ${technology}`,
    );
  }
  if (technology === 'voiceover') {
    if (!voiceoverProbe()) {
      throw new AssistiveQualificationError(
        'NSWorkspace reports that VoiceOver is not running',
      );
    }
    return {
      authority: 'nsworkspace-and-human',
      systemObserved: true,
    };
  }
  if (technology === 'voice-control') {
    return {
      authority: 'human-observed',
      systemObserved: null,
    };
  }
  throw new AssistiveQualificationError('technology is not in the contract');
}

export function validateActivation(value, technology, label) {
  const root = exactObject(value, label, ['authority', 'systemObserved']);
  if (technology === 'voiceover') {
    if (!deepEqual(root, {authority: 'nsworkspace-and-human', systemObserved: true})) {
      throw new AssistiveQualificationError(`${label} is invalid for VoiceOver`);
    }
  } else if (technology === 'voice-control') {
    if (!deepEqual(root, {authority: 'human-observed', systemObserved: null})) {
      throw new AssistiveQualificationError(`${label} is invalid for Voice Control`);
    }
  } else {
    throw new AssistiveQualificationError(`${label} names an unknown technology`);
  }
  return root;
}

export function validateRunManifest(document) {
  const root = exactObject(document, 'assistive run', [
    'schemaVersion',
    'kind',
    'runID',
    'createdAt',
    'release',
    'contractSHA256',
    'candidateReceiptSHA256',
    'app',
    'runNonce',
  ]);
  if (exactInteger(root.schemaVersion, 'run.schemaVersion') !== RUN_SCHEMA_VERSION) {
    throw new AssistiveQualificationError('run.schemaVersion is invalid');
  }
  if (root.kind !== 'assistive-technology-qualification-run') {
    throw new AssistiveQualificationError('run.kind is invalid');
  }
  exactUuid(root.runID, 'run.runID');
  validateTimestamp(root.createdAt, 'run.createdAt');
  root.release = releaseIdentity(root.release, 'run.release');
  exactDigest(root.contractSHA256, 'run.contractSHA256');
  exactDigest(root.candidateReceiptSHA256, 'run.candidateReceiptSHA256');
  root.app = validateAppIdentity(root.app, 'run.app');
  exactDigest(root.runNonce, 'run.runNonce');
  validateNoContentKeys(root, 'assistive run');
  return root;
}

export function validateCellManifest(
  document,
  {manifest, contract, label = 'assistive cell'},
) {
  const root = exactObject(document, label, [
    'schemaVersion',
    'kind',
    'createdAt',
    'runID',
    'proof',
    'technology',
    'platform',
    'release',
    'contractSHA256',
    'candidateReceiptSHA256',
    'app',
    'cellNonce',
    'hostScopeSHA256',
    'os',
  ]);
  if (exactInteger(root.schemaVersion, `${label}.schemaVersion`) !== 1) {
    throw new AssistiveQualificationError(`${label}.schemaVersion is invalid`);
  }
  if (root.kind !== 'assistive-technology-cell') {
    throw new AssistiveQualificationError(`${label}.kind is invalid`);
  }
  validateTimestamp(root.createdAt, `${label}.createdAt`);
  if (root.runID !== manifest.runID) {
    throw new AssistiveQualificationError(`${label}.runID differs`);
  }
  const technology = exactString(root.technology, `${label}.technology`, CODE_PATTERN);
  const platformIdentifier = exactString(root.platform, `${label}.platform`, CODE_PATTERN);
  const expectedProof = proofFor(contract, technology, platformIdentifier);
  if (root.proof !== expectedProof) {
    throw new AssistiveQualificationError(`${label}.proof differs`);
  }
  if (!deepEqual(releaseIdentity(root.release, `${label}.release`), manifest.release)) {
    throw new AssistiveQualificationError(`${label}.release differs`);
  }
  if (root.contractSHA256 !== manifest.contractSHA256) {
    throw new AssistiveQualificationError(`${label}.contractSHA256 differs`);
  }
  if (root.candidateReceiptSHA256 !== manifest.candidateReceiptSHA256) {
    throw new AssistiveQualificationError(`${label}.candidate receipt differs`);
  }
  if (!deepEqual(validateAppIdentity(root.app, `${label}.app`), manifest.app)) {
    throw new AssistiveQualificationError(`${label}.app differs`);
  }
  exactUuid(root.cellNonce, `${label}.cellNonce`);
  exactDigest(root.hostScopeSHA256, `${label}.hostScopeSHA256`);
  const operatingSystem = validateOs(root.os, `${label}.os`);
  if (platformForMajor(contract, operatingSystem.major) !== platformIdentifier) {
    throw new AssistiveQualificationError(`${label}.platform differs from macOS`);
  }
  validateNoContentKeys(root, label);
  return root;
}

export function validateSession(
  document,
  {manifest, cell, contract, label},
) {
  const root = exactObject(document, label, [
    'schemaVersion',
    'kind',
    'startedAt',
    'runID',
    'proof',
    'technology',
    'platform',
    'locale',
    'release',
    'contractSHA256',
    'candidateReceiptSHA256',
    'app',
    'cellNonce',
    'processNonce',
    'processID',
    'processStarted',
    'seedReadySHA256',
    'activation',
  ]);
  if (exactInteger(root.schemaVersion, `${label}.schemaVersion`) !== 1) {
    throw new AssistiveQualificationError(`${label}.schemaVersion is invalid`);
  }
  if (root.kind !== 'assistive-technology-locale-session') {
    throw new AssistiveQualificationError(`${label}.kind is invalid`);
  }
  validateTimestamp(root.startedAt, `${label}.startedAt`);
  for (const key of ['runID', 'proof', 'technology', 'platform', 'cellNonce']) {
    if (root[key] !== cell[key]) {
      throw new AssistiveQualificationError(`${label}.${key} differs`);
    }
  }
  const locale = exactString(root.locale, `${label}.locale`, LOCALE_PATTERN);
  if (!Object.prototype.hasOwnProperty.call(localeCatalog(contract), locale)) {
    throw new AssistiveQualificationError(`${label}.locale is invalid`);
  }
  if (!deepEqual(releaseIdentity(root.release, `${label}.release`), manifest.release)) {
    throw new AssistiveQualificationError(`${label}.release differs`);
  }
  if (root.contractSHA256 !== manifest.contractSHA256) {
    throw new AssistiveQualificationError(`${label}.contract differs`);
  }
  if (root.candidateReceiptSHA256 !== manifest.candidateReceiptSHA256) {
    throw new AssistiveQualificationError(`${label}.candidate receipt differs`);
  }
  if (!deepEqual(validateAppIdentity(root.app, `${label}.app`), manifest.app)) {
    throw new AssistiveQualificationError(`${label}.app differs`);
  }
  exactUuid(root.processNonce, `${label}.processNonce`);
  exactInteger(root.processID, `${label}.processID`, {minimum: 1});
  exactString(root.processStarted, `${label}.processStarted`, null, {maximum: 80});
  exactDigest(root.seedReadySHA256, `${label}.seedReadySHA256`);
  validateActivation(root.activation, cell.technology, `${label}.activation`);
  validateNoContentKeys(root, label);
  return root;
}

export function validateObservation(
  document,
  {manifest, cell, session, contract, label},
) {
  const root = exactObject(document, label, [
    'schemaVersion',
    'kind',
    'collectedAt',
    'runID',
    'proof',
    'technology',
    'platform',
    'locale',
    'checkpoint',
    'sequence',
    'state',
    'observationAuthority',
    'release',
    'contractSHA256',
    'candidateReceiptSHA256',
    'app',
    'cellNonce',
    'processNonce',
    'hostScopeSHA256',
    'os',
    'predecessorSHA256',
  ]);
  if (exactInteger(root.schemaVersion, `${label}.schemaVersion`) !== 1) {
    throw new AssistiveQualificationError(`${label}.schemaVersion is invalid`);
  }
  if (root.kind !== 'assistive-technology-observation') {
    throw new AssistiveQualificationError(`${label}.kind is invalid`);
  }
  validateTimestamp(root.collectedAt, `${label}.collectedAt`);
  for (const key of [
    'runID',
    'proof',
    'technology',
    'platform',
    'cellNonce',
    'hostScopeSHA256',
  ]) {
    if (root[key] !== cell[key]) {
      throw new AssistiveQualificationError(`${label}.${key} differs`);
    }
  }
  if (root.locale !== session.locale) {
    throw new AssistiveQualificationError(`${label}.locale differs`);
  }
  const checkpoint = checkpointCatalog(contract)[root.checkpoint];
  if (!checkpoint) {
    throw new AssistiveQualificationError(`${label}.checkpoint is invalid`);
  }
  if (root.sequence !== checkpoint.sequence) {
    throw new AssistiveQualificationError(`${label}.sequence differs`);
  }
  if (root.state !== 'pass' && root.state !== 'fail') {
    throw new AssistiveQualificationError(`${label}.state is invalid`);
  }
  const expectedAuthority = technologyCatalog(contract)[cell.technology].activationAuthority;
  if (root.observationAuthority !== expectedAuthority) {
    throw new AssistiveQualificationError(`${label}.observationAuthority is invalid`);
  }
  if (!deepEqual(releaseIdentity(root.release, `${label}.release`), manifest.release)) {
    throw new AssistiveQualificationError(`${label}.release differs`);
  }
  if (root.contractSHA256 !== manifest.contractSHA256) {
    throw new AssistiveQualificationError(`${label}.contract differs`);
  }
  if (root.candidateReceiptSHA256 !== manifest.candidateReceiptSHA256) {
    throw new AssistiveQualificationError(`${label}.candidate receipt differs`);
  }
  if (!deepEqual(validateAppIdentity(root.app, `${label}.app`), manifest.app)) {
    throw new AssistiveQualificationError(`${label}.app differs`);
  }
  if (root.processNonce !== session.processNonce) {
    throw new AssistiveQualificationError(`${label}.processNonce differs`);
  }
  if (!deepEqual(validateOs(root.os, `${label}.os`), cell.os)) {
    throw new AssistiveQualificationError(`${label}.os differs`);
  }
  if (root.predecessorSHA256 !== null) {
    exactDigest(root.predecessorSHA256, `${label}.predecessorSHA256`);
  }
  validateNoContentKeys(root, label);
  return root;
}

export function validateCompletion(
  document,
  {manifest, cell, session, label},
) {
  const root = exactObject(document, label, [
    'schemaVersion',
    'kind',
    'completedAt',
    'runID',
    'proof',
    'technology',
    'platform',
    'locale',
    'release',
    'contractSHA256',
    'candidateReceiptSHA256',
    'app',
    'cellNonce',
    'processNonce',
    'sessionSHA256',
    'lastObservationSHA256',
    'appExited',
  ]);
  if (exactInteger(root.schemaVersion, `${label}.schemaVersion`) !== 1) {
    throw new AssistiveQualificationError(`${label}.schemaVersion is invalid`);
  }
  if (root.kind !== 'assistive-technology-locale-completion') {
    throw new AssistiveQualificationError(`${label}.kind is invalid`);
  }
  validateTimestamp(root.completedAt, `${label}.completedAt`);
  for (const key of ['runID', 'proof', 'technology', 'platform', 'cellNonce']) {
    if (root[key] !== cell[key]) {
      throw new AssistiveQualificationError(`${label}.${key} differs`);
    }
  }
  if (root.locale !== session.locale) {
    throw new AssistiveQualificationError(`${label}.locale differs`);
  }
  if (!deepEqual(releaseIdentity(root.release, `${label}.release`), manifest.release)) {
    throw new AssistiveQualificationError(`${label}.release differs`);
  }
  if (root.contractSHA256 !== manifest.contractSHA256) {
    throw new AssistiveQualificationError(`${label}.contract differs`);
  }
  if (root.candidateReceiptSHA256 !== manifest.candidateReceiptSHA256) {
    throw new AssistiveQualificationError(`${label}.candidate receipt differs`);
  }
  if (!deepEqual(validateAppIdentity(root.app, `${label}.app`), manifest.app)) {
    throw new AssistiveQualificationError(`${label}.app differs`);
  }
  if (root.processNonce !== session.processNonce) {
    throw new AssistiveQualificationError(`${label}.processNonce differs`);
  }
  exactDigest(root.sessionSHA256, `${label}.sessionSHA256`);
  exactDigest(root.lastObservationSHA256, `${label}.lastObservationSHA256`);
  if (exactBoolean(root.appExited, `${label}.appExited`) !== true) {
    throw new AssistiveQualificationError(`${label}.appExited must be true`);
  }
  validateNoContentKeys(root, label);
  return root;
}

export function loadRun(evidenceRoot) {
  requireEvidenceLocation(evidenceRoot);
  requireOwnerDirectory(evidenceRoot, 'assistive evidence root');
  const runPath = join(evidenceRoot, RUN_NAME);
  requireOwnerFile(runPath, 'assistive run');
  const manifest = validateRunManifest(loadJson(runPath, 'assistive run'));
  const [contract, digest] = loadContract();
  if (manifest.contractSHA256 !== digest) {
    throw new AssistiveQualificationError('run contract differs from tracked source');
  }
  return [manifest, contract, digest];
}

export function cellRoot(evidenceRoot, proof) {
  return join(evidenceRoot, 'cells', proof);
}

export function sessionPath(cell, locale) {
  return join(cell, 'sessions', `${locale}.json`);
}

export function receiptPath(cell, locale, sequence, checkpoint) {
  return join(cell, 'receipts', locale, `${String(sequence).padStart(2, '0')}-${checkpoint}.json`);
}

export function completionPath(cell, locale) {
  return join(cell, 'completions', `${locale}.json`);
}

export function runtimePath(cell, locale) {
  return join(cell, `.runtime-${locale}`);
}

export function prepareCellDirectories(evidenceRoot, proof) {
  const cells = prepareOwnerSubdirectory(evidenceRoot, 'cells');
  const cell = prepareOwnerSubdirectory(cells, proof);
  const sessions = prepareOwnerSubdirectory(cell, 'sessions');
  const receipts = prepareOwnerSubdirectory(cell, 'receipts');
  for (const locale of EXPECTED_LOCALE_IDS) {
    prepareOwnerSubdirectory(receipts, locale);
  }
  prepareOwnerSubdirectory(cell, 'completions');
  requireOwnerDirectory(sessions, 'assistive sessions directory');
  return cell;
}

export function ensureAppMatchesManifest(app, manifest, {inspectCandidateAppImpl = inspectCandidateApp} = {}) {
  const appInfo = inspectCandidateAppImpl(app, manifest.runNonce);
  if (!deepEqual(appInfo.release, manifest.release)) {
    throw new AssistiveQualificationError('candidate app release differs from run');
  }
  if (!deepEqual(appInfo.identity, manifest.app)) {
    throw new AssistiveQualificationError('candidate app bits or signature differ from run');
  }
  return appInfo;
}

export function initialize(
  args,
  {
    requireExactCheckoutImpl = requireExactCheckout,
    inspectCandidateAppImpl = inspectCandidateApp,
    stdout = process.stdout,
  } = {},
) {
  const evidenceRoot = normalizedLocalPath(args.evidenceRoot);
  requireEvidenceLocation(evidenceRoot);
  if (pathExistsOrSymlink(evidenceRoot)) {
    const st = pathLstat(evidenceRoot);
    if (!st || st.isSymbolicLink() || !st.isDirectory()) {
      throw new AssistiveQualificationError('evidence root must be a directory');
    }
    if (readdirSync(evidenceRoot).length > 0) {
      throw new AssistiveQualificationError('evidence root must be absent or empty');
    }
    chmodSync(evidenceRoot, 0o700);
  } else {
    mkdirSync(evidenceRoot, {mode: 0o700, recursive: true});
  }
  requireOwnerDirectory(evidenceRoot, 'assistive evidence root');
  const [, contractDigest] = loadContract();
  const candidateReceipt = normalizedLocalPath(args.candidateReceipt);
  const [, candidateRelease] = validateCandidateReceipt(candidateReceipt);
  const requestedRelease = releaseIdentity(
    {
      version: args.version,
      build: args.build,
      commit: args.commit,
    },
    'requested release',
  );
  if (!deepEqual(candidateRelease, requestedRelease)) {
    throw new AssistiveQualificationError(
      'candidate receipt release differs from requested release',
    );
  }
  requireExactCheckoutImpl(requestedRelease.commit);
  const runNonce = randomBytes(32).toString('hex');
  const appInfo = inspectCandidateAppImpl(normalizedLocalPath(args.app), runNonce);
  if (!deepEqual(appInfo.release, requestedRelease)) {
    throw new AssistiveQualificationError(
      'candidate app release differs from requested release',
    );
  }
  const manifest = {
    schemaVersion: RUN_SCHEMA_VERSION,
    kind: 'assistive-technology-qualification-run',
    runID: randomUUID(),
    createdAt: utcNow(),
    release: requestedRelease,
    contractSHA256: contractDigest,
    candidateReceiptSHA256: sha256File(candidateReceipt),
    app: appInfo.identity,
    runNonce,
  };
  validateRunManifest(manifest);
  const manifestPath = join(evidenceRoot, RUN_NAME);
  atomicWriteJson(manifestPath, manifest);
  stdout.write(`Initialized assistive qualification run ${manifest.runID}\n`);
  stdout.write(`Manifest: ${manifestPath}\n`);
  stdout.write('No physical assistive proof has been recorded yet.\n');
}

export function createOrValidateCell(
  evidenceRoot,
  {manifest, contract, technology, system},
) {
  const platformIdentifier = platformForMajor(contract, system.os.major);
  const proof = proofFor(contract, technology, platformIdentifier);
  const cell = prepareCellDirectories(evidenceRoot, proof);
  const cellFile = join(cell, 'cell.json');
  if (pathExistsOrSymlink(cellFile)) {
    requireOwnerFile(cellFile, `assistive cell ${proof}`);
    const document = validateCellManifest(
      loadJson(cellFile, `assistive cell ${proof}`),
      {manifest, contract, label: `assistive cell ${proof}`},
    );
    if (
      document.hostScopeSHA256 !== system.hostScopeSHA256
      || !deepEqual(document.os, system.os)
    ) {
      throw new AssistiveQualificationError(
        'assistive cell moved to another Mac or macOS build',
      );
    }
    return [cell, document];
  }
  const document = {
    schemaVersion: CELL_SCHEMA_VERSION,
    kind: 'assistive-technology-cell',
    createdAt: utcNow(),
    runID: manifest.runID,
    proof,
    technology,
    platform: platformIdentifier,
    release: manifest.release,
    contractSHA256: manifest.contractSHA256,
    candidateReceiptSHA256: manifest.candidateReceiptSHA256,
    app: manifest.app,
    cellNonce: randomUUID(),
    hostScopeSHA256: system.hostScopeSHA256,
    os: system.os,
  };
  validateCellManifest(document, {
    manifest,
    contract,
    label: `assistive cell ${proof}`,
  });
  atomicWriteJson(cellFile, document);
  return [cell, document];
}

// proc_pidpath equivalent: lsof reports the kernel's text mapping; the first one is the
// main executable. ps `comm` is argv[0], which any process can spoof.
export function procPidpath(
  pid,
  {runner = defaultRunCommand, env = process.env, platform = process.platform} = {},
) {
  if (platform !== 'darwin' || !Number.isSafeInteger(pid) || pid <= 0) {
    return null;
  }
  const result = runner(['/usr/sbin/lsof', '-w', '-a', '-p', String(pid), '-d', 'txt', '-Fn'], {
    check: false,
    env: {...env, LC_ALL: 'C', LANG: 'C'},
    timeout: 15,
  });
  if (result.signal === null && result.status === 1 && result.stdout === '' && result.stderr === '') {
    return null;
  }
  const name = result.status === 0 && result.signal === null
    ? result.stdout.split('\n').find((line) => line.startsWith('n'))
    : undefined;
  if (name === undefined || !isAbsolute(name.slice(1))) {
    throw new AssistiveQualificationError('owned app executable lookup failed');
  }
  return name.slice(1);
}

export function processIdentity(
  pid,
  executable,
  {
    procPidpathImpl = procPidpath,
    runner = defaultRunCommand,
    env = process.env,
  } = {},
) {
  const actualPath = procPidpathImpl(pid);
  if (actualPath === null) {
    throw new AssistiveQualificationError('owned app process is not running');
  }
  if (resolvePathNonStrict(actualPath) !== resolvePathNonStrict(executable)) {
    throw new AssistiveQualificationError('owned app PID now names another executable');
  }
  const result = runner(['/bin/ps', '-p', String(pid), '-o', 'lstart='], {
    check: true,
    env: {...env, LC_ALL: 'C', LANG: 'C'},
    timeout: 15,
  });
  return exactString(result.stdout.trim(), 'owned app process start', null, {maximum: 80});
}

export function runningCandidatePids(
  executable,
  {
    runner = defaultRunCommand,
    env = process.env,
    procPidpathImpl = (pid) => procPidpath(pid, {runner, env}),
  } = {},
) {
  const targetExecutable = resolvePathNonStrict(executable);
  const result = runner(['/usr/sbin/lsof', '-w', '-a', '-d', 'txt', '-Fpn', '--', String(executable)], {
    check: false,
    env: {...env, LC_ALL: 'C', LANG: 'C'},
    timeout: 30,
  });
  if (result.signal === null && result.status === 1 && result.stdout === '' && result.stderr === '') {
    return [];
  }
  if (result.status !== 0 || result.signal !== null) {
    throw new AssistiveQualificationError('candidate process lookup failed');
  }
  const matches = [];
  for (const line of result.stdout.split('\n')) {
    if (!/^p\d+$/.test(line)) {
      continue;
    }
    // Another process may map the file without it being its main executable.
    const pid = Number.parseInt(line.slice(1), 10);
    const actual = procPidpathImpl(pid);
    if (actual !== null && resolvePathNonStrict(actual) === targetExecutable) {
      matches.push(pid);
    }
  }
  return matches;
}

export function launchEnvironment(runtime, {env = process.env} = {}) {
  const environment = {};
  for (const [key, value] of Object.entries(env)) {
    if (
      value !== undefined
      && !key.startsWith('PORTAVOZ_')
      && !key.startsWith('TEST_RUNNER_')
      && !key.startsWith('XCTest')
    ) {
      environment[key] = value;
    }
  }
  Object.assign(environment, {
    TMPDIR: `${join(runtime, 'tmp')}/`,
    PORTAVOZ_AUDIO_ROOT: join(runtime, 'audio'),
    PORTAVOZ_UI_TEST_DATABASE_PATH: join(runtime, 'library.sqlite'),
    PORTAVOZ_UI_TEST_DEFAULTS: JSON.stringify({menuBarEnabled: false}),
    PORTAVOZ_UI_TEST_SEED_READY_PATH: join(runtime, 'seed-ready'),
  });
  return environment;
}

export function rejectFailedCell(cell, {manifest, cellDocument, contract}) {
  for (const locale of Object.keys(localeCatalog(contract))) {
    const sessionFile = sessionPath(cell, locale);
    if (!pathExistsFollowingSymlinks(sessionFile)) {
      continue;
    }
    requireOwnerFile(sessionFile, `assistive session ${locale}`);
    const session = validateSession(
      loadJson(sessionFile, `assistive session ${locale}`),
      {manifest, cell: cellDocument, contract, label: `assistive session ${locale}`},
    );
    const [observations] = collectObservations(cell, locale, {
      manifest,
      cellDocument,
      session,
      contract,
      requireComplete: false,
    });
    if (observations.some((item) => item.state === 'fail')) {
      throw new AssistiveQualificationError(
        'a failed observation makes the cell immutable; start a new run',
      );
    }
  }
}

export function launchArguments(contract, locale) {
  const localeValue = localeCatalog(contract)[locale].appleLocale;
  return [
    ...contract.launch.arguments,
    '-AppleLanguages',
    `(${locale})`,
    '-AppleLocale',
    localeValue,
  ];
}

// Signals reach Node only between awaits, so waits reject on SIGINT/SIGTERM and the
// caller's cleanup runs, as Python's KeyboardInterrupt did.
const interruption = {signal: null, waiters: new Set()};

export function interruptibleSleep(ms) {
  if (interruption.signal !== null) {
    return Promise.reject(new AssistiveInterruptedError(interruption.signal));
  }
  return new Promise((resolvePromise, rejectPromise) => {
    const waiter = {
      reject: rejectPromise,
      timer: setTimeout(() => {
        interruption.waiters.delete(waiter);
        resolvePromise();
      }, ms),
    };
    interruption.waiters.add(waiter);
  });
}

export function installInterruptHandlers() {
  const onSignal = (signal) => {
    if (interruption.signal !== null) {
      return;
    }
    interruption.signal = signal;
    for (const waiter of interruption.waiters) {
      clearTimeout(waiter.timer);
      waiter.reject(new AssistiveInterruptedError(signal));
    }
    interruption.waiters.clear();
  };
  process.on('SIGINT', onSignal);
  process.on('SIGTERM', onSignal);
}

const defaultSleep = interruptibleSleep;

function waitForChildExit(child, timeoutMs) {
  if (typeof child.wait === 'function') {
    return Promise.resolve(child.wait(timeoutMs / 1000));
  }
  if (child.exitCode !== null || child.signalCode !== null) {
    return Promise.resolve(child.exitCode);
  }
  return new Promise((resolvePromise, rejectPromise) => {
    const timer = setTimeout(() => {
      child.off('exit', onExit);
      rejectPromise(new CommandError('timed out waiting for candidate process exit', {timedOut: true}));
    }, timeoutMs);
    const onExit = (code) => {
      clearTimeout(timer);
      resolvePromise(code);
    };
    child.once('exit', onExit);
  });
}

function isChildRunning(child) {
  if (typeof child.poll === 'function') {
    return child.poll() === null;
  }
  return child.exitCode === null && child.signalCode === null;
}

export async function terminateOwnedProcess(
  pid,
  executable,
  processStarted,
  timeout,
  {
    processIdentityImpl = processIdentity,
    procPidpathImpl = procPidpath,
    killProcess = (targetPid, sig) => process.kill(targetPid, sig),
    sleep = defaultSleep,
  } = {},
) {
  if (processIdentityImpl(pid, executable) !== processStarted) {
    throw new AssistiveQualificationError('owned app process identity changed');
  }
  killProcess(pid, 'SIGTERM');
  const deadline = Date.now() + timeout * 1000;
  while (Date.now() < deadline) {
    if (procPidpathImpl(pid) === null) {
      return;
    }
    await sleep(100);
  }
  throw new AssistiveQualificationError(
    'owned app did not exit after a graceful termination request',
  );
}

function defaultSpawnCandidate(command, {env, logFd}) {
  const child = spawn(command[0], command.slice(1), {
    env,
    stdio: ['ignore', logFd, logFd],
    detached: true,
  });
  child.on('error', () => {
    // Handled via spawnError listener or exit check.
  });
  return child;
}

export async function startLocale(
  args,
  {
    loadRunImpl = loadRun,
    requireExactCheckoutImpl = requireExactCheckout,
    ensureAppMatchesManifestImpl = ensureAppMatchesManifest,
    currentSystemObservationImpl = currentSystemObservation,
    requireTechnologyActiveImpl = requireTechnologyActive,
    runningCandidatePidsImpl = runningCandidatePids,
    processIdentityImpl = processIdentity,
    spawnProcess = defaultSpawnCandidate,
    killProcess = (targetPid, sig) => process.kill(targetPid, sig),
    sleep = defaultSleep,
    env = process.env,
    stdout = process.stdout,
  } = {},
) {
  const evidenceRoot = normalizedLocalPath(args.evidenceRoot);
  const [manifest, contract] = loadRunImpl(evidenceRoot);
  requireExactCheckoutImpl(manifest.release.commit);
  const technology = exactString(args.technology, 'technology', CODE_PATTERN);
  if (!Object.prototype.hasOwnProperty.call(technologyCatalog(contract), technology)) {
    throw new AssistiveQualificationError('technology is not in the contract');
  }
  const locale = exactString(args.locale, 'locale', LOCALE_PATTERN);
  if (!Object.prototype.hasOwnProperty.call(localeCatalog(contract), locale)) {
    throw new AssistiveQualificationError('locale is not in the contract');
  }
  const appInfo = ensureAppMatchesManifestImpl(normalizedLocalPath(args.app), manifest);
  const system = currentSystemObservationImpl(manifest.runNonce);
  let activation = requireTechnologyActiveImpl(technology, args.confirmTechnologyActive);
  const [cell, cellDocument] = exclusiveReservation(evidenceRoot, 'cell-setup', () =>
    createOrValidateCell(evidenceRoot, {manifest, contract, technology, system}),
  );
  rejectFailedCell(cell, {manifest, cellDocument, contract});
  const localeOrder = Object.keys(localeCatalog(contract));
  for (const priorLocale of localeOrder.slice(0, localeOrder.indexOf(locale))) {
    try {
      collectCompletedLocale(cell, priorLocale, {manifest, cellDocument, contract});
    } catch (error) {
      if (error instanceof AssistiveQualificationError) {
        throw new AssistiveQualificationError(
          `locale ${locale} requires completed locale ${priorLocale}`,
          {cause: error},
        );
      }
      throw error;
    }
  }
  const sessionOutput = sessionPath(cell, locale);
  const completionOutput = completionPath(cell, locale);
  if (pathExistsFollowingSymlinks(sessionOutput) || pathExistsFollowingSymlinks(completionOutput)) {
    throw new AssistiveQualificationError(
      'locale already started; failed observations require a new run',
    );
  }
  const receipts = join(cell, 'receipts', locale);
  if (readdirSync(receipts).length > 0) {
    throw new AssistiveQualificationError('locale has unexpected existing observations');
  }
  const runtime = runtimePath(cell, locale);
  await exclusiveReservation(evidenceRoot, 'start-locale', async () => {
    if (pathExistsFollowingSymlinks(sessionOutput) || pathExistsFollowingSymlinks(completionOutput)) {
      throw new AssistiveQualificationError(
        'locale already started; failed observations require a new run',
      );
    }
    if (readdirSync(receipts).length > 0) {
      throw new AssistiveQualificationError('locale has unexpected existing observations');
    }
    if (runningCandidatePidsImpl(appInfo.executable).length > 0) {
      throw new AssistiveQualificationError(
        'the exact candidate app is already running; quit only that Dev app first',
      );
    }
    if (pathExistsOrSymlink(runtime)) {
      throw new AssistiveQualificationError('locale runtime must be absent');
    }
    mkdirSync(runtime, {mode: 0o700});
    for (const name of ['tmp', 'audio']) {
      mkdirSync(join(runtime, name), {mode: 0o700});
    }
    const logPath = join(runtime, 'app.log');
    const logFd = openSync(
      logPath,
      constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | (constants.O_NOFOLLOW ?? 0),
      0o600,
    );
    let child = null;
    try {
      const command = [String(appInfo.executable), ...launchArguments(contract, locale)];
      try {
        child = spawnProcess(command, {
          env: launchEnvironment(runtime, {env}),
          logFd,
        });
      } finally {
        closeSync(logFd);
      }
      if (!Number.isSafeInteger(child.pid) || child.pid <= 0) {
        child = null;
        throw new AssistiveQualificationError('candidate app could not be launched');
      }
      const processStarted = processIdentityImpl(child.pid, appInfo.executable);
      const ready = join(runtime, 'seed-ready');
      const deadline = Date.now() + contract.limits.seedReadyTimeoutSeconds * 1000;
      let seedReady = false;
      while (Date.now() < deadline) {
        if (!isChildRunning(child)) {
          throw new AssistiveQualificationError(
            'candidate app exited before the public seed was ready',
          );
        }
        if (isSymlink(ready)) {
          throw new AssistiveQualificationError(
            'public seed marker must not be a symbolic link',
          );
        }
        const readyStat = pathLstat(ready);
        if (readyStat && readyStat.isFile()) {
          seedReady = true;
          break;
        }
        await sleep(50);
      }
      if (!seedReady) {
        throw new AssistiveQualificationError(
          'candidate app did not finish the public seed in time',
        );
      }
      if (statSync(ready).size !== 0) {
        throw new AssistiveQualificationError('public seed marker is invalid');
      }
      activation = requireTechnologyActiveImpl(technology, args.confirmTechnologyActive);
      const session = {
        schemaVersion: SESSION_SCHEMA_VERSION,
        kind: 'assistive-technology-locale-session',
        startedAt: utcNow(),
        runID: manifest.runID,
        proof: cellDocument.proof,
        technology,
        platform: cellDocument.platform,
        locale,
        release: manifest.release,
        contractSHA256: manifest.contractSHA256,
        candidateReceiptSHA256: manifest.candidateReceiptSHA256,
        app: manifest.app,
        cellNonce: cellDocument.cellNonce,
        processNonce: randomUUID(),
        processID: child.pid,
        processStarted,
        seedReadySHA256: sha256File(ready),
        activation,
      };
      validateSession(session, {
        manifest,
        cell: cellDocument,
        contract,
        label: 'assistive session',
      });
      atomicWriteJson(sessionOutput, session);
      if (typeof child.unref === 'function') {
        child.unref();
      }
    } catch (launchError) {
      let cleanupError = null;
      if (child !== null && isChildRunning(child)) {
        try {
          killProcess(child.pid, 'SIGTERM');
          await waitForChildExit(child, 5000);
        } catch (error) {
          if (!error || error.code !== 'ESRCH') {
            cleanupError = new AssistiveQualificationError(
              'failed candidate launch did not exit after graceful cleanup',
              {cause: launchError},
            );
          }
        }
      }
      if (!pathExistsFollowingSymlinks(sessionOutput) && cleanupError === null) {
        rmSync(runtime, {recursive: true, force: true});
      }
      if (cleanupError !== null) {
        throw cleanupError;
      }
      throw launchError;
    }
  });
  const first = contract.checkpoints[0].id;
  stdout.write(`PASS started ${cellDocument.proof} locale ${locale}\n`);
  stdout.write(`Next checkpoint: ${first}\n`);
  stdout.write('Use only the named assistive technology; do not use the pointer.\n');
}

export function loadActiveContext(
  evidenceRoot,
  app,
  technology,
  locale,
  {
    loadRunImpl = loadRun,
    ensureAppMatchesManifestImpl = ensureAppMatchesManifest,
    currentSystemObservationImpl = currentSystemObservation,
    processIdentityImpl = processIdentity,
  } = {},
) {
  const [manifest, contract] = loadRunImpl(evidenceRoot);
  const appInfo = ensureAppMatchesManifestImpl(normalizedLocalPath(app), manifest);
  const system = currentSystemObservationImpl(manifest.runNonce);
  const platformIdentifier = platformForMajor(contract, system.os.major);
  const proof = proofFor(contract, technology, platformIdentifier);
  const cell = cellRoot(evidenceRoot, proof);
  requireOwnerDirectory(cell, `assistive cell ${proof}`);
  const cellFile = join(cell, 'cell.json');
  requireOwnerFile(cellFile, `assistive cell ${proof}`);
  const cellDocument = validateCellManifest(
    loadJson(cellFile, `assistive cell ${proof}`),
    {manifest, contract, label: `assistive cell ${proof}`},
  );
  if (
    cellDocument.hostScopeSHA256 !== system.hostScopeSHA256
    || !deepEqual(cellDocument.os, system.os)
  ) {
    throw new AssistiveQualificationError(
      'assistive locale moved to another Mac or macOS build',
    );
  }
  const sessionFile = sessionPath(cell, locale);
  requireOwnerFile(sessionFile, `assistive session ${proof}/${locale}`);
  const session = validateSession(
    loadJson(sessionFile, `assistive session ${proof}/${locale}`),
    {manifest, cell: cellDocument, contract, label: `assistive session ${proof}/${locale}`},
  );
  if (processIdentityImpl(session.processID, appInfo.executable) !== session.processStarted) {
    throw new AssistiveQualificationError('owned app process identity changed');
  }
  return [manifest, contract, appInfo, system, cellDocument, cell];
}

export function collectObservations(
  cell,
  locale,
  {manifest, cellDocument, session, contract, requireComplete},
) {
  const observations = [];
  const digests = [];
  let predecessor = null;
  for (const checkpoint of contract.checkpoints) {
    const target = receiptPath(cell, locale, checkpoint.sequence, checkpoint.id);
    if (!pathExistsFollowingSymlinks(target)) {
      if (requireComplete) {
        throw new AssistiveQualificationError(
          `missing observation ${locale}/${checkpoint.id}`,
        );
      }
      break;
    }
    requireOwnerFile(target, `observation ${locale}/${checkpoint.id}`);
    const observation = validateObservation(
      loadJson(target, `observation ${locale}/${checkpoint.id}`, {
        maximumBytes: contract.limits.maximumReceiptBytes,
      }),
      {
        manifest,
        cell: cellDocument,
        session,
        contract,
        label: `observation ${locale}/${checkpoint.id}`,
      },
    );
    if (observation.predecessorSHA256 !== predecessor) {
      throw new AssistiveQualificationError(
        `observation chain breaks at ${locale}/${checkpoint.id}`,
      );
    }
    const digest = sha256File(target);
    observations.push(observation);
    digests.push(digest);
    predecessor = digest;
  }
  const receiptDirectory = join(cell, 'receipts', locale);
  requireOwnerDirectory(receiptDirectory, `assistive receipt directory ${locale}`);
  const actualEntries = readdirSync(receiptDirectory).map((name) => join(receiptDirectory, name));
  if (
    actualEntries.some((entry) => {
      const st = pathLstat(entry);
      return !st || st.isSymbolicLink() || !st.isFile();
    })
  ) {
    throw new AssistiveQualificationError(
      `locale ${locale} contains an invalid observation entry`,
    );
  }
  const actual = new Set(actualEntries.map((entry) => realpathSync(entry)));
  const expected = new Set(
    contract.checkpoints.slice(0, observations.length).map((checkpoint) =>
      realpathSync(receiptPath(cell, locale, checkpoint.sequence, checkpoint.id)),
    ),
  );
  if (actual.size !== expected.size || [...actual].some((entry) => !expected.has(entry))) {
    throw new AssistiveQualificationError(
      `locale ${locale} contains unexpected observation files`,
    );
  }
  return [observations, digests];
}

export function collectCompletedLocale(
  cell,
  locale,
  {manifest, cellDocument, contract},
) {
  const sessionFile = sessionPath(cell, locale);
  requireOwnerFile(sessionFile, `assistive session ${locale}`);
  const session = validateSession(
    loadJson(sessionFile, `assistive session ${locale}`),
    {manifest, cell: cellDocument, contract, label: `assistive session ${locale}`},
  );
  const [observations, digests] = collectObservations(cell, locale, {
    manifest,
    cellDocument,
    session,
    contract,
    requireComplete: true,
  });
  if (observations.some((item) => item.state !== 'pass')) {
    throw new AssistiveQualificationError(
      `assistive locale ${locale} contains a failed observation`,
    );
  }
  const completionFile = completionPath(cell, locale);
  requireOwnerFile(completionFile, `assistive completion ${locale}`);
  const completion = validateCompletion(
    loadJson(completionFile, `assistive completion ${locale}`),
    {manifest, cell: cellDocument, session, label: `assistive completion ${locale}`},
  );
  const sessionDigest = sha256File(sessionFile);
  if (completion.sessionSHA256 !== sessionDigest) {
    throw new AssistiveQualificationError(
      `assistive completion ${locale} session digest differs`,
    );
  }
  if (completion.lastObservationSHA256 !== digests[digests.length - 1]) {
    throw new AssistiveQualificationError(
      `assistive completion ${locale} chain digest differs`,
    );
  }
  const runtime = runtimePath(cell, locale);
  if (pathExistsOrSymlink(runtime)) {
    throw new AssistiveQualificationError(
      `assistive completion ${locale} retains runtime state`,
    );
  }
  return {
    session,
    sessionSHA256: sessionDigest,
    lastObservationSHA256: digests[digests.length - 1],
    completionSHA256: sha256File(completionFile),
  };
}

export async function observeCheckpoint(
  args,
  {
    loadActiveContextImpl = loadActiveContext,
    requireExactCheckoutImpl = requireExactCheckout,
    requireTechnologyActiveImpl = requireTechnologyActive,
    terminateOwnedProcessImpl = terminateOwnedProcess,
    stdout = process.stdout,
  } = {},
) {
  const evidenceRoot = normalizedLocalPath(args.evidenceRoot);
  const technology = exactString(args.technology, 'technology', CODE_PATTERN);
  const locale = exactString(args.locale, 'locale', LOCALE_PATTERN);
  const checkpointId = exactString(args.checkpoint, 'checkpoint', CODE_PATTERN);
  const state = exactString(args.outcome, 'outcome', CODE_PATTERN);
  if (state !== 'pass' && state !== 'fail') {
    throw new AssistiveQualificationError('outcome must be pass or fail');
  }
  const confirmation = `${checkpointId}:${state}`;
  if (args.confirmObservation !== confirmation) {
    throw new AssistiveQualificationError(
      `checkpoint requires --confirm-observation ${confirmation}`,
    );
  }
  const [manifest, contract, appInfo, system, cellDocument, cell] = loadActiveContextImpl(
    evidenceRoot,
    args.app,
    technology,
    locale,
  );
  requireExactCheckoutImpl(manifest.release.commit);
  if (!Object.prototype.hasOwnProperty.call(technologyCatalog(contract), technology)) {
    throw new AssistiveQualificationError('technology is not in the contract');
  }
  if (!Object.prototype.hasOwnProperty.call(localeCatalog(contract), locale)) {
    throw new AssistiveQualificationError('locale is not in the contract');
  }
  const activation = requireTechnologyActiveImpl(technology, args.confirmTechnologyActive);
  const sessionFile = sessionPath(cell, locale);
  const session = validateSession(
    loadJson(sessionFile, `assistive session ${locale}`),
    {manifest, cell: cellDocument, contract, label: `assistive session ${locale}`},
  );
  const [observations, digests] = collectObservations(cell, locale, {
    manifest,
    cellDocument,
    session,
    contract,
    requireComplete: false,
  });
  if (observations.some((item) => item.state === 'fail')) {
    throw new AssistiveQualificationError(
      'a failed observation is immutable; begin a new cell run',
    );
  }
  const nextIndex = observations.length;
  if (nextIndex >= contract.checkpoints.length) {
    throw new AssistiveQualificationError('locale already completed every checkpoint');
  }
  const checkpoint = contract.checkpoints[nextIndex];
  if (checkpoint.id !== checkpointId) {
    throw new AssistiveQualificationError(`next checkpoint must be ${checkpoint.id}`);
  }
  if (pathExistsFollowingSymlinks(completionPath(cell, locale))) {
    throw new AssistiveQualificationError('locale already has a completion receipt');
  }
  const output = receiptPath(cell, locale, checkpoint.sequence, checkpoint.id);
  exclusiveReservation(cell, `observe-${locale}`, () => {
    if (pathExistsOrSymlink(output)) {
      throw new AssistiveQualificationError('checkpoint already has an observation');
    }
    const observation = {
      schemaVersion: OBSERVATION_SCHEMA_VERSION,
      kind: 'assistive-technology-observation',
      collectedAt: utcNow(),
      runID: manifest.runID,
      proof: cellDocument.proof,
      technology,
      platform: cellDocument.platform,
      locale,
      checkpoint: checkpointId,
      sequence: checkpoint.sequence,
      state,
      observationAuthority: activation.authority,
      release: manifest.release,
      contractSHA256: manifest.contractSHA256,
      candidateReceiptSHA256: manifest.candidateReceiptSHA256,
      app: manifest.app,
      cellNonce: cellDocument.cellNonce,
      processNonce: session.processNonce,
      hostScopeSHA256: system.hostScopeSHA256,
      os: system.os,
      predecessorSHA256: digests.length > 0 ? digests[digests.length - 1] : null,
    };
    validateObservation(observation, {
      manifest,
      cell: cellDocument,
      session,
      contract,
      label: 'assistive observation',
    });
    atomicWriteJson(output, observation);
  });
  stdout.write(`${state.toUpperCase()} ${cellDocument.proof} ${locale}/${checkpointId}\n`);
  if (state === 'fail') {
    await terminateOwnedProcessImpl(
      session.processID,
      appInfo.executable,
      session.processStarted,
      contract.limits.processExitTimeoutSeconds,
    );
    const runtime = runtimePath(cell, locale);
    const runtimeStat = pathLstat(runtime);
    if (!runtimeStat || runtimeStat.isSymbolicLink() || !runtimeStat.isDirectory()) {
      throw new AssistiveQualificationError('failed locale runtime is invalid');
    }
    rmSync(runtime, {recursive: true, force: true});
    stdout.write('The failure is retained. Start a new run for any rerun.\n');
  } else if (nextIndex + 1 < contract.checkpoints.length) {
    stdout.write(`Next checkpoint: ${contract.checkpoints[nextIndex + 1].id}\n`);
  } else {
    stdout.write(`All ${locale} checkpoints observed; run finish-locale next.\n`);
  }
}

export async function finishLocale(
  args,
  {
    loadActiveContextImpl = loadActiveContext,
    requireExactCheckoutImpl = requireExactCheckout,
    requireTechnologyActiveImpl = requireTechnologyActive,
    terminateOwnedProcessImpl = terminateOwnedProcess,
    stdout = process.stdout,
  } = {},
) {
  const evidenceRoot = normalizedLocalPath(args.evidenceRoot);
  const technology = exactString(args.technology, 'technology', CODE_PATTERN);
  const locale = exactString(args.locale, 'locale', LOCALE_PATTERN);
  const [manifest, contract, appInfo, , cellDocument, cell] = loadActiveContextImpl(
    evidenceRoot,
    args.app,
    technology,
    locale,
  );
  requireExactCheckoutImpl(manifest.release.commit);
  requireTechnologyActiveImpl(technology, args.confirmTechnologyActive);
  const sessionFile = sessionPath(cell, locale);
  const session = validateSession(
    loadJson(sessionFile, `assistive session ${locale}`),
    {manifest, cell: cellDocument, contract, label: `assistive session ${locale}`},
  );
  const [observations, digests] = collectObservations(cell, locale, {
    manifest,
    cellDocument,
    session,
    contract,
    requireComplete: true,
  });
  if (observations.some((item) => item.state !== 'pass')) {
    throw new AssistiveQualificationError(
      'failed observations cannot complete a locale; start a new cell run',
    );
  }
  const output = completionPath(cell, locale);
  await exclusiveReservation(cell, `finish-${locale}`, async () => {
    if (pathExistsOrSymlink(output)) {
      throw new AssistiveQualificationError('locale already completed');
    }
    await terminateOwnedProcessImpl(
      session.processID,
      appInfo.executable,
      session.processStarted,
      contract.limits.processExitTimeoutSeconds,
    );
    const runtime = runtimePath(cell, locale);
    const runtimeStat = pathLstat(runtime);
    if (!runtimeStat || runtimeStat.isSymbolicLink() || !runtimeStat.isDirectory()) {
      throw new AssistiveQualificationError('locale runtime is invalid');
    }
    rmSync(runtime, {recursive: true, force: true});
    const completion = {
      schemaVersion: COMPLETION_SCHEMA_VERSION,
      kind: 'assistive-technology-locale-completion',
      completedAt: utcNow(),
      runID: manifest.runID,
      proof: cellDocument.proof,
      technology,
      platform: cellDocument.platform,
      locale,
      release: manifest.release,
      contractSHA256: manifest.contractSHA256,
      candidateReceiptSHA256: manifest.candidateReceiptSHA256,
      app: manifest.app,
      cellNonce: cellDocument.cellNonce,
      processNonce: session.processNonce,
      sessionSHA256: sha256File(sessionFile),
      lastObservationSHA256: digests[digests.length - 1],
      appExited: true,
    };
    validateCompletion(completion, {
      manifest,
      cell: cellDocument,
      session,
      label: `assistive completion ${locale}`,
    });
    atomicWriteJson(output, completion);
  });
  stdout.write(`PASS completed ${cellDocument.proof} locale ${locale}\n`);
}

export function expectedCellEntries(cell, contract) {
  const expected = new Set([
    realpathSync(join(cell, 'cell.json')),
    realpathSync(join(cell, 'sessions')),
    realpathSync(join(cell, 'receipts')),
    realpathSync(join(cell, 'completions')),
  ]);
  for (const locale of Object.keys(localeCatalog(contract))) {
    expected.add(realpathSync(sessionPath(cell, locale)));
    expected.add(realpathSync(join(cell, 'receipts', locale)));
    expected.add(realpathSync(completionPath(cell, locale)));
    for (const checkpoint of contract.checkpoints) {
      expected.add(
        realpathSync(receiptPath(cell, locale, checkpoint.sequence, checkpoint.id)),
      );
    }
  }
  return expected;
}

export function collectCompleteCell(evidenceRoot, proof, {manifest, contract}) {
  const cell = cellRoot(evidenceRoot, proof);
  requireOwnerDirectory(cell, `assistive cell ${proof}`);
  requireOwnerDirectory(join(cell, 'sessions'), `assistive sessions ${proof}`);
  requireOwnerDirectory(join(cell, 'receipts'), `assistive receipts ${proof}`);
  requireOwnerDirectory(join(cell, 'completions'), `assistive completions ${proof}`);
  const manifestPath = join(cell, 'cell.json');
  requireOwnerFile(manifestPath, `assistive cell ${proof}`);
  const cellDocument = validateCellManifest(
    loadJson(manifestPath, `assistive cell ${proof}`),
    {manifest, contract, label: `assistive cell ${proof}`},
  );
  if (cellDocument.proof !== proof) {
    throw new AssistiveQualificationError(`assistive cell ${proof} has wrong identity`);
  }
  const localeResults = [];
  const processNonces = [];
  for (const locale of Object.keys(localeCatalog(contract))) {
    requireOwnerDirectory(
      join(cell, 'receipts', locale),
      `assistive receipts ${proof}/${locale}`,
    );
    const result = collectCompletedLocale(cell, locale, {
      manifest,
      cellDocument,
      contract,
    });
    processNonces.push(result.session.processNonce);
    localeResults.push({
      locale,
      sessionSHA256: result.sessionSHA256,
      lastObservationSHA256: result.lastObservationSHA256,
      completionSHA256: result.completionSHA256,
    });
  }
  const entries = listRecursiveEntries(cell);
  if (entries.some((entry) => isSymlink(entry))) {
    throw new AssistiveQualificationError(
      `assistive cell ${proof} contains a symbolic link`,
    );
  }
  if (
    entries.some((entry) => {
      const st = pathLstat(entry);
      return !st || (!st.isFile() && !st.isDirectory());
    })
  ) {
    throw new AssistiveQualificationError(
      `assistive cell ${proof} contains a special entry`,
    );
  }
  const actualResolved = new Set(entries.map((entry) => realpathSync(entry)));
  const expectedResolved = expectedCellEntries(cell, contract);
  if (
    actualResolved.size !== expectedResolved.size
    || [...actualResolved].some((entry) => !expectedResolved.has(entry))
  ) {
    throw new AssistiveQualificationError(
      `assistive cell ${proof} contains unexpected evidence`,
    );
  }
  return {
    document: cellDocument,
    cellSHA256: sha256File(manifestPath),
    locales: localeResults,
    processNonces,
  };
}

export function validateRootInventory(evidenceRoot, proofs) {
  const expected = new Set([
    realpathSync(join(evidenceRoot, RUN_NAME)),
    realpathSync(join(evidenceRoot, 'cells')),
  ]);
  for (const proof of proofs) {
    const cell = cellRoot(evidenceRoot, proof);
    expected.add(realpathSync(cell));
    for (const entry of listRecursiveEntries(cell)) {
      expected.add(realpathSync(entry));
    }
  }
  const entries = listRecursiveEntries(evidenceRoot);
  if (entries.some((entry) => isSymlink(entry))) {
    throw new AssistiveQualificationError('evidence root contains a symbolic link');
  }
  if (
    entries.some((entry) => {
      const st = pathLstat(entry);
      return !st || (!st.isFile() && !st.isDirectory());
    })
  ) {
    throw new AssistiveQualificationError('evidence root contains a special entry');
  }
  const actual = new Set(entries.map((entry) => realpathSync(entry)));
  if (actual.size !== expected.size || [...actual].some((entry) => !expected.has(entry))) {
    throw new AssistiveQualificationError('evidence root contains unexpected entries');
  }
}

export function qualificationReceipt(release, collectedAt, authoritySha256) {
  const proofs = releaseReliability.QUALIFICATION_RECEIPTS['assistive-technology'].proofs;
  const receipt = {
    schemaVersion: releaseReliability.RECEIPT_SCHEMA_VERSION,
    kind: 'qualification',
    scope: 'assistive-technology',
    authoritySHA256: releaseReliability.safeString(
      authoritySha256,
      'assistive authority digest',
      releaseReliability.DIGEST_PATTERN,
    ),
    collectedAt,
    release,
    proofs: proofs.map((proof) => ({id: proof, state: 'pass'})),
  };
  try {
    releaseReliability.validateQualificationReceipt(
      receipt,
      'assistive qualification receipt',
    );
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new AssistiveQualificationError(error.message, {cause: error});
    }
    throw error;
  }
  return receipt;
}

export function publishAuthority(
  rawOutput,
  authority,
  receipt,
  {atomicWriteJsonImpl = atomicWriteJson} = {},
) {
  const output = normalizedLocalPath(rawOutput);
  requireEvidenceLocation(output);
  if (isSymlink(output)) {
    throw new AssistiveQualificationError('assistive output must not be a symlink');
  }
  const outputParent = dirname(output);
  const outputName = basename(output);
  if (pathExistsOrSymlink(outputParent)) {
    requireOwnerDirectory(outputParent, 'assistive output parent');
  } else {
    mkdirSync(outputParent, {mode: 0o700});
    requireOwnerDirectory(outputParent, 'assistive output parent');
  }
  const lock = join(outputParent, `.${outputName}.publish.lock`);
  const flags =
    constants.O_WRONLY
    | constants.O_CREAT
    | constants.O_EXCL
    | (constants.O_NOFOLLOW ?? 0);
  try {
    const fd = openSync(lock, flags, 0o600);
    closeSync(fd);
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      throw new AssistiveQualificationError(
        'assistive authority publication is already in progress',
        {cause: error},
      );
    }
    throw error;
  }
  const staging = join(outputParent, `.${outputName}.${randomUUID()}`);
  try {
    if (pathExistsOrSymlink(output)) {
      throw new AssistiveQualificationError('assistive output must be absent');
    }
    mkdirSync(staging, {mode: 0o700});
    atomicWriteJsonImpl(join(staging, 'authority.json'), authority);
    atomicWriteJsonImpl(join(staging, 'qualification.json'), receipt);
    if (pathExistsOrSymlink(output)) {
      throw new AssistiveQualificationError('assistive output must remain absent');
    }
    renameSync(staging, output);
  } catch (error) {
    rmSync(staging, {recursive: true, force: true});
    throw error;
  } finally {
    rmSync(lock, {force: true});
  }
}

export function finalize(
  args,
  {
    requireExactCheckoutImpl = requireExactCheckout,
    publishAuthorityImpl = publishAuthority,
    stdout = process.stdout,
  } = {},
) {
  const evidenceRoot = normalizedLocalPath(args.evidenceRoot);
  const output = normalizedLocalPath(args.output);
  if (output === evidenceRoot || isRelativeTo(output, evidenceRoot)) {
    throw new AssistiveQualificationError(
      'assistive authority output must be outside the evidence root',
    );
  }
  const [manifest, contract, contractDigest] = loadRun(evidenceRoot);
  requireExactCheckoutImpl(manifest.release.commit);
  const candidateReceipt = normalizedLocalPath(args.candidateReceipt);
  const [, candidateRelease] = validateCandidateReceipt(candidateReceipt);
  if (!deepEqual(candidateRelease, manifest.release)) {
    throw new AssistiveQualificationError('candidate receipt release differs from run');
  }
  if (sha256File(candidateReceipt) !== manifest.candidateReceiptSHA256) {
    throw new AssistiveQualificationError('candidate receipt digest differs from run');
  }
  const proofs = releaseReliability.QUALIFICATION_RECEIPTS['assistive-technology'].proofs;
  const cells = Object.fromEntries(
    proofs.map((proof) => [
      proof,
      collectCompleteCell(evidenceRoot, proof, {manifest, contract}),
    ]),
  );
  const cellValues = Object.values(cells);
  if (new Set(cellValues.map((cell) => cell.document.cellNonce)).size !== cellValues.length) {
    throw new AssistiveQualificationError('each assistive cell needs a unique nonce');
  }
  const processNonces = cellValues.flatMap((cell) => cell.processNonces);
  if (new Set(processNonces).size !== processNonces.length) {
    throw new AssistiveQualificationError('each locale must run in a unique app process');
  }
  const platformHosts = Object.fromEntries(
    PLATFORM_IDENTIFIERS.map((identifier) => [identifier, new Set()]),
  );
  const platformOs = Object.fromEntries(
    PLATFORM_IDENTIFIERS.map((identifier) => [identifier, new Map()]),
  );
  for (const cell of cellValues) {
    const {document} = cell;
    const platformIdentifier = document.platform;
    platformHosts[platformIdentifier].add(document.hostScopeSHA256);
    const operatingSystem = document.os;
    const osKey = JSON.stringify([
      operatingSystem.major,
      operatingSystem.minor,
      operatingSystem.patch,
      operatingSystem.build,
      operatingSystem.architecture,
    ]);
    platformOs[platformIdentifier].set(osKey, {
      major: operatingSystem.major,
      minor: operatingSystem.minor,
      patch: operatingSystem.patch,
      build: operatingSystem.build,
      architecture: operatingSystem.architecture,
    });
  }
  if (Object.values(platformHosts).some((values) => values.size !== 1)) {
    throw new AssistiveQualificationError(
      'VoiceOver and Voice Control must share one host scope per platform',
    );
  }
  if (Object.values(platformOs).some((values) => values.size !== 1)) {
    throw new AssistiveQualificationError(
      'VoiceOver and Voice Control must share one macOS build per platform',
    );
  }
  validateRootInventory(evidenceRoot, proofs);
  const collectedAt = utcNow();
  const authority = {
    schemaVersion: AUTHORITY_SCHEMA_VERSION,
    kind: 'assistive-technology-authority',
    collectedAt,
    release: manifest.release,
    runID: manifest.runID,
    contractSHA256: contractDigest,
    candidateReceiptSHA256: manifest.candidateReceiptSHA256,
    app: manifest.app,
    platforms: PLATFORM_IDENTIFIERS.map((platformIdentifier) => ({
      id: platformIdentifier,
      hostScopeSHA256: [...platformHosts[platformIdentifier]][0],
      os: [...platformOs[platformIdentifier].values()][0],
    })),
    cells: proofs.map((proof) => ({
      proof,
      cellSHA256: cells[proof].cellSHA256,
      locales: cells[proof].locales,
    })),
  };
  validateNoContentKeys(authority, 'assistive authority');
  const receipt = qualificationReceipt(
    manifest.release,
    collectedAt,
    releaseReliability.canonicalDocumentSha256(authority),
  );
  publishAuthorityImpl(output, authority, receipt);
  stdout.write(`PASS assistive-technology -> ${join(output, 'qualification.json')}\n`);
  stdout.write(
    'The authority records fixed human observations; host scopes do not '
    + 'cryptographically attest physical hardware.\n',
  );
}

export function status(args, {stdout = process.stdout} = {}) {
  const evidenceRoot = normalizedLocalPath(args.evidenceRoot);
  const [manifest, contract] = loadRun(evidenceRoot);
  const cellsDirectory = join(evidenceRoot, 'cells');
  for (const technology of Object.keys(technologyCatalog(contract))) {
    for (const platformIdentifier of PLATFORM_IDENTIFIERS) {
      const proof = proofFor(contract, technology, platformIdentifier);
      const cell = cellRoot(evidenceRoot, proof);
      if (!pathExistsFollowingSymlinks(cell)) {
        stdout.write(`MISSING ${proof}\n`);
        continue;
      }
      try {
        requireOwnerDirectory(cell, `assistive cell ${proof}`);
        const cellDocument = validateCellManifest(
          loadJson(join(cell, 'cell.json'), `assistive cell ${proof}`),
          {manifest, contract, label: `assistive cell ${proof}`},
        );
        for (const locale of Object.keys(localeCatalog(contract))) {
          const sessionFile = sessionPath(cell, locale);
          if (!pathExistsFollowingSymlinks(sessionFile)) {
            stdout.write(`PENDING ${proof}/${locale}: not started\n`);
            continue;
          }
          requireOwnerFile(sessionFile, `assistive session ${proof}/${locale}`);
          const session = validateSession(
            loadJson(sessionFile, `assistive session ${proof}/${locale}`),
            {manifest, cell: cellDocument, contract, label: `assistive session ${proof}/${locale}`},
          );
          const [observations] = collectObservations(cell, locale, {
            manifest,
            cellDocument,
            session,
            contract,
            requireComplete: false,
          });
          const failure = observations.find((item) => item.state === 'fail') ?? null;
          const completion = completionPath(cell, locale);
          if (failure !== null) {
            stdout.write(`FAILED  ${proof}/${locale}: ${failure.checkpoint}\n`);
          } else if (pathExistsOrSymlink(completion)) {
            collectCompletedLocale(cell, locale, {manifest, cellDocument, contract});
            stdout.write(`PASS    ${proof}/${locale}\n`);
          } else if (observations.length === contract.checkpoints.length) {
            stdout.write(`PENDING ${proof}/${locale}: finish-locale\n`);
          } else {
            const nextCheckpoint = contract.checkpoints[observations.length].id;
            stdout.write(`PENDING ${proof}/${locale}: ${nextCheckpoint}\n`);
          }
        }
      } catch (error) {
        if (error instanceof AssistiveQualificationError) {
          stdout.write(`INVALID ${proof}\n`);
        } else {
          throw error;
        }
      }
    }
  }
  if (pathExistsFollowingSymlinks(cellsDirectory)) {
    requireOwnerDirectory(cellsDirectory, 'assistive cells directory');
  }
}

const COMMAND_SPECS = {
  init: {
    required: [
      ['--app', 'app'],
      ['--evidence-root', 'evidenceRoot'],
      ['--candidate-receipt', 'candidateReceipt'],
      ['--version', 'version'],
      ['--build', 'build'],
      ['--commit', 'commit'],
    ],
    handler: initialize,
  },
  'start-locale': {
    required: [
      ['--app', 'app'],
      ['--evidence-root', 'evidenceRoot'],
      ['--technology', 'technology'],
      ['--locale', 'locale'],
      ['--confirm-technology-active', 'confirmTechnologyActive'],
    ],
    handler: startLocale,
  },
  observe: {
    required: [
      ['--app', 'app'],
      ['--evidence-root', 'evidenceRoot'],
      ['--technology', 'technology'],
      ['--locale', 'locale'],
      ['--checkpoint', 'checkpoint'],
      ['--outcome', 'outcome'],
      ['--confirm-technology-active', 'confirmTechnologyActive'],
      ['--confirm-observation', 'confirmObservation'],
    ],
    choices: {outcome: ['pass', 'fail']},
    handler: observeCheckpoint,
  },
  'finish-locale': {
    required: [
      ['--app', 'app'],
      ['--evidence-root', 'evidenceRoot'],
      ['--technology', 'technology'],
      ['--locale', 'locale'],
      ['--confirm-technology-active', 'confirmTechnologyActive'],
    ],
    handler: finishLocale,
  },
  status: {
    required: [['--evidence-root', 'evidenceRoot']],
    handler: status,
  },
  finalize: {
    required: [
      ['--evidence-root', 'evidenceRoot'],
      ['--candidate-receipt', 'candidateReceipt'],
      ['--output', 'output'],
    ],
    handler: finalize,
  },
};

export function parseCliArgs(argv) {
  if (!argv || argv.length === 0) {
    throw new AssistiveQualificationError(
      `command is required (${Object.keys(COMMAND_SPECS).join(', ')})`,
    );
  }
  const command = argv[0];
  const spec = COMMAND_SPECS[command];
  if (!spec) {
    throw new AssistiveQualificationError(`unknown command: ${command}`);
  }
  const flagMap = new Map(spec.required);
  const parsed = {command};
  for (let index = 1; index < argv.length; index += 1) {
    const token = argv[index];
    if (!token.startsWith('--')) {
      throw new AssistiveQualificationError(`unexpected argument: ${token}`);
    }
    let flag = token;
    let value;
    const eqIndex = token.indexOf('=');
    if (eqIndex !== -1) {
      flag = token.slice(0, eqIndex);
      value = token.slice(eqIndex + 1);
    } else {
      if (index + 1 >= argv.length) {
        throw new AssistiveQualificationError(`option ${flag} requires a value`);
      }
      index += 1;
      value = argv[index];
    }
    const key = flagMap.get(flag);
    if (!key) {
      throw new AssistiveQualificationError(`unrecognized argument: ${flag}`);
    }
    parsed[key] = value;
  }
  for (const [flag, key] of spec.required) {
    if (parsed[key] === undefined) {
      throw new AssistiveQualificationError(`missing required option ${flag}`);
    }
  }
  if (spec.choices) {
    for (const [key, allowed] of Object.entries(spec.choices)) {
      if (!allowed.includes(parsed[key])) {
        throw new AssistiveQualificationError(
          `invalid ${key}: expected one of ${allowed.join(', ')}`,
        );
      }
    }
  }
  return {args: parsed, handler: spec.handler};
}

export async function runGuarded(operation, {stderr = process.stderr} = {}) {
  try {
    await operation();
  } catch (error) {
    if (error instanceof AssistiveInterruptedError) {
      stderr.write(`assistive qualification ${error.message}\n`);
      return error.exitCode;
    }
    if (
      error instanceof AssistiveQualificationError
      || error instanceof CommandError
      || (error instanceof Error && typeof error.code === 'string')
    ) {
      stderr.write(`assistive qualification failed: ${error.message}\n`);
      return 1;
    }
    throw error;
  }
  if (interruption.signal !== null) {
    const interrupted = new AssistiveInterruptedError(interruption.signal);
    stderr.write(`assistive qualification ${interrupted.message}\n`);
    return interrupted.exitCode;
  }
  return 0;
}

export async function main(argv = process.argv.slice(2), deps = {}) {
  return runGuarded(
    async () => {
      const {args, handler} = parseCliArgs(argv);
      await handler(args, deps);
    },
    {stderr: deps.stderr ?? process.stderr},
  );
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  installInterruptHandlers();
  process.exitCode = await main();
}
