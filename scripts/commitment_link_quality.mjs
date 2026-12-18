#!/usr/bin/env node
// Public, adapter-neutral quality authority for commitment-link suggestions.

import {spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {
  closeSync,
  constants,
  existsSync,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  statSync,
  unlinkSync,
  writeSync,
} from 'node:fs';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {expandHome, isWithin, resolvePathNonStrict} from './private_research_baseline.mjs';
import {canonicalJson, compareCodePoints, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export const SCHEMA_VERSION = 1;
export const FIXTURE_KIND = 'commitment-link-quality-fixture';
export const PRIVATE_FIXTURE_KIND = 'commitment-link-private-quality-fixture';
export const OBSERVATION_KIND = 'commitment-link-quality-observations';
export const SIMILARITY_OBSERVATION_KIND = 'commitment-link-similarity-observations';
export const PRIVATE_SIMILARITY_OBSERVATION_KIND = 'commitment-link-private-similarity-observations';
export const POLICY_REPLAY_KIND = 'commitment-link-similarity-policy-replay';
export const PRIVATE_POLICY_REPLAY_KIND = 'commitment-link-private-similarity-policy-replay';
export const PROFILE_MATRIX_KIND = 'commitment-link-public-private-profile-matrix';
export const SCORECARD_KIND = 'commitment-link-quality-scorecard';
export const POLICY_SWEEP_GENERATION = 'observed-equivalence-classes-v1';
export const PROFILE_MATRIX_GENERATION = 'aligned-observed-thresholds-v1';
export const POLICY_RULE = 'best-matched-evidence-similarity-at-least';
export const PUBLIC_GENERATION = 'public-synthetic-v1';
export const PUBLIC_SOURCE = 'public-synthetic-only';
export const PRIVATE_SOURCE = 'private-anonymized-local';
export const PRIVATE_ANONYMIZATION_POLICY = 'owner-reviewed-redaction-v1';
export const PRIVATE_REVIEW_STATUS = 'owner-reviewed';
export const PUBLIC_CORPUS_KIND = 'commitment-link-quality-corpus';

export const REPOSITORY_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const PUBLIC_CORPUS_PATH = join(
  REPOSITORY_ROOT,
  'Fixtures',
  'CommitmentLinkQuality',
  'public-corpus-v1.json',
);

export const LANGUAGES = Object.freeze(['en', 'es', 'mixed']);
export const CLASSES = Object.freeze([
  'continuation',
  'ambiguous',
  'self-continuation',
  'wrong-person',
  'no-overlap',
  'same-meeting',
  'inactive-target',
  'dismissed-target',
  'unknown-owner',
]);

const SAFE_ID = /^[a-z0-9][a-z0-9._-]{0,95}$/;
const SAFE_ADAPTER = /^[A-Za-z0-9][A-Za-z0-9._:/+-]{0,119}$/;
const SAFE_BUILD = /^[A-Za-z0-9][A-Za-z0-9.+_-]{0,79}$/;
const FULL_COMMIT = /^[0-9a-f]{40}$/;
const SHA256 = /^[0-9a-f]{64}$/;
const ASSIGNEE_KINDS = new Set(['person', 'me', 'unassigned']);
const TARGET_STATUSES = new Set(['confirmed', 'done', 'dismissed']);
export const MAXIMUM_CASES = 100;
export const MAXIMUM_TARGETS = 200;
export const MAXIMUM_RELATED_ROWS = 20;
export const MAXIMUM_SEMANTIC_HITS = 20;
export const MAXIMUM_SUGGESTIONS = 3;

const PRIVATE_TEXT_PATTERNS = Object.freeze([
  ['email address', /\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b/i],
  ['URL', /(?:https?:\/\/|\bwww\.)/i],
  ['filesystem path', /(?:\/Users\/|\/home\/|[A-Z]:\\)/i],
  ['UUID', /\b[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\b/i],
  ['phone-like number', /(?<!\w)(?:\+?\d[\s().-]*){8,}(?!\w)/],
]);

export class CommitmentLinkQualityError extends Error {
  constructor(message) {
    super(message);
    this.name = 'CommitmentLinkQualityError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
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

function roundTo(value, digits) {
  const factor = 10 ** digits;
  const scaled = value * factor;
  const rounded = Math.round(scaled);
  // Match Python banker's rounding on exact .5 ties.
  if (Math.abs(Math.abs(scaled - Math.trunc(scaled)) - 0.5) < 1e-12) {
    const floor = Math.floor(scaled);
    return (floor % 2 === 0 ? floor : floor + 1) / factor;
  }
  return rounded / factor;
}

export function loadJson(filePath, label, maximumBytes = 4 * 1024 * 1024) {
  const expanded = expandHome(filePath);
  let info;
  try {
    info = statSync(expanded);
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      throw new CommitmentLinkQualityError(`${label} not found: ${expanded}`);
    }
    throw new CommitmentLinkQualityError(`${label} could not be read: ${expanded}`);
  }
  if (!info.isFile()) {
    throw new CommitmentLinkQualityError(`${label} not found: ${expanded}`);
  }
  if (info.size > maximumBytes) {
    throw new CommitmentLinkQualityError(`${label} exceeds the size limit`);
  }
  let raw;
  try {
    raw = readFileSync(expanded);
  } catch {
    throw new CommitmentLinkQualityError(`${label} could not be read: ${expanded}`);
  }
  let text;
  try {
    text = new TextDecoder('utf-8', {fatal: true}).decode(raw);
  } catch {
    throw new CommitmentLinkQualityError(`${label} is not valid UTF-8 JSON`);
  }
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new CommitmentLinkQualityError(`duplicate key: ${error.key}`);
    }
    throw new CommitmentLinkQualityError(`${label} is not valid UTF-8 JSON`);
  }
}

export function exactObject(value, path, keys) {
  if (!isPlainObject(value)) {
    throw new CommitmentLinkQualityError(`${path} must be an object`);
  }
  const expected = new Set(keys);
  const actual = Object.keys(value);
  if (actual.length !== expected.size || actual.some(key => !expected.has(key))) {
    throw new CommitmentLinkQualityError(
      `${path} must contain exactly: ${[...expected].sort(compareCodePoints).join(', ')}`,
    );
  }
  return value;
}

export function safeId(value, path) {
  if (typeof value !== 'string' || !SAFE_ID.test(value)) {
    throw new CommitmentLinkQualityError(`${path} has an unsafe value`);
  }
  return value;
}

export function boundedText(value, path, maximum = 500) {
  if (typeof value !== 'string') {
    throw new CommitmentLinkQualityError(`${path} must be text`);
  }
  if (value !== value.trim() || value.length === 0 || value.length > maximum || value.includes('\x00')) {
    throw new CommitmentLinkQualityError(
      `${path} must contain 1 to ${maximum} trimmed safe characters`,
    );
  }
  return value;
}

export function loadPublicCorpus(filePath = PUBLIC_CORPUS_PATH) {
  const corpus = loadJson(filePath, 'public corpus', 128 * 1024);
  exactObject(corpus, 'public corpus', ['schemaVersion', 'kind', 'vocabularies', 'templates']);
  if (corpus.schemaVersion !== SCHEMA_VERSION) {
    throw new CommitmentLinkQualityError('public corpus schemaVersion is unsupported');
  }
  if (corpus.kind !== PUBLIC_CORPUS_KIND) {
    throw new CommitmentLinkQualityError('public corpus kind is invalid');
  }
  if (!isPlainObject(corpus.vocabularies) || !deepEqual(Object.keys(corpus.vocabularies).sort(), [...LANGUAGES].sort())) {
    throw new CommitmentLinkQualityError('public corpus languages are incomplete');
  }
  for (const language of LANGUAGES) {
    const vocabulary = corpus.vocabularies[language];
    if (!Array.isArray(vocabulary) || vocabulary.length !== 12) {
      throw new CommitmentLinkQualityError(
        `public corpus vocabulary ${language} must contain exactly 12 rows`,
      );
    }
    for (let index = 0; index < vocabulary.length; index += 1) {
      const row = vocabulary[index];
      exactObject(row, `public corpus vocabularies.${language}[${index}]`, ['topic', 'actionText', 'historyText']);
      for (const [key, value] of Object.entries(row)) {
        boundedText(value, `public corpus vocabularies.${language}[${index}].${key}`);
      }
    }
  }
  const expectedTemplates = [
    'ambiguousHistoryReplacement',
    'ambiguousTitle',
    'distractorEvidence',
    'distractorTitle',
    'noOverlapEvidence',
    'repeatedCommitmentEvidence',
  ];
  if (!isPlainObject(corpus.templates) || !deepEqual(Object.keys(corpus.templates).sort(), expectedTemplates)) {
    throw new CommitmentLinkQualityError('public corpus templates are incomplete');
  }
  for (const [templateName, translations] of Object.entries(corpus.templates)) {
    if (!isPlainObject(translations) || !deepEqual(Object.keys(translations).sort(), [...LANGUAGES].sort())) {
      throw new CommitmentLinkQualityError(`public corpus template ${templateName} languages are incomplete`);
    }
    for (const [language, value] of Object.entries(translations)) {
      boundedText(value, `public corpus templates.${templateName}.${language}`);
    }
  }
  return corpus;
}

function boundedIds(value, path, maximum, {allowEmpty = true} = {}) {
  if (!Array.isArray(value) || value.length > maximum) {
    throw new CommitmentLinkQualityError(`${path} must be a bounded array`);
  }
  const result = value.map((item, index) => safeId(item, `${path}[${index}]`));
  if (!allowEmpty && result.length === 0) {
    throw new CommitmentLinkQualityError(`${path} must not be empty`);
  }
  if (new Set(result).size !== result.length) {
    throw new CommitmentLinkQualityError(`${path} contains duplicates`);
  }
  return result;
}

function positiveInteger(value, path, maximum = null) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 1) {
    throw new CommitmentLinkQualityError(`${path} must be a positive integer`);
  }
  if (maximum !== null && value > maximum) {
    throw new CommitmentLinkQualityError(`${path} exceeds its limit`);
  }
  return value;
}

function validateAssignee(value, path) {
  exactObject(value, path, ['kind', 'id']);
  if (!ASSIGNEE_KINDS.has(value.kind)) {
    throw new CommitmentLinkQualityError(`${path}.kind is invalid`);
  }
  if (value.kind === 'person') {
    safeId(value.id, `${path}.id`);
  } else if (value.id !== null) {
    throw new CommitmentLinkQualityError(`${path}.id must be null for ${value.kind}`);
  }
  return value;
}

function assigneeKey(value) {
  return `${value.kind}:${value.id ?? ''}`;
}

export function validateFixture(document) {
  exactObject(document, 'fixture', ['schemaVersion', 'kind', 'generation', 'contentSource', 'cases']);
  if (document.schemaVersion !== SCHEMA_VERSION) {
    throw new CommitmentLinkQualityError('fixture schemaVersion is unsupported');
  }
  if (document.kind !== FIXTURE_KIND) {
    throw new CommitmentLinkQualityError('fixture kind is invalid');
  }
  if (document.generation !== PUBLIC_GENERATION) {
    throw new CommitmentLinkQualityError('fixture generation is not canonical');
  }
  if (document.contentSource !== PUBLIC_SOURCE) {
    throw new CommitmentLinkQualityError('fixture must contain only public synthetic material');
  }
  const {cases} = document;
  if (!Array.isArray(cases) || cases.length !== 36 || cases.length > MAXIMUM_CASES) {
    throw new CommitmentLinkQualityError('canonical fixture must contain exactly 36 cases');
  }

  const caseIds = new Set();
  const languageCounts = Object.fromEntries(LANGUAGES.map(language => [language, 0]));
  const classCounts = Object.fromEntries(CLASSES.map(name => [name, 0]));
  let linkableCount = 0;
  let abstentionCount = 0;

  for (let caseIndex = 0; caseIndex < cases.length; caseIndex += 1) {
    const item = cases[caseIndex];
    const path = `cases[${caseIndex}]`;
    exactObject(item, path, ['id', 'language', 'class', 'candidate', 'targets', 'expected']);
    const caseId = safeId(item.id, `${path}.id`);
    if (caseIds.has(caseId)) {
      throw new CommitmentLinkQualityError(`duplicate case id: ${caseId}`);
    }
    caseIds.add(caseId);
    if (!LANGUAGES.includes(item.language)) {
      throw new CommitmentLinkQualityError(`${path}.language is invalid`);
    }
    if (!CLASSES.includes(item.class)) {
      throw new CommitmentLinkQualityError(`${path}.class is invalid`);
    }
    languageCounts[item.language] += 1;
    classCounts[item.class] += 1;

    const candidate = exactObject(item.candidate, `${path}.candidate`, [
      'sourceMeetingID',
      'actionItemID',
      'language',
      'text',
      'assignee',
    ]);
    safeId(candidate.sourceMeetingID, `${path}.candidate.sourceMeetingID`);
    safeId(candidate.actionItemID, `${path}.candidate.actionItemID`);
    if (!LANGUAGES.includes(candidate.language)) {
      throw new CommitmentLinkQualityError(`${path}.candidate.language is invalid`);
    }
    boundedText(candidate.text, `${path}.candidate.text`);
    validateAssignee(candidate.assignee, `${path}.candidate.assignee`);

    const {targets} = item;
    if (!Array.isArray(targets) || targets.length < 1 || targets.length > MAXIMUM_TARGETS) {
      throw new CommitmentLinkQualityError(`${path}.targets must contain 1 to 200 targets`);
    }
    const targetIds = new Set();
    const evidenceIds = new Set();
    const targetMap = new Map();
    for (let targetIndex = 0; targetIndex < targets.length; targetIndex += 1) {
      const targetItem = targets[targetIndex];
      const targetPath = `${path}.targets[${targetIndex}]`;
      exactObject(targetItem, targetPath, [
        'id',
        'title',
        'status',
        'assignee',
        'sourceMeetingIDs',
        'evidence',
      ]);
      const targetId = safeId(targetItem.id, `${targetPath}.id`);
      if (targetIds.has(targetId)) {
        throw new CommitmentLinkQualityError(`${path}.targets contains duplicate ids`);
      }
      targetIds.add(targetId);
      targetMap.set(targetId, targetItem);
      boundedText(targetItem.title, `${targetPath}.title`);
      if (!TARGET_STATUSES.has(targetItem.status)) {
        throw new CommitmentLinkQualityError(`${targetPath}.status is invalid`);
      }
      validateAssignee(targetItem.assignee, `${targetPath}.assignee`);
      const meetings = boundedIds(targetItem.sourceMeetingIDs, `${targetPath}.sourceMeetingIDs`, MAXIMUM_RELATED_ROWS, {
        allowEmpty: false,
      });
      const {evidence} = targetItem;
      if (!Array.isArray(evidence) || evidence.length < 1 || evidence.length > MAXIMUM_RELATED_ROWS) {
        throw new CommitmentLinkQualityError(`${targetPath}.evidence must contain 1 to 20 rows`);
      }
      for (let evidenceIndex = 0; evidenceIndex < evidence.length; evidenceIndex += 1) {
        const row = evidence[evidenceIndex];
        const rowPath = `${targetPath}.evidence[${evidenceIndex}]`;
        exactObject(row, rowPath, ['id', 'meetingID', 'language', 'text']);
        const rowId = safeId(row.id, `${rowPath}.id`);
        if (evidenceIds.has(rowId)) {
          throw new CommitmentLinkQualityError(`${path}.targets contains duplicate evidence ids`);
        }
        evidenceIds.add(rowId);
        if (!meetings.includes(safeId(row.meetingID, `${rowPath}.meetingID`))) {
          throw new CommitmentLinkQualityError(
            `${rowPath}.meetingID must belong to the target source meetings`,
          );
        }
        if (!LANGUAGES.includes(row.language)) {
          throw new CommitmentLinkQualityError(`${rowPath}.language is invalid`);
        }
        boundedText(row.text, `${rowPath}.text`);
      }
    }

    const expected = exactObject(item.expected, `${path}.expected`, [
      'semanticRelevantCommitmentIDs',
      'linkableCommitmentIDs',
      'mustAbstain',
    ]);
    const semanticIds = boundedIds(
      expected.semanticRelevantCommitmentIDs,
      `${path}.expected.semanticRelevantCommitmentIDs`,
      MAXIMUM_SUGGESTIONS,
    );
    const linkableIds = boundedIds(
      expected.linkableCommitmentIDs,
      `${path}.expected.linkableCommitmentIDs`,
      MAXIMUM_SUGGESTIONS,
    );
    if (semanticIds.some(id => !targetIds.has(id))) {
      throw new CommitmentLinkQualityError(`${path} semantic truth references unknown targets`);
    }
    const semanticSet = new Set(semanticIds);
    if (linkableIds.some(id => !semanticSet.has(id))) {
      throw new CommitmentLinkQualityError(`${path} link truth must be semantically relevant`);
    }
    if (typeof expected.mustAbstain !== 'boolean') {
      throw new CommitmentLinkQualityError(`${path}.expected.mustAbstain must be boolean`);
    }
    if (expected.mustAbstain !== (linkableIds.length === 0)) {
      throw new CommitmentLinkQualityError(`${path} abstention truth disagrees with links`);
    }

    for (const targetId of linkableIds) {
      const targetItem = targetMap.get(targetId);
      if (targetItem.status !== 'confirmed') {
        throw new CommitmentLinkQualityError(`${path} linkable target must be confirmed`);
      }
      if (assigneeKey(candidate.assignee) !== assigneeKey(targetItem.assignee)) {
        throw new CommitmentLinkQualityError(`${path} linkable target must have exact ownership`);
      }
      if (candidate.assignee.kind === 'unassigned') {
        throw new CommitmentLinkQualityError(`${path} unassigned candidate cannot be linkable`);
      }
      if (targetItem.sourceMeetingIDs.includes(candidate.sourceMeetingID)) {
        throw new CommitmentLinkQualityError(`${path} linkable target cannot be same-meeting`);
      }
    }

    if (linkableIds.length > 0) {
      linkableCount += 1;
    } else {
      abstentionCount += 1;
    }
  }

  if (!deepEqual(languageCounts, {en: 12, es: 12, mixed: 12})) {
    throw new CommitmentLinkQualityError('fixture language distribution is invalid');
  }
  if (!deepEqual(classCounts, {
    continuation: 12,
    ambiguous: 3,
    'self-continuation': 3,
    'wrong-person': 3,
    'no-overlap': 3,
    'same-meeting': 3,
    'inactive-target': 3,
    'dismissed-target': 3,
    'unknown-owner': 3,
  })) {
    throw new CommitmentLinkQualityError('fixture class distribution is invalid');
  }
  if (linkableCount !== 18 || abstentionCount !== 18) {
    throw new CommitmentLinkQualityError('fixture link/abstention distribution is invalid');
  }
  return document;
}

function* privateTextRows(document) {
  for (let caseIndex = 0; caseIndex < document.cases.length; caseIndex += 1) {
    const item = document.cases[caseIndex];
    yield [`cases[${caseIndex}].candidate.text`, item.candidate.text];
    for (let targetIndex = 0; targetIndex < item.targets.length; targetIndex += 1) {
      const targetValue = item.targets[targetIndex];
      yield [`cases[${caseIndex}].targets[${targetIndex}].title`, targetValue.title];
      for (let evidenceIndex = 0; evidenceIndex < targetValue.evidence.length; evidenceIndex += 1) {
        const evidence = targetValue.evidence[evidenceIndex];
        yield [
          `cases[${caseIndex}].targets[${targetIndex}].evidence[${evidenceIndex}].text`,
          evidence.text,
        ];
      }
    }
  }
}

export function validatePrivateFixture(document) {
  exactObject(document, 'private fixture', [
    'schemaVersion',
    'kind',
    'generation',
    'contentSource',
    'anonymization',
    'cases',
  ]);
  if (document.schemaVersion !== SCHEMA_VERSION) {
    throw new CommitmentLinkQualityError('private fixture schemaVersion is unsupported');
  }
  if (document.kind !== PRIVATE_FIXTURE_KIND) {
    throw new CommitmentLinkQualityError('private fixture kind is invalid');
  }
  const generation = safeId(document.generation, 'private fixture.generation');
  if (!generation.startsWith('private-anonymized-')) {
    throw new CommitmentLinkQualityError('private fixture generation must start with private-anonymized-');
  }
  if (document.contentSource !== PRIVATE_SOURCE) {
    throw new CommitmentLinkQualityError('private fixture contentSource is invalid');
  }
  const anonymization = exactObject(document.anonymization, 'private fixture.anonymization', [
    'policy',
    'reviewStatus',
    'containsAudio',
    'containsFilePaths',
    'containsAccountIdentifiers',
    'containsDirectIdentifiers',
  ]);
  if (anonymization.policy !== PRIVATE_ANONYMIZATION_POLICY) {
    throw new CommitmentLinkQualityError('private fixture anonymization policy is invalid');
  }
  if (anonymization.reviewStatus !== PRIVATE_REVIEW_STATUS) {
    throw new CommitmentLinkQualityError('private fixture must be explicitly owner-reviewed');
  }
  for (const field of [
    'containsAudio',
    'containsFilePaths',
    'containsAccountIdentifiers',
    'containsDirectIdentifiers',
  ]) {
    if (anonymization[field] !== false) {
      throw new CommitmentLinkQualityError(`private fixture anonymization.${field} must be false`);
    }
  }

  validateFixture({
    schemaVersion: SCHEMA_VERSION,
    kind: FIXTURE_KIND,
    generation: PUBLIC_GENERATION,
    contentSource: PUBLIC_SOURCE,
    cases: document.cases,
  });
  for (const [path, value] of privateTextRows(document)) {
    for (const [label, pattern] of PRIVATE_TEXT_PATTERNS) {
      if (pattern.test(value)) {
        throw new CommitmentLinkQualityError(`${path} contains an obvious ${label}`);
      }
    }
  }
  return document;
}

function gitCheckIgnored(targetPath, label, errorPrefix) {
  const result = spawnSync('git', ['check-ignore', '--quiet', targetPath], {
    cwd: REPOSITORY_ROOT,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  if (result.error) {
    throw new CommitmentLinkQualityError(`${errorPrefix} ignore status could not be inspected`);
  }
  if (result.status !== 0) {
    throw new CommitmentLinkQualityError(`repository-local ${label} must be covered by .gitignore`);
  }
}

export function validateOwnerOnlyPrivatePath(inputPath, label) {
  const expanded = expandHome(inputPath);
  let linkStat;
  try {
    linkStat = lstatSync(expanded);
  } catch {
    throw new CommitmentLinkQualityError(`${label} must be a regular owner-only mode-0600 file`);
  }
  if (linkStat.isSymbolicLink()) {
    throw new CommitmentLinkQualityError(`${label} must not be a symbolic link`);
  }
  let resolved;
  try {
    const info = statSync(expanded);
    if (!info.isFile() || (info.mode & 0o777) !== 0o600) {
      throw new CommitmentLinkQualityError(`${label} must be a regular owner-only mode-0600 file`);
    }
    resolved = realpathSync(expanded);
  } catch (error) {
    if (error instanceof CommitmentLinkQualityError) {
      throw error;
    }
    throw new CommitmentLinkQualityError(`${label} metadata could not be inspected`);
  }
  const repoReal = resolvePathNonStrict(REPOSITORY_ROOT);
  if (isWithin(resolved, repoReal)) {
    gitCheckIgnored(resolved, label, label);
  }
  return resolved;
}

export function validatePrivateFixturePath(inputPath) {
  return validateOwnerOnlyPrivatePath(inputPath, 'private fixture');
}

function pathExistsOrSymlink(expanded) {
  try {
    lstatSync(expanded);
    return true;
  } catch {
    return false;
  }
}

export function validatePrivateDestinationPath(inputPath, label) {
  const expanded = expandHome(inputPath);
  if (pathExistsOrSymlink(expanded)) {
    throw new CommitmentLinkQualityError(`${label} already exists`);
  }
  let resolved;
  try {
    resolved = resolvePathNonStrict(expanded);
  } catch {
    throw new CommitmentLinkQualityError(`${label} destination could not be inspected`);
  }
  const repoReal = resolvePathNonStrict(REPOSITORY_ROOT);
  if (isWithin(resolved, repoReal)) {
    gitCheckIgnored(resolved, `${label} destination`, `${label} destination`);
  }
  return resolved;
}

export function validatePrivateDirectoryDestination(inputPath, label) {
  const expanded = expandHome(inputPath);
  if (pathExistsOrSymlink(expanded)) {
    throw new CommitmentLinkQualityError(`${label} already exists`);
  }
  let resolved;
  try {
    const parentInfo = statSync(dirname(expanded));
    if (!parentInfo.isDirectory()) {
      throw new CommitmentLinkQualityError(`${label} parent directory does not exist`);
    }
    resolved = resolvePathNonStrict(expanded);
  } catch (error) {
    if (error instanceof CommitmentLinkQualityError) {
      throw error;
    }
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      throw new CommitmentLinkQualityError(`${label} parent directory does not exist`);
    }
    throw new CommitmentLinkQualityError(`${label} destination could not be inspected`);
  }
  const repoReal = resolvePathNonStrict(REPOSITORY_ROOT);
  if (isWithin(resolved, repoReal)) {
    gitCheckIgnored(join(resolved, 'matrix.json'), `${label} destination`, `${label} destination`);
  }
  return resolved;
}

export function documentDigest(document) {
  return createHash('sha256').update(canonicalJson(document, 0), 'utf8').digest('hex');
}

export function fixtureDigest(document) {
  return documentDigest(document);
}

function evidenceById(item) {
  const map = new Map();
  for (const targetItem of item.targets) {
    for (const row of targetItem.evidence) {
      map.set(row.id, [targetItem, row]);
    }
  }
  return map;
}

function targetById(item) {
  return new Map(item.targets.map(targetItem => [targetItem.id, targetItem]));
}

export function validateObservations(document, fixture) {
  exactObject(document, 'observations', [
    'schemaVersion',
    'kind',
    'fixtureGeneration',
    'fixtureSHA256',
    'adapter',
    'observations',
  ]);
  if (document.schemaVersion !== SCHEMA_VERSION) {
    throw new CommitmentLinkQualityError('observation schemaVersion is unsupported');
  }
  if (document.kind !== OBSERVATION_KIND) {
    throw new CommitmentLinkQualityError('observation kind is invalid');
  }
  if (document.fixtureGeneration !== fixture.generation) {
    throw new CommitmentLinkQualityError('observation fixture generation does not match');
  }
  if (document.fixtureSHA256 !== fixtureDigest(fixture)) {
    throw new CommitmentLinkQualityError('observation fixture digest does not match');
  }
  if (typeof document.adapter !== 'string' || !SAFE_ADAPTER.test(document.adapter)) {
    throw new CommitmentLinkQualityError('observation adapter is invalid');
  }
  const {observations} = document;
  if (!Array.isArray(observations) || observations.length !== fixture.cases.length) {
    throw new CommitmentLinkQualityError('observations must contain exactly one row per case');
  }

  const cases = new Map(fixture.cases.map(item => [item.id, item]));
  const seen = new Set();
  for (let index = 0; index < observations.length; index += 1) {
    const observation = observations[index];
    const path = `observations[${index}]`;
    exactObject(observation, path, ['caseID', 'semanticHitSegmentIDs', 'suggestions']);
    const caseId = safeId(observation.caseID, `${path}.caseID`);
    if (!cases.has(caseId)) {
      throw new CommitmentLinkQualityError(`${path}.caseID is unknown`);
    }
    if (seen.has(caseId)) {
      throw new CommitmentLinkQualityError(`duplicate observation case: ${caseId}`);
    }
    seen.add(caseId);
    const item = cases.get(caseId);
    const knownEvidence = evidenceById(item);
    const hits = boundedIds(
      observation.semanticHitSegmentIDs,
      `${path}.semanticHitSegmentIDs`,
      MAXIMUM_SEMANTIC_HITS,
    );
    if (hits.some(id => !knownEvidence.has(id))) {
      throw new CommitmentLinkQualityError(`${path} semantic hits reference unknown evidence`);
    }
    const {suggestions} = observation;
    if (!Array.isArray(suggestions) || suggestions.length > MAXIMUM_SUGGESTIONS) {
      throw new CommitmentLinkQualityError(`${path}.suggestions must be bounded to three`);
    }
    const knownTargets = targetById(item);
    const suggestionIds = new Set();
    for (let suggestionIndex = 0; suggestionIndex < suggestions.length; suggestionIndex += 1) {
      const suggestion = suggestions[suggestionIndex];
      const suggestionPath = `${path}.suggestions[${suggestionIndex}]`;
      exactObject(suggestion, suggestionPath, [
        'commitmentID',
        'assignee',
        'matchedEvidenceSegmentIDs',
        'bestSemanticRank',
      ]);
      const commitmentId = safeId(suggestion.commitmentID, `${suggestionPath}.commitmentID`);
      if (!knownTargets.has(commitmentId)) {
        throw new CommitmentLinkQualityError(`${suggestionPath}.commitmentID is unknown`);
      }
      if (suggestionIds.has(commitmentId)) {
        throw new CommitmentLinkQualityError(`${path}.suggestions contains duplicates`);
      }
      suggestionIds.add(commitmentId);
      validateAssignee(suggestion.assignee, `${suggestionPath}.assignee`);
      const matched = boundedIds(
        suggestion.matchedEvidenceSegmentIDs,
        `${suggestionPath}.matchedEvidenceSegmentIDs`,
        MAXIMUM_RELATED_ROWS,
        {allowEmpty: false},
      );
      if (matched.some(id => !knownEvidence.has(id))) {
        throw new CommitmentLinkQualityError(`${suggestionPath} matched evidence references unknown rows`);
      }
      positiveInteger(
        suggestion.bestSemanticRank,
        `${suggestionPath}.bestSemanticRank`,
        MAXIMUM_SEMANTIC_HITS,
      );
    }
  }
  if (seen.size !== cases.size) {
    throw new CommitmentLinkQualityError('observations do not cover the canonical cases');
  }
  return document;
}

export function validateSimilarityObservations(document, fixture) {
  exactObject(document, 'similarity observations', [
    'schemaVersion',
    'kind',
    'fixtureGeneration',
    'fixtureSHA256',
    'adapter',
    'embeddingProfileFingerprint',
    'build',
    'commit',
    'evaluationStatus',
    'servingStatus',
    'observations',
  ]);
  if (document.schemaVersion !== SCHEMA_VERSION) {
    throw new CommitmentLinkQualityError('similarity observation schemaVersion is unsupported');
  }
  if (document.kind !== SIMILARITY_OBSERVATION_KIND) {
    throw new CommitmentLinkQualityError('similarity observation kind is invalid');
  }
  if (document.fixtureGeneration !== fixture.generation) {
    throw new CommitmentLinkQualityError('similarity observation fixture generation does not match');
  }
  if (document.fixtureSHA256 !== fixtureDigest(fixture)) {
    throw new CommitmentLinkQualityError('similarity observation fixture digest does not match');
  }
  if (typeof document.adapter !== 'string' || !SAFE_ADAPTER.test(document.adapter)) {
    throw new CommitmentLinkQualityError('similarity observation adapter is invalid');
  }
  if (
    typeof document.embeddingProfileFingerprint !== 'string'
    || !SHA256.test(document.embeddingProfileFingerprint)
  ) {
    throw new CommitmentLinkQualityError('similarity observation embedding profile fingerprint is invalid');
  }
  if (typeof document.build !== 'string' || !SAFE_BUILD.test(document.build)) {
    throw new CommitmentLinkQualityError('similarity observation build is invalid');
  }
  if (typeof document.commit !== 'string' || !FULL_COMMIT.test(document.commit)) {
    throw new CommitmentLinkQualityError('similarity observation commit is invalid');
  }
  if (document.evaluationStatus !== 'not-evaluated') {
    throw new CommitmentLinkQualityError('similarity observations must remain not-evaluated');
  }
  if (document.servingStatus !== 'not-approved') {
    throw new CommitmentLinkQualityError('similarity observations must remain not-approved');
  }

  const rawObservations = document.observations;
  if (!Array.isArray(rawObservations)) {
    throw new CommitmentLinkQualityError('similarity observations must contain an array');
  }
  const projectedRows = [];
  const fixtureCases = new Map(fixture.cases.map(item => [item.id, item]));
  for (let index = 0; index < rawObservations.length; index += 1) {
    const observation = rawObservations[index];
    const path = `similarity observations[${index}]`;
    exactObject(observation, path, ['caseID', 'semanticHits', 'suggestions']);
    const caseId = safeId(observation.caseID, `${path}.caseID`);
    if (!fixtureCases.has(caseId)) {
      throw new CommitmentLinkQualityError(`${path}.caseID is unknown`);
    }
    const hits = observation.semanticHits;
    if (!Array.isArray(hits) || hits.length > MAXIMUM_SEMANTIC_HITS) {
      throw new CommitmentLinkQualityError(
        `${path}.semanticHits must be bounded to ${MAXIMUM_SEMANTIC_HITS}`,
      );
    }
    const knownEvidence = evidenceById(fixtureCases.get(caseId));
    const seenEvidence = new Set();
    let previousSimilarity = Number.POSITIVE_INFINITY;
    const projectedIds = [];
    for (let hitIndex = 0; hitIndex < hits.length; hitIndex += 1) {
      const hit = hits[hitIndex];
      const hitPath = `${path}.semanticHits[${hitIndex}]`;
      exactObject(hit, hitPath, ['evidenceSegmentID', 'similarity']);
      const evidenceId = safeId(hit.evidenceSegmentID, `${hitPath}.evidenceSegmentID`);
      if (!knownEvidence.has(evidenceId)) {
        throw new CommitmentLinkQualityError(`${hitPath}.evidenceSegmentID is unknown`);
      }
      if (seenEvidence.has(evidenceId)) {
        throw new CommitmentLinkQualityError(`${path}.semanticHits contains duplicates`);
      }
      seenEvidence.add(evidenceId);
      const {similarity} = hit;
      if (
        typeof similarity !== 'number'
        || !Number.isFinite(similarity)
        || similarity < -1
        || similarity > 1
      ) {
        throw new CommitmentLinkQualityError(`${hitPath}.similarity must be a finite cosine value`);
      }
      if (similarity > previousSimilarity) {
        throw new CommitmentLinkQualityError(
          `${path}.semanticHits must be ordered by descending similarity`,
        );
      }
      previousSimilarity = similarity;
      projectedIds.push(evidenceId);
    }
    projectedRows.push({
      caseID: caseId,
      semanticHitSegmentIDs: projectedIds,
      suggestions: observation.suggestions,
    });
  }

  validateObservations({
    schemaVersion: SCHEMA_VERSION,
    kind: OBSERVATION_KIND,
    fixtureGeneration: document.fixtureGeneration,
    fixtureSHA256: document.fixtureSHA256,
    adapter: document.adapter,
    observations: projectedRows,
  }, fixture);
  return document;
}

export function validatePrivateSimilarityObservations(document, fixture) {
  const checkedFixture = validatePrivateFixture(fixture);
  exactObject(document, 'private similarity observations', [
    'schemaVersion',
    'kind',
    'fixtureGeneration',
    'fixtureSHA256',
    'contentSource',
    'anonymization',
    'adapter',
    'embeddingProfileFingerprint',
    'build',
    'commit',
    'evaluationStatus',
    'servingStatus',
    'observations',
  ]);
  if (document.kind !== PRIVATE_SIMILARITY_OBSERVATION_KIND) {
    throw new CommitmentLinkQualityError('private similarity observation kind is invalid');
  }
  if (document.contentSource !== PRIVATE_SOURCE) {
    throw new CommitmentLinkQualityError('private similarity observation contentSource is invalid');
  }
  if (!deepEqual(document.anonymization, checkedFixture.anonymization)) {
    throw new CommitmentLinkQualityError('private similarity anonymization provenance does not match');
  }
  const projected = {};
  for (const [key, value] of Object.entries(document)) {
    if (key !== 'contentSource' && key !== 'anonymization') {
      projected[key] = value;
    }
  }
  projected.kind = SIMILARITY_OBSERVATION_KIND;
  validateSimilarityObservations(projected, checkedFixture);
  return document;
}

function ratio(numerator, denominator) {
  return denominator ? roundTo(numerator / denominator, 6) : null;
}

function mean(values) {
  if (values.length === 0) {
    return null;
  }
  const sum = values.reduce((acc, item) => acc + item, 0);
  return roundTo(sum / values.length, 6);
}

function suggestionIsSupported(item, observation, suggestion) {
  const targetItem = targetById(item).get(suggestion.commitmentID);
  const {candidate} = item;
  const hits = observation.semanticHitSegmentIDs;
  const targetEvidence = new Set(targetItem.evidence.map(row => row.id));
  const expectedMatches = hits.filter(hit => targetEvidence.has(hit));
  return (
    targetItem.status === 'confirmed'
    && candidate.assignee.kind !== 'unassigned'
    && assigneeKey(candidate.assignee) === assigneeKey(targetItem.assignee)
    && assigneeKey(suggestion.assignee) === assigneeKey(targetItem.assignee)
    && !targetItem.sourceMeetingIDs.includes(candidate.sourceMeetingID)
    && deepEqual(suggestion.matchedEvidenceSegmentIDs, expectedMatches)
    && expectedMatches.length > 0
    && suggestion.bestSemanticRank === hits.indexOf(expectedMatches[0]) + 1
  );
}

function caseScore(item, observation) {
  const {expected} = item;
  const semanticTargets = new Set(expected.semanticRelevantCommitmentIDs);
  const linkableTargets = new Set(expected.linkableCommitmentIDs);
  const evidenceTargets = new Map();
  for (const targetItem of item.targets) {
    for (const row of targetItem.evidence) {
      evidenceTargets.set(row.id, targetItem.id);
    }
  }
  const retrievedTargets = [];
  for (const evidenceId of observation.semanticHitSegmentIDs) {
    const targetId = evidenceTargets.get(evidenceId);
    if (!retrievedTargets.includes(targetId)) {
      retrievedTargets.push(targetId);
    }
  }
  const suggestedIds = observation.suggestions.map(entry => entry.commitmentID);
  const suggestedSet = new Set(suggestedIds);
  const truePositive = [...linkableTargets].filter(id => suggestedSet.has(id)).length;
  const falsePositive = [...suggestedSet].filter(id => !linkableTargets.has(id)).length;
  const falseNegative = [...linkableTargets].filter(id => !suggestedSet.has(id)).length;
  const supported = observation.suggestions.filter(entry => suggestionIsSupported(item, observation, entry)).length;
  const retrievedSet = new Set(retrievedTargets);
  const semanticMatched = [...semanticTargets].filter(id => retrievedSet.has(id)).length;
  const semanticRecall = ratio(semanticMatched, semanticTargets.size);
  const linkRecall = ratio(truePositive, linkableTargets.size);
  return {
    caseID: item.id,
    language: item.language,
    class: item.class,
    semanticRelevantCount: semanticTargets.size,
    semanticHitAt1: semanticTargets.size > 0
      ? (retrievedTargets.length > 0 && semanticTargets.has(retrievedTargets[0]))
      : null,
    semanticTargetRecallAt20: semanticRecall,
    expectedLinkCount: linkableTargets.size,
    suggestionCount: suggestedIds.length,
    truePositive,
    falsePositive,
    falseNegative,
    linkHitAt1: linkableTargets.size > 0
      ? (suggestedIds.length > 0 && linkableTargets.has(suggestedIds[0]))
      : null,
    linkRecallAt3: linkRecall,
    abstained: suggestedIds.length === 0,
    mustAbstain: expected.mustAbstain,
    supportedSuggestionCount: supported,
    unsupportedSuggestionCount: suggestedIds.length - supported,
  };
}

function groupedMetrics(details, field, names) {
  const groups = {};
  for (const name of names) {
    const rows = details.filter(row => row[field] === name);
    const semanticRows = rows.filter(row => row.semanticRelevantCount > 0);
    const linkRows = rows.filter(row => row.expectedLinkCount > 0);
    const abstentionRows = rows.filter(row => row.mustAbstain);
    groups[name] = {
      cases: rows.length,
      semanticTargetHitAt1: mean(semanticRows.map(row => (row.semanticHitAt1 ? 1 : 0))),
      semanticTargetRecallAt20: mean(semanticRows.map(row => row.semanticTargetRecallAt20)),
      linkHitAt1: mean(linkRows.map(row => (row.linkHitAt1 ? 1 : 0))),
      linkRecallAt3: mean(linkRows.map(row => row.linkRecallAt3)),
      abstentionAccuracy: mean(abstentionRows.map(row => (row.abstained ? 1 : 0))),
    };
  }
  return groups;
}

function evaluateValidated(fixture, observationDocument, contentSource) {
  const observations = new Map(observationDocument.observations.map(row => [row.caseID, row]));
  const details = fixture.cases.map(item => caseScore(item, observations.get(item.id)));
  const truePositive = details.reduce((acc, row) => acc + row.truePositive, 0);
  const falsePositive = details.reduce((acc, row) => acc + row.falsePositive, 0);
  const falseNegative = details.reduce((acc, row) => acc + row.falseNegative, 0);
  const suggestionCount = details.reduce((acc, row) => acc + row.suggestionCount, 0);
  const supported = details.reduce((acc, row) => acc + row.supportedSuggestionCount, 0);
  const precision = ratio(truePositive, truePositive + falsePositive);
  const recall = ratio(truePositive, truePositive + falseNegative);
  const f1 = precision !== null && recall !== null && precision + recall > 0
    ? roundTo((2 * precision * recall) / (precision + recall), 6)
    : null;
  const semanticRows = details.filter(row => row.semanticRelevantCount > 0);
  const linkRows = details.filter(row => row.expectedLinkCount > 0);
  const abstentionRows = details.filter(row => row.mustAbstain);
  const scorecard = {
    schemaVersion: SCHEMA_VERSION,
    kind: SCORECARD_KIND,
    fixtureGeneration: fixture.generation,
    fixtureSHA256: fixtureDigest(fixture),
    adapter: observationDocument.adapter,
    contentSource,
    counts: {
      cases: details.length,
      semanticRelevantCases: semanticRows.length,
      linkableCases: linkRows.length,
      abstentionCases: abstentionRows.length,
      suggestions: suggestionCount,
      truePositiveSuggestions: truePositive,
      falsePositiveSuggestions: falsePositive,
      falseNegativeLinks: falseNegative,
      supportedSuggestions: supported,
      unsupportedSuggestions: suggestionCount - supported,
    },
    metrics: {
      semanticTargetHitAt1: mean(semanticRows.map(row => (row.semanticHitAt1 ? 1 : 0))),
      semanticTargetRecallAt20: mean(semanticRows.map(row => row.semanticTargetRecallAt20)),
      linkPrecision: precision,
      linkRecall: recall,
      linkF1: f1,
      linkHitAt1: mean(linkRows.map(row => (row.linkHitAt1 ? 1 : 0))),
      linkRecallAt3: mean(linkRows.map(row => row.linkRecallAt3)),
      abstentionAccuracy: mean(abstentionRows.map(row => (row.abstained ? 1 : 0))),
      falseSuggestionRate: mean(abstentionRows.map(row => (row.abstained ? 0 : 1))),
      supportedSuggestionRate: ratio(supported, suggestionCount),
    },
    byLanguage: groupedMetrics(details, 'language', LANGUAGES),
    byClass: groupedMetrics(details, 'class', CLASSES),
    qualityDecision: 'review-required',
    productDecision: 'not-evaluated',
  };
  return [scorecard, details];
}

export function evaluate(fixture, observationDocument) {
  const checkedFixture = validateFixture(fixture);
  const checkedObservations = validateObservations(observationDocument, checkedFixture);
  return evaluateValidated(checkedFixture, checkedObservations, PUBLIC_SOURCE);
}

function unscoredSimilarityProjection(document) {
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: OBSERVATION_KIND,
    fixtureGeneration: document.fixtureGeneration,
    fixtureSHA256: document.fixtureSHA256,
    adapter: document.adapter,
    observations: document.observations.map(row => ({
      caseID: row.caseID,
      semanticHitSegmentIDs: row.semanticHits.map(hit => hit.evidenceSegmentID),
      suggestions: row.suggestions,
    })),
  };
}

export function representativeSimilarityThresholds(similarities) {
  const unique = [...new Set(similarities)].sort((left, right) => left - right);
  if (unique.length === 0) {
    return [-1.0];
  }
  const thresholds = [-1.0];
  for (let index = 0; index < unique.length - 1; index += 1) {
    const lower = unique[index];
    const upper = unique[index + 1];
    const midpoint = roundTo((lower + upper) / 2, 12);
    thresholds.push(midpoint <= lower || midpoint > upper ? upper : midpoint);
  }
  const maximum = unique[unique.length - 1];
  if (maximum < 1) {
    const midpoint = roundTo((maximum + 1) / 2, 12);
    thresholds.push(midpoint <= maximum || midpoint > 1 ? 1.0 : midpoint);
  }
  return thresholds;
}

function similarityPolicyInputs(fixture, similarityDocument) {
  const unscored = unscoredSimilarityProjection(similarityDocument);
  validateObservations(unscored, fixture);
  const cases = new Map(fixture.cases.map(item => [item.id, item]));
  const scoredRows = new Map(similarityDocument.observations.map(row => [row.caseID, row]));
  const unscoredRows = new Map(unscored.observations.map(row => [row.caseID, row]));
  const suggestionScores = new Map();
  const similarities = [];
  let baselineSuggestions = 0;
  for (const [caseId, observation] of unscoredRows.entries()) {
    const item = cases.get(caseId);
    const scores = new Map(
      scoredRows.get(caseId).semanticHits.map(hit => [hit.evidenceSegmentID, hit.similarity]),
    );
    for (const suggestion of observation.suggestions) {
      if (!suggestionIsSupported(item, observation, suggestion)) {
        throw new CommitmentLinkQualityError(`case ${caseId} contains an unsupported legal suggestion`);
      }
      const bestSimilarity = Math.max(
        ...suggestion.matchedEvidenceSegmentIDs.map(evidenceId => scores.get(evidenceId)),
      );
      suggestionScores.set(`${caseId}\0${suggestion.commitmentID}`, bestSimilarity);
      similarities.push(bestSimilarity);
      baselineSuggestions += 1;
    }
  }
  return {unscored, suggestionScores, similarities, baselineSuggestions};
}

function similarityCandidate(
  fixture,
  unscored,
  suggestionScores,
  baselineSuggestions,
  threshold,
  candidateId,
) {
  const candidateRows = [];
  let changedCases = 0;
  for (const row of unscored.observations) {
    const filtered = row.suggestions.filter(
      suggestion => suggestionScores.get(`${row.caseID}\0${suggestion.commitmentID}`) >= threshold,
    );
    if (filtered.length !== row.suggestions.length) {
      changedCases += 1;
    }
    candidateRows.push({
      caseID: row.caseID,
      semanticHitSegmentIDs: row.semanticHitSegmentIDs,
      suggestions: filtered,
    });
  }
  const candidateDocument = {
    schemaVersion: unscored.schemaVersion,
    kind: unscored.kind,
    fixtureGeneration: unscored.fixtureGeneration,
    fixtureSHA256: unscored.fixtureSHA256,
    adapter: unscored.adapter,
    observations: candidateRows,
  };
  const [scorecard] = evaluateValidated(fixture, candidateDocument, fixture.contentSource);
  const admitted = scorecard.counts.suggestions;
  return {
    candidateID: candidateId,
    minimumSimilarity: threshold,
    changedCases,
    admittedSuggestions: admitted,
    rejectedSuggestions: baselineSuggestions - admitted,
    counts: scorecard.counts,
    metrics: scorecard.metrics,
    byLanguage: scorecard.byLanguage,
    byClass: scorecard.byClass,
  };
}

function replaySimilarityCandidates(fixture, similarityDocument) {
  const {unscored, suggestionScores, similarities, baselineSuggestions} = similarityPolicyInputs(
    fixture,
    similarityDocument,
  );
  const thresholds = representativeSimilarityThresholds(similarities);
  return thresholds.map((threshold, index) => similarityCandidate(
    fixture,
    unscored,
    suggestionScores,
    baselineSuggestions,
    threshold,
    `candidate-${String(index + 1).padStart(3, '0')}`,
  ));
}

function policyReplayDocument(kind, fixture, similarityDocument, candidates, anonymization = null) {
  const document = {
    schemaVersion: SCHEMA_VERSION,
    kind,
    fixtureGeneration: fixture.generation,
    fixtureSHA256: fixtureDigest(fixture),
    sourceObservationSHA256: documentDigest(similarityDocument),
    adapter: similarityDocument.adapter,
    embeddingProfileFingerprint: similarityDocument.embeddingProfileFingerprint,
    build: similarityDocument.build,
    commit: similarityDocument.commit,
    contentSource: fixture.contentSource,
    sweepGeneration: POLICY_SWEEP_GENERATION,
    policyRule: POLICY_RULE,
    candidateCount: candidates.length,
    candidates,
    evaluationStatus: 'review-required',
    selectionStatus: 'not-selected',
    productDecision: 'not-evaluated',
    servingStatus: 'not-approved',
  };
  if (anonymization !== null) {
    document.anonymization = anonymization;
  }
  return document;
}

export function replaySimilarityPolicies(fixture, similarityDocument) {
  const checkedFixture = validateFixture(fixture);
  const checkedObservations = validateSimilarityObservations(similarityDocument, checkedFixture);
  return policyReplayDocument(
    POLICY_REPLAY_KIND,
    checkedFixture,
    checkedObservations,
    replaySimilarityCandidates(checkedFixture, checkedObservations),
  );
}

export function replayPrivateSimilarityPolicies(fixture, similarityDocument) {
  const checkedFixture = validatePrivateFixture(fixture);
  const checkedObservations = validatePrivateSimilarityObservations(similarityDocument, checkedFixture);
  return policyReplayDocument(
    PRIVATE_POLICY_REPLAY_KIND,
    checkedFixture,
    checkedObservations,
    replaySimilarityCandidates(checkedFixture, checkedObservations),
    checkedFixture.anonymization,
  );
}

export function validatePolicyReplay(document, fixture, similarityDocument) {
  const expected = replaySimilarityPolicies(fixture, similarityDocument);
  if (!deepEqual(document, expected)) {
    throw new CommitmentLinkQualityError('policy replay does not match deterministic recomputation');
  }
  return document;
}

export function validatePrivatePolicyReplay(document, fixture, similarityDocument) {
  const expected = replayPrivateSimilarityPolicies(fixture, similarityDocument);
  if (!deepEqual(document, expected)) {
    throw new CommitmentLinkQualityError('private policy replay does not match deterministic recomputation');
  }
  return document;
}

function matrixAuthority(fixture, observations, replay, {includePrivateProvenance = false} = {}) {
  const authority = {
    fixtureGeneration: fixture.generation,
    fixtureSHA256: fixtureDigest(fixture),
    observationSHA256: documentDigest(observations),
    replaySHA256: documentDigest(replay),
    adapter: observations.adapter,
    candidateCount: replay.candidateCount,
  };
  if (includePrivateProvenance) {
    authority.contentSource = fixture.contentSource;
    authority.anonymization = fixture.anonymization;
  }
  return authority;
}

function matrixCandidateProjection(candidate) {
  const result = {};
  for (const [key, value] of Object.entries(candidate)) {
    if (key !== 'candidateID' && key !== 'minimumSimilarity') {
      result[key] = value;
    }
  }
  return result;
}

export function comparePublicPrivateProfile(
  publicFixtureDocument,
  publicObservations,
  publicReplay,
  privateFixtureDocument,
  privateObservations,
  privateReplay,
  {expectedBuild = null, expectedCommit = null} = {},
) {
  const checkedPublicFixture = validateFixture(publicFixtureDocument);
  if (!deepEqual(checkedPublicFixture, publicFixture())) {
    throw new CommitmentLinkQualityError('public fixture does not match the canonical authority');
  }
  const checkedPublicObservations = validateSimilarityObservations(
    publicObservations,
    checkedPublicFixture,
  );
  const checkedPublicReplay = validatePolicyReplay(
    publicReplay,
    checkedPublicFixture,
    checkedPublicObservations,
  );
  const checkedPrivateFixture = validatePrivateFixture(privateFixtureDocument);
  const checkedPrivateObservations = validatePrivateSimilarityObservations(
    privateObservations,
    checkedPrivateFixture,
  );
  const checkedPrivateReplay = validatePrivatePolicyReplay(
    privateReplay,
    checkedPrivateFixture,
    checkedPrivateObservations,
  );

  for (const field of ['embeddingProfileFingerprint', 'build', 'commit']) {
    if (checkedPublicObservations[field] !== checkedPrivateObservations[field]) {
      throw new CommitmentLinkQualityError(`public/private ${field} does not match`);
    }
  }
  if (expectedBuild !== null) {
    if (typeof expectedBuild !== 'string' || !SAFE_BUILD.test(expectedBuild)) {
      throw new CommitmentLinkQualityError('expected build is invalid');
    }
    if (checkedPublicObservations.build !== expectedBuild) {
      throw new CommitmentLinkQualityError('profile matrix build does not match the expected build');
    }
  }
  if (expectedCommit !== null) {
    if (typeof expectedCommit !== 'string' || !FULL_COMMIT.test(expectedCommit)) {
      throw new CommitmentLinkQualityError('expected commit is invalid');
    }
    if (checkedPublicObservations.commit !== expectedCommit) {
      throw new CommitmentLinkQualityError('profile matrix commit does not match the expected commit');
    }
  }

  const publicInputs = similarityPolicyInputs(checkedPublicFixture, checkedPublicObservations);
  const privateInputs = similarityPolicyInputs(checkedPrivateFixture, checkedPrivateObservations);
  const thresholds = [
    ...new Set([
      ...representativeSimilarityThresholds(publicInputs.similarities),
      ...representativeSimilarityThresholds(privateInputs.similarities),
    ]),
  ].sort((left, right) => left - right);

  const candidates = thresholds.map((threshold, index) => {
    const ordinal = String(index + 1).padStart(3, '0');
    const publicCandidate = similarityCandidate(
      checkedPublicFixture,
      publicInputs.unscored,
      publicInputs.suggestionScores,
      publicInputs.baselineSuggestions,
      threshold,
      `matrix-public-${ordinal}`,
    );
    const privateCandidate = similarityCandidate(
      checkedPrivateFixture,
      privateInputs.unscored,
      privateInputs.suggestionScores,
      privateInputs.baselineSuggestions,
      threshold,
      `matrix-private-${ordinal}`,
    );
    return {
      candidateID: `matrix-candidate-${ordinal}`,
      minimumSimilarity: threshold,
      public: matrixCandidateProjection(publicCandidate),
      private: matrixCandidateProjection(privateCandidate),
    };
  });

  return {
    schemaVersion: SCHEMA_VERSION,
    kind: PROFILE_MATRIX_KIND,
    generation: PROFILE_MATRIX_GENERATION,
    embeddingProfileFingerprint: checkedPublicObservations.embeddingProfileFingerprint,
    build: checkedPublicObservations.build,
    sourceCommit: checkedPublicObservations.commit,
    public: matrixAuthority(checkedPublicFixture, checkedPublicObservations, checkedPublicReplay),
    private: matrixAuthority(checkedPrivateFixture, checkedPrivateObservations, checkedPrivateReplay, {
      includePrivateProvenance: true,
    }),
    alignedCandidateCount: candidates.length,
    candidates,
    evaluationStatus: 'review-required',
    selectionStatus: 'not-selected',
    productDecision: 'not-evaluated',
    servingStatus: 'not-approved',
  };
}

export function validatePublicPrivateProfileMatrix(
  document,
  publicFixtureDocument,
  publicObservations,
  publicReplay,
  privateFixtureDocument,
  privateObservations,
  privateReplay,
  {expectedBuild = null, expectedCommit = null} = {},
) {
  const expected = comparePublicPrivateProfile(
    publicFixtureDocument,
    publicObservations,
    publicReplay,
    privateFixtureDocument,
    privateObservations,
    privateReplay,
    {expectedBuild, expectedCommit},
  );
  if (!deepEqual(document, expected)) {
    throw new CommitmentLinkQualityError('profile matrix does not match deterministic recomputation');
  }
  return document;
}

export function owner(kind, identifier = null) {
  return {kind, id: identifier};
}

function target(identifier, title, assignee, language, text, {status = 'confirmed', meetings = null} = {}) {
  const meetingIds = meetings ?? [`meeting-${identifier}`];
  return {
    id: identifier,
    title,
    status,
    assignee,
    sourceMeetingIDs: meetingIds,
    evidence: [{
      id: `evidence-${identifier}`,
      meetingID: meetingIds[0],
      language,
      text,
    }],
  };
}

export function publicFixture() {
  const corpus = loadPublicCorpus();
  const {vocabularies, templates} = corpus;
  const cases = [];
  const people = ['person-mara', 'person-noah', 'person-priya'];
  const classSequence = [
    'continuation', 'continuation', 'continuation', 'continuation',
    'ambiguous', 'self-continuation', 'wrong-person', 'no-overlap',
    'same-meeting', 'inactive-target', 'unknown-owner', 'dismissed-target',
  ];
  let serial = 0;
  for (const language of LANGUAGES) {
    for (let ordinal = 0; ordinal < vocabularies[language].length; ordinal += 1) {
      const vocabulary = vocabularies[language][ordinal];
      serial += 1;
      const {topic, actionText, historyText} = vocabulary;
      const caseClass = classSequence[ordinal];
      const caseId = `case-${String(serial).padStart(3, '0')}`;
      const sourceMeeting = `source-${caseId}`;
      let candidateOwner = owner('person', people[ordinal % people.length]);
      if (caseClass === 'self-continuation') {
        candidateOwner = owner('me');
      } else if (caseClass === 'unknown-owner') {
        candidateOwner = owner('unassigned');
      }
      let primaryOwner = candidateOwner;
      if (caseClass === 'wrong-person') {
        primaryOwner = owner('person', people[(ordinal + 1) % people.length]);
      } else if (caseClass === 'unknown-owner') {
        primaryOwner = owner('person', people[ordinal % people.length]);
      }
      const primaryId = `target-${caseId}-a`;
      const primaryStatus = caseClass === 'inactive-target'
        ? 'done'
        : caseClass === 'dismissed-target'
          ? 'dismissed'
          : 'confirmed';
      const primaryMeetings = caseClass === 'same-meeting' ? [sourceMeeting] : null;
      let primaryText = historyText;
      let semanticIds = [primaryId];
      let linkableIds = [primaryId];
      if (caseClass === 'no-overlap') {
        primaryText = templates.noOverlapEvidence[language];
        semanticIds = [];
        linkableIds = [];
      } else if (
        caseClass === 'wrong-person'
        || caseClass === 'same-meeting'
        || caseClass === 'inactive-target'
        || caseClass === 'dismissed-target'
        || caseClass === 'unknown-owner'
      ) {
        linkableIds = [];
      }
      const primary = target(primaryId, actionText, primaryOwner, language, primaryText, {
        status: primaryStatus,
        meetings: primaryMeetings,
      });
      if (caseClass === 'continuation' && ordinal % 4 === 1) {
        primary.evidence.push({
          id: `evidence-${primaryId}-follow-up`,
          meetingID: primary.sourceMeetingIDs[0],
          language,
          text: templates.repeatedCommitmentEvidence[language].replaceAll('{topic}', topic),
        });
      }
      const targets = [primary];
      if (caseClass === 'ambiguous') {
        const secondaryId = `target-${caseId}-b`;
        targets.push(target(
          secondaryId,
          templates.ambiguousTitle[language].replaceAll('{actionText}', actionText),
          candidateOwner,
          language,
          historyText.replaceAll('.', ` ${templates.ambiguousHistoryReplacement[language]}`),
        ));
        semanticIds.push(secondaryId);
        linkableIds.push(secondaryId);
      } else if (caseClass === 'continuation' || caseClass === 'wrong-person') {
        const distractorId = `target-${caseId}-b`;
        const distractorOwner = caseClass === 'wrong-person'
          ? candidateOwner
          : owner('person', people[(ordinal + 1) % people.length]);
        targets.push(target(
          distractorId,
          templates.distractorTitle[language],
          distractorOwner,
          language,
          templates.distractorEvidence[language],
        ));
      }
      cases.push({
        id: caseId,
        language,
        class: caseClass,
        candidate: {
          sourceMeetingID: sourceMeeting,
          actionItemID: `action-${caseId}`,
          language,
          text: actionText,
          assignee: candidateOwner,
        },
        targets,
        expected: {
          semanticRelevantCommitmentIDs: semanticIds,
          linkableCommitmentIDs: linkableIds,
          mustAbstain: linkableIds.length === 0,
        },
      });
    }
  }
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: FIXTURE_KIND,
    generation: PUBLIC_GENERATION,
    contentSource: PUBLIC_SOURCE,
    cases,
  };
}

export function controlObservations(fixture) {
  const rows = fixture.cases.map(item => {
    const targets = targetById(item);
    const semanticIds = item.expected.semanticRelevantCommitmentIDs;
    const hits = semanticIds
      .flatMap(targetId => targets.get(targetId).evidence.map(row => row.id))
      .slice(0, MAXIMUM_SEMANTIC_HITS);
    const suggestions = item.expected.linkableCommitmentIDs.map(targetId => {
      const targetValue = targets.get(targetId);
      const targetEvidence = new Set(targetValue.evidence.map(row => row.id));
      const matched = hits.filter(hit => targetEvidence.has(hit));
      return {
        commitmentID: targetId,
        assignee: targetValue.assignee,
        matchedEvidenceSegmentIDs: matched,
        bestSemanticRank: hits.indexOf(matched[0]) + 1,
      };
    });
    suggestions.sort((left, right) => {
      if (left.bestSemanticRank !== right.bestSemanticRank) {
        return left.bestSemanticRank - right.bestSemanticRank;
      }
      if (left.matchedEvidenceSegmentIDs.length !== right.matchedEvidenceSegmentIDs.length) {
        return right.matchedEvidenceSegmentIDs.length - left.matchedEvidenceSegmentIDs.length;
      }
      return compareCodePoints(left.commitmentID, right.commitmentID);
    });
    return {
      caseID: item.id,
      semanticHitSegmentIDs: hits,
      suggestions: suggestions.slice(0, MAXIMUM_SUGGESTIONS),
    };
  });
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: OBSERVATION_KIND,
    fixtureGeneration: fixture.generation,
    fixtureSHA256: fixtureDigest(fixture),
    adapter: 'research-perfect-control-v1',
    observations: rows,
  };
}

export function writeJson(filePath, document, {ownerOnly = false} = {}) {
  const expanded = expandHome(filePath);
  if (existsSync(expanded)) {
    throw new CommitmentLinkQualityError(`output already exists: ${expanded}`);
  }
  mkdirSync(dirname(expanded), {recursive: true});
  const mode = ownerOnly ? 0o600 : 0o644;
  let fd;
  try {
    fd = openSync(expanded, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, mode);
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      throw new CommitmentLinkQualityError(`output already exists: ${expanded}`);
    }
    throw error;
  }
  try {
    const payload = Buffer.from(`${JSON.stringify(document, null, 2)}\n`, 'utf8');
    let offset = 0;
    while (offset < payload.length) {
      offset += writeSync(fd, payload, offset, payload.length - offset);
    }
  } catch (error) {
    closeSync(fd);
    try {
      unlinkSync(expanded);
    } catch {
      // Ignore cleanup error.
    }
    throw error;
  }
  closeSync(fd);
  if (ownerOnly && (statSync(expanded).mode & 0o777) !== 0o600) {
    try {
      unlinkSync(expanded);
    } catch {
      // Ignore cleanup error.
    }
    throw new CommitmentLinkQualityError('owner-only output permissions are invalid');
  }
}

function parseArguments(argv) {
  if (argv.length === 0) {
    throw new CommitmentLinkQualityError('subcommand is required');
  }
  const command = argv[0];
  const rest = argv.slice(1);
  const options = {
    command,
    fixture: null,
    output: null,
    observations: null,
    replay: null,
    detailsOutput: null,
    publicFixture: null,
    publicObservations: null,
    publicReplay: null,
    privateFixture: null,
    privateObservations: null,
    privateReplay: null,
    expectedBuild: null,
    expectedCommit: null,
    matrix: null,
  };
  const flagMap = {
    '--fixture': 'fixture',
    '--output': 'output',
    '--observations': 'observations',
    '--replay': 'replay',
    '--details-output': 'detailsOutput',
    '--public-fixture': 'publicFixture',
    '--public-observations': 'publicObservations',
    '--public-replay': 'publicReplay',
    '--private-fixture': 'privateFixture',
    '--private-observations': 'privateObservations',
    '--private-replay': 'privateReplay',
    '--expected-build': 'expectedBuild',
    '--expected-commit': 'expectedCommit',
    '--matrix': 'matrix',
  };
  for (let index = 0; index < rest.length; index += 1) {
    const token = rest[index];
    if (!Object.prototype.hasOwnProperty.call(flagMap, token)) {
      throw new CommitmentLinkQualityError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= rest.length) {
      throw new CommitmentLinkQualityError(`option ${token} requires a value`);
    }
    options[flagMap[token]] = rest[index + 1];
    index += 1;
  }

  const requiredByCommand = {
    'generate-public': ['output'],
    validate: ['fixture'],
    'validate-private': ['fixture'],
    'validate-private-destination': ['output'],
    'validate-private-replay-destination': ['output'],
    'validate-profile-matrix-destination': ['output'],
    'validate-similarity': ['fixture', 'observations'],
    'validate-private-similarity': ['fixture', 'observations'],
    'replay-private-similarity': ['fixture', 'observations', 'output'],
    'validate-private-policy-replay': ['fixture', 'observations', 'replay'],
    'compare-profile-matrix': [
      'publicFixture', 'publicObservations', 'publicReplay',
      'privateFixture', 'privateObservations', 'privateReplay',
      'expectedBuild', 'expectedCommit', 'output',
    ],
    'validate-profile-matrix': [
      'publicFixture', 'publicObservations', 'publicReplay',
      'privateFixture', 'privateObservations', 'privateReplay',
      'expectedBuild', 'expectedCommit', 'matrix',
    ],
    'replay-similarity': ['fixture', 'observations', 'output'],
    'validate-policy-replay': ['fixture', 'observations', 'replay'],
    control: ['fixture'],
    evaluate: ['fixture', 'observations'],
  };
  if (!Object.prototype.hasOwnProperty.call(requiredByCommand, command)) {
    throw new CommitmentLinkQualityError(`unknown command: ${command}`);
  }
  for (const field of requiredByCommand[command]) {
    if (options[field] === null) {
      throw new CommitmentLinkQualityError(`missing required option for ${command}: ${field}`);
    }
  }
  return options;
}

export function main(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr} = {}) {
  try {
    const args = parseArguments(argv);
    if (args.command === 'generate-public') {
      const fixture = validateFixture(publicFixture());
      writeJson(args.output, fixture);
      return 0;
    }
    if (args.command === 'validate-private') {
      const fixturePath = validatePrivateFixturePath(args.fixture);
      const fixture = validatePrivateFixture(loadJson(fixturePath, 'private fixture'));
      stdout.write(`${canonicalJson({
        kind: fixture.kind,
        generation: fixture.generation,
        contentSource: fixture.contentSource,
        cases: fixture.cases.length,
        sha256: documentDigest(fixture),
        reviewStatus: fixture.anonymization.reviewStatus,
      })}\n`);
      return 0;
    }
    if (args.command === 'validate-private-destination') {
      const destination = validatePrivateDestinationPath(args.output, 'private similarity observations');
      stdout.write(`${canonicalJson({status: 'accepted', destination: basename(destination)})}\n`);
      return 0;
    }
    if (args.command === 'validate-private-replay-destination') {
      const destination = validatePrivateDestinationPath(args.output, 'private policy replay');
      stdout.write(`${canonicalJson({status: 'accepted', destination: basename(destination)})}\n`);
      return 0;
    }
    if (args.command === 'validate-profile-matrix-destination') {
      const destination = validatePrivateDirectoryDestination(args.output, 'public/private profile matrix bundle');
      stdout.write(`${canonicalJson({status: 'accepted', destination: basename(destination)})}\n`);
      return 0;
    }
    if (args.command === 'validate-private-similarity') {
      const fixturePath = validatePrivateFixturePath(args.fixture);
      const fixture = validatePrivateFixture(loadJson(fixturePath, 'private fixture'));
      const observationsPath = validateOwnerOnlyPrivatePath(args.observations, 'private similarity observations');
      const observations = validatePrivateSimilarityObservations(
        loadJson(observationsPath, 'private similarity observations'),
        fixture,
      );
      stdout.write(`${canonicalJson({
        kind: observations.kind,
        fixtureSHA256: observations.fixtureSHA256,
        contentSource: observations.contentSource,
        embeddingProfileFingerprint: observations.embeddingProfileFingerprint,
        build: observations.build,
        commit: observations.commit,
        cases: observations.observations.length,
        reviewStatus: observations.anonymization.reviewStatus,
        evaluationStatus: observations.evaluationStatus,
        servingStatus: observations.servingStatus,
      })}\n`);
      return 0;
    }
    if (args.command === 'replay-private-similarity' || args.command === 'validate-private-policy-replay') {
      const fixturePath = validatePrivateFixturePath(args.fixture);
      const fixture = validatePrivateFixture(loadJson(fixturePath, 'private fixture'));
      const observationsPath = validateOwnerOnlyPrivatePath(args.observations, 'private similarity observations');
      const observations = validatePrivateSimilarityObservations(
        loadJson(observationsPath, 'private similarity observations'),
        fixture,
      );
      let replay;
      if (args.command === 'replay-private-similarity') {
        const output = validatePrivateDestinationPath(args.output, 'private policy replay');
        replay = replayPrivateSimilarityPolicies(fixture, observations);
        writeJson(output, replay, {ownerOnly: true});
      } else {
        const replayPath = validateOwnerOnlyPrivatePath(args.replay, 'private policy replay');
        replay = validatePrivatePolicyReplay(
          loadJson(replayPath, 'private policy replay'),
          fixture,
          observations,
        );
      }
      stdout.write(`${canonicalJson({
        kind: replay.kind,
        fixtureSHA256: replay.fixtureSHA256,
        sourceObservationSHA256: replay.sourceObservationSHA256,
        candidateCount: replay.candidateCount,
        reviewStatus: replay.anonymization.reviewStatus,
        evaluationStatus: replay.evaluationStatus,
        selectionStatus: replay.selectionStatus,
        productDecision: replay.productDecision,
        servingStatus: replay.servingStatus,
      })}\n`);
      return 0;
    }
    if (args.command === 'compare-profile-matrix' || args.command === 'validate-profile-matrix') {
      const publicFixtureDocument = validateFixture(loadJson(args.publicFixture, 'public fixture'));
      if (!deepEqual(publicFixtureDocument, publicFixture())) {
        throw new CommitmentLinkQualityError('public fixture does not match the canonical authority');
      }
      const privateFixturePath = validatePrivateFixturePath(args.privateFixture);
      const privateFixtureDocument = validatePrivateFixture(loadJson(privateFixturePath, 'private fixture'));
      const artifactPaths = {
        'public observations': args.publicObservations,
        'public replay': args.publicReplay,
        'private observations': args.privateObservations,
        'private replay': args.privateReplay,
      };
      const artifacts = {};
      for (const [label, path] of Object.entries(artifactPaths)) {
        artifacts[label] = loadJson(validateOwnerOnlyPrivatePath(path, label), label);
      }
      const comparisonOptions = {
        expectedBuild: args.expectedBuild,
        expectedCommit: args.expectedCommit,
      };
      let matrix;
      if (args.command === 'compare-profile-matrix') {
        const output = validatePrivateDestinationPath(args.output, 'public/private profile matrix');
        matrix = comparePublicPrivateProfile(
          publicFixtureDocument,
          artifacts['public observations'],
          artifacts['public replay'],
          privateFixtureDocument,
          artifacts['private observations'],
          artifacts['private replay'],
          comparisonOptions,
        );
        writeJson(output, matrix, {ownerOnly: true});
      } else {
        const matrixPath = validateOwnerOnlyPrivatePath(args.matrix, 'public/private profile matrix');
        matrix = validatePublicPrivateProfileMatrix(
          loadJson(matrixPath, 'public/private profile matrix'),
          publicFixtureDocument,
          artifacts['public observations'],
          artifacts['public replay'],
          privateFixtureDocument,
          artifacts['private observations'],
          artifacts['private replay'],
          comparisonOptions,
        );
      }
      stdout.write(`${canonicalJson({
        kind: matrix.kind,
        embeddingProfileFingerprint: matrix.embeddingProfileFingerprint,
        build: matrix.build,
        sourceCommit: matrix.sourceCommit,
        alignedCandidateCount: matrix.alignedCandidateCount,
        evaluationStatus: matrix.evaluationStatus,
        selectionStatus: matrix.selectionStatus,
        productDecision: matrix.productDecision,
        servingStatus: matrix.servingStatus,
      })}\n`);
      return 0;
    }

    const fixture = validateFixture(loadJson(args.fixture, 'fixture'));
    if (!deepEqual(fixture, publicFixture())) {
      throw new CommitmentLinkQualityError('fixture does not match the reproducible canonical generation');
    }
    if (args.command === 'validate') {
      stdout.write(`${canonicalJson({
        kind: FIXTURE_KIND,
        generation: fixture.generation,
        cases: fixture.cases.length,
        sha256: fixtureDigest(fixture),
      })}\n`);
      return 0;
    }
    if (args.command === 'validate-similarity') {
      const observations = validateSimilarityObservations(
        loadJson(args.observations, 'similarity observations'),
        fixture,
      );
      stdout.write(`${canonicalJson({
        kind: observations.kind,
        fixtureSHA256: observations.fixtureSHA256,
        embeddingProfileFingerprint: observations.embeddingProfileFingerprint,
        build: observations.build,
        commit: observations.commit,
        cases: observations.observations.length,
        evaluationStatus: observations.evaluationStatus,
        servingStatus: observations.servingStatus,
      })}\n`);
      return 0;
    }
    if (args.command === 'replay-similarity' || args.command === 'validate-policy-replay') {
      const observations = validateSimilarityObservations(
        loadJson(args.observations, 'similarity observations'),
        fixture,
      );
      let replay;
      if (args.command === 'replay-similarity') {
        replay = replaySimilarityPolicies(fixture, observations);
        writeJson(args.output, replay, {ownerOnly: true});
      } else {
        replay = validatePolicyReplay(
          loadJson(args.replay, 'policy replay'),
          fixture,
          observations,
        );
      }
      stdout.write(`${canonicalJson({
        kind: replay.kind,
        sourceObservationSHA256: replay.sourceObservationSHA256,
        candidateCount: replay.candidateCount,
        evaluationStatus: replay.evaluationStatus,
        selectionStatus: replay.selectionStatus,
        productDecision: replay.productDecision,
        servingStatus: replay.servingStatus,
      })}\n`);
      return 0;
    }

    const observations = args.command === 'control'
      ? controlObservations(fixture)
      : loadJson(args.observations, 'observations');
    const [scorecard, details] = evaluate(fixture, observations);
    if (args.detailsOutput) {
      writeJson(args.detailsOutput, {
        schemaVersion: SCHEMA_VERSION,
        kind: 'commitment-link-quality-details',
        fixtureSHA256: fixtureDigest(fixture),
        adapter: observations.adapter,
        cases: details,
      }, {ownerOnly: true});
    }
    stdout.write(`${canonicalJson(scorecard)}\n`);
    return 0;
  } catch (error) {
    if (error instanceof CommitmentLinkQualityError) {
      stderr.write(`commitment-link-quality: ${error.message}\n`);
      return 64;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
