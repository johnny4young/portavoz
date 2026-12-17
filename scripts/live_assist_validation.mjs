#!/usr/bin/env node
/**
 * Validate and score the public bilingual live-assistance corpus.
 *
 * Fixture text is public synthetic. Runtime observations and scorecards are
 * content-free: stable identities, closed outcomes, timings, and process counters.
 */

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
  statSync,
  writeFileSync,
} from 'node:fs';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {
  compareCodePoints,
  DuplicateJsonKeyError,
  parseStrictJson,
} from './strict_json.mjs';

export const SCHEMA_VERSION = 1;
export const FIXTURE_KIND = 'live-assist-validation-fixture';
export const BUDGET_KIND = 'live-assist-validation-budget';
export const OBSERVATION_KIND = 'live-assist-validation-observations';
export const SCORECARD_KIND = 'live-assist-validation-scorecard';
export const GENERATION = 'public-bilingual-v1';
export const CONTENT_SOURCE = 'public-synthetic-only';
export const CANONICAL_FIXTURE_SHA256 =
  '287e77db9d9a277c3243c2ce3d7be37f1ada65379e8dae62bb1ed60aba466cb4';
export const CANONICAL_BUDGET_SHA256 =
  'a97350af7397db93e4556e3e1c002660585992e8dbfd1a17ecadd56bce3e3333';

export const SAFE_ID = /^[A-Za-z0-9][A-Za-z0-9._+-]{0,95}$/;
export const COMMIT = /^[0-9a-f]{40}$/;
export const SHA256 = /^[0-9a-f]{64}$/;
export const UUID =
  /^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

export const PROFILES = new Set(['en', 'es', 'codeSwitch', 'noisyASR']);
export const DECISIONS = new Set(['question', 'nonQuestion', 'abstain']);
export const OBSERVED_DECISIONS = new Set(['prompt', 'ignore', 'abstain']);
export const CHANNELS = new Set(['microphone', 'system', 'room']);
export const DOMAINS = new Set(['questionDetection', 'interview', 'rollingSummary', 'translation']);
export const FAULTS = new Set(['cancelBeforeResult', 'relaunch']);
export const FAULT_OUTCOMES = Object.freeze({
  cancelBeforeResult: 'cancelled',
  relaunch: 'recovered',
});
const FAULT_OUTCOME_VALUES = new Set(Object.values(FAULT_OUTCOMES));
export const THERMAL = Object.freeze(['nominal', 'fair', 'serious', 'critical']);
const THERMAL_SET = new Set(THERMAL);
export const POWER = new Set(['ac', 'battery', 'unknown']);
export const SOURCE_STATES = new Set(['clean', 'dirty']);
const LANGUAGES = new Set(['en', 'es']);

export class LiveAssistValidationError extends Error {
  constructor(message, options) {
    super(message, options);
    this.name = 'LiveAssistValidationError';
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

function roundTo(value, decimals) {
  const factor = 10 ** decimals;
  return Math.round((value + Number.EPSILON) * factor) / factor;
}

function sortKeysDeep(value) {
  if (value === null || typeof value === 'boolean' || typeof value === 'string') {
    return value;
  }
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) {
      throw new LiveAssistValidationError('document contains non-finite number');
    }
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
  throw new LiveAssistValidationError('document is not valid JSON');
}

export function loadJson(filePath, label, maximumBytes = 2_000_000) {
  const source = String(filePath);
  let st;
  try {
    st = statSync(source);
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      throw new LiveAssistValidationError(`${label} not found: ${source}`, {cause: error});
    }
    throw new LiveAssistValidationError(`${label} could not be read`, {cause: error});
  }
  if (!st.isFile()) {
    throw new LiveAssistValidationError(`${label} not found: ${source}`);
  }
  if (st.size > maximumBytes) {
    throw new LiveAssistValidationError(`${label} exceeds the size limit`);
  }
  let rawBytes;
  try {
    rawBytes = readFileSync(source);
  } catch (error) {
    throw new LiveAssistValidationError(`${label} could not be read`, {cause: error});
  }
  let decoded;
  try {
    decoded = new TextDecoder('utf-8', {fatal: true}).decode(rawBytes);
  } catch (error) {
    throw new LiveAssistValidationError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
  try {
    return parseStrictJson(decoded);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new LiveAssistValidationError(`duplicate key: ${error.key}`, {cause: error});
    }
    throw new LiveAssistValidationError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
}

export function fileSha256(filePath) {
  try {
    return createHash('sha256').update(readFileSync(String(filePath))).digest('hex');
  } catch (error) {
    throw new LiveAssistValidationError(`could not read ${filePath}`, {cause: error});
  }
}

export function shape(value, path, required) {
  if (!isPlainObject(value)) {
    throw new LiveAssistValidationError(`${path} must be an object`);
  }
  const expected = new Set(required);
  const actual = Object.keys(value);
  const missing = [...expected].filter((key) => !Object.prototype.hasOwnProperty.call(value, key));
  const extra = actual.filter((key) => !expected.has(key));
  if (missing.length > 0 || extra.length > 0) {
    const detail = [];
    if (missing.length > 0) {
      detail.push(`missing ${missing.sort(compareCodePoints).join(', ')}`);
    }
    if (extra.length > 0) {
      detail.push(`forbidden ${extra.sort(compareCodePoints).join(', ')}`);
    }
    throw new LiveAssistValidationError(`${path} shape differs: ${detail.join('; ')}`);
  }
  return value;
}

export function array(value, path, minimum = 0, maximum = 512) {
  if (!Array.isArray(value) || value.length < minimum || value.length > maximum) {
    throw new LiveAssistValidationError(`${path} must contain ${minimum} to ${maximum} values`);
  }
  return value;
}

export function text(value, path, maximum = 800) {
  if (
    typeof value !== 'string'
    || value.length === 0
    || value !== value.trim()
    || value.length > maximum
    || value.includes('\x00')
  ) {
    throw new LiveAssistValidationError(`${path} must be 1 to ${maximum} trimmed characters`);
  }
  return value;
}

export function identifier(value, path, pattern = SAFE_ID) {
  if (typeof value !== 'string' || !pattern.test(value)) {
    throw new LiveAssistValidationError(`${path} has an unsafe identity`);
  }
  return value;
}

export function enumValue(value, path, allowed) {
  if (typeof value !== 'string' || !allowed.has(value)) {
    throw new LiveAssistValidationError(
      `${path} must be one of: ${[...allowed].sort(compareCodePoints).join(', ')}`,
    );
  }
  return value;
}

export function integer(value, path, minimum = 0, maximum = null) {
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new LiveAssistValidationError(`${path} must be an integer`);
  }
  if (value < minimum || (maximum !== null && value > maximum)) {
    throw new LiveAssistValidationError(`${path} is outside its accepted range`);
  }
  return value;
}

export function number(value, path, minimum = 0, maximum = null) {
  if (typeof value !== 'number') {
    throw new LiveAssistValidationError(`${path} must be numeric`);
  }
  if (!Number.isFinite(value) || value < minimum || (maximum !== null && value > maximum)) {
    throw new LiveAssistValidationError(`${path} is outside its finite range`);
  }
  return value;
}

export function boolean(value, path) {
  if (typeof value !== 'boolean') {
    throw new LiveAssistValidationError(`${path} must be boolean`);
  }
  return value;
}

export function nullable(value, validator, path) {
  return value === null ? null : validator(value, path);
}

export function utc(value, path) {
  if (
    typeof value !== 'string'
    || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/.test(value)
    || Number.isNaN(Date.parse(value))
  ) {
    throw new LiveAssistValidationError(`${path} must be an ISO-8601 UTC instant`);
  }
  return value;
}

export function uniqueStrings(value, path, allowed = null, maximum = 512) {
  const values = array(value, path, 0, maximum).map((item, index) =>
    identifier(item, `${path}[${index}]`),
  );
  if (values.length !== new Set(values).size) {
    throw new LiveAssistValidationError(`${path} contains duplicates`);
  }
  if (allowed !== null && values.some((item) => !allowed.has(item))) {
    throw new LiveAssistValidationError(`${path} contains an unknown identity`);
  }
  return values;
}

export function validateSegment(raw, path) {
  const item = shape(raw, path, [
    'id',
    'meetingID',
    'channel',
    'text',
    'language',
    'startSeconds',
    'endSeconds',
    'isFinal',
  ]);
  const segmentId = identifier(item.id, `${path}.id`, UUID);
  const meetingId = identifier(item.meetingID, `${path}.meetingID`, UUID);
  const channel = enumValue(item.channel, `${path}.channel`, CHANNELS);
  const segmentText = text(item.text, `${path}.text`, 2_000);
  const language = enumValue(item.language, `${path}.language`, LANGUAGES);
  const start = number(item.startSeconds, `${path}.startSeconds`, 0, 86_400);
  const end = number(item.endSeconds, `${path}.endSeconds`, 0, 86_400);
  if (end < start) {
    throw new LiveAssistValidationError(`${path} has a reversed interval`);
  }
  const isFinal = boolean(item.isFinal, `${path}.isFinal`);
  return {
    id: segmentId,
    meetingID: meetingId,
    channel,
    text: segmentText,
    language,
    startSeconds: start,
    endSeconds: end,
    isFinal,
  };
}

export function validateFixture(document) {
  const root = shape(document, 'fixture', [
    'schemaVersion',
    'kind',
    'generation',
    'contentSource',
    'frozenAt',
    'questionSessions',
    'interviewScenarios',
    'rollingSummaryScenarios',
    'translationScenarios',
    'faultScenarios',
  ]);
  if (integer(root.schemaVersion, 'fixture.schemaVersion') !== SCHEMA_VERSION) {
    throw new LiveAssistValidationError('fixture.schemaVersion must be 1');
  }
  if (
    root.kind !== FIXTURE_KIND
    || root.generation !== GENERATION
    || root.contentSource !== CONTENT_SOURCE
  ) {
    throw new LiveAssistValidationError('fixture identity differs');
  }
  utc(root.frozenAt, 'fixture.frozenAt');

  const allIds = new Set();
  const admit = (value, path) => {
    if (allIds.has(value)) {
      throw new LiveAssistValidationError(`duplicate fixture identity at ${path}: ${value}`);
    }
    allIds.add(value);
    return value;
  };

  const sessions = {};
  const profileCounts = new Map();
  const decisionCounts = new Map();
  let exposure = 0.0;
  const rawSessions = array(root.questionSessions, 'fixture.questionSessions', 4, 4);
  for (let index = 0; index < rawSessions.length; index += 1) {
    const path = `fixture.questionSessions[${index}]`;
    const item = shape(rawSessions[index], path, [
      'id',
      'languageProfile',
      'durationSeconds',
      'ownerName',
      'events',
    ]);
    const sid = admit(identifier(item.id, `${path}.id`), `${path}.id`);
    const profile = enumValue(item.languageProfile, `${path}.languageProfile`, PROFILES);
    profileCounts.set(profile, (profileCounts.get(profile) ?? 0) + 1);
    const duration = number(item.durationSeconds, `${path}.durationSeconds`, 60, 14_400);
    exposure += duration;
    const owner = text(item.ownerName, `${path}.ownerName`, 80);
    const events = {};
    let priorOffset = -1.0;
    const rawEvents = array(item.events, `${path}.events`, 8, 8);
    for (let eventIndex = 0; eventIndex < rawEvents.length; eventIndex += 1) {
      const eventPath = `${path}.events[${eventIndex}]`;
      const event = shape(rawEvents[eventIndex], eventPath, [
        'id',
        'offsetSeconds',
        'channel',
        'confidence',
        'text',
        'expectedDecision',
      ]);
      const eid = admit(identifier(event.id, `${eventPath}.id`, UUID), `${eventPath}.id`);
      const offset = number(event.offsetSeconds, `${eventPath}.offsetSeconds`, 0, duration);
      if (offset <= priorOffset) {
        throw new LiveAssistValidationError(`${path}.events must have increasing offsets`);
      }
      priorOffset = offset;
      const channel = enumValue(event.channel, `${eventPath}.channel`, CHANNELS);
      const confidence = number(event.confidence, `${eventPath}.confidence`, 0, 1);
      const body = text(event.text, `${eventPath}.text`, 600);
      const expected = enumValue(event.expectedDecision, `${eventPath}.expectedDecision`, DECISIONS);
      const key = `${profile}:${expected}`;
      decisionCounts.set(key, (decisionCounts.get(key) ?? 0) + 1);
      events[eid] = {expectedDecision: expected, channel, confidence, text: body};
    }
    sessions[sid] = {profile, durationSeconds: duration, ownerName: owner, events};
  }
  if (
    profileCounts.size !== PROFILES.size
    || [...PROFILES].some((profile) => profileCounts.get(profile) !== 1)
  ) {
    throw new LiveAssistValidationError('fixture must contain each language profile exactly once');
  }
  const expectedDecisionDistribution = new Map();
  for (const profile of PROFILES) {
    expectedDecisionDistribution.set(`${profile}:question`, 3);
    expectedDecisionDistribution.set(`${profile}:nonQuestion`, 3);
    expectedDecisionDistribution.set(`${profile}:abstain`, 2);
  }
  if (
    decisionCounts.size !== expectedDecisionDistribution.size
    || [...expectedDecisionDistribution.entries()].some(([k, v]) => decisionCounts.get(k) !== v)
    || exposure !== 7_200
  ) {
    throw new LiveAssistValidationError('question ground truth distribution differs');
  }

  const scenarioSegments = (raw, path) => {
    const scenarioId = admit(identifier(raw.id, `${path}.id`), `${path}.id`);
    const segments = array(raw.segments, `${path}.segments`, 1, 64).map((item, i) =>
      validateSegment(item, `${path}.segments[${i}]`),
    );
    const segmentIds = new Set();
    for (let i = 0; i < segments.length; i += 1) {
      admit(segments[i].id, `${path}.segments[${i}].id`);
      segmentIds.add(segments[i].id);
    }
    return [scenarioId, segments, segmentIds];
  };

  const interviews = {};
  const rawInterviews = array(root.interviewScenarios, 'fixture.interviewScenarios', 7, 32);
  for (let index = 0; index < rawInterviews.length; index += 1) {
    const path = `fixture.interviewScenarios[${index}]`;
    const item = shape(rawInterviews[index], path, [
      'id',
      'segments',
      'expectedQuestionID',
      'expectedEvidenceIDs',
    ]);
    const [sid, segments, ids] = scenarioSegments(item, path);
    const questionId = nullable(
      item.expectedQuestionID,
      (val, itemPath) => identifier(val, itemPath, UUID),
      `${path}.expectedQuestionID`,
    );
    const evidence = uniqueStrings(item.expectedEvidenceIDs, `${path}.expectedEvidenceIDs`, ids);
    if (questionId !== null && !ids.has(questionId)) {
      throw new LiveAssistValidationError(`${path}.expectedQuestionID is unknown`);
    }
    if (questionId !== null && evidence.includes(questionId)) {
      throw new LiveAssistValidationError(`${path} question cannot be its own evidence`);
    }
    interviews[sid] = {segments, questionID: questionId, evidenceIDs: evidence};
  }

  const summaries = {};
  const rawSummaries = array(root.rollingSummaryScenarios, 'fixture.rollingSummaryScenarios', 5, 32);
  for (let index = 0; index < rawSummaries.length; index += 1) {
    const path = `fixture.rollingSummaryScenarios[${index}]`;
    const item = shape(rawSummaries[index], path, [
      'id',
      'language',
      'segments',
      'summarizedIDs',
      'maximumRows',
      'maximumCharacters',
      'expectedSelectedIDs',
      'expectedBacklog',
      'requiredFacts',
      'referenceSummary',
    ]);
    const [sid, segments, ids] = scenarioSegments(item, path);
    const language = enumValue(item.language, `${path}.language`, LANGUAGES);
    const summarized = uniqueStrings(item.summarizedIDs, `${path}.summarizedIDs`, ids);
    const maximumRows = integer(item.maximumRows, `${path}.maximumRows`, 1, 32);
    const maximumCharacters = integer(item.maximumCharacters, `${path}.maximumCharacters`, 1, 6_000);
    const selected = uniqueStrings(item.expectedSelectedIDs, `${path}.expectedSelectedIDs`, ids);
    const backlog = boolean(item.expectedBacklog, `${path}.expectedBacklog`);
    const facts = {};
    const rawFacts = array(item.requiredFacts, `${path}.requiredFacts`, 1, 64);
    for (let factIndex = 0; factIndex < rawFacts.length; factIndex += 1) {
      const factPath = `${path}.requiredFacts[${factIndex}]`;
      const fact = shape(rawFacts[factIndex], factPath, ['id', 'text', 'sourceSegmentIDs']);
      const fid = admit(identifier(fact.id, `${factPath}.id`), `${factPath}.id`);
      facts[fid] = {
        text: text(fact.text, `${factPath}.text`, 600),
        sourceIDs: uniqueStrings(fact.sourceSegmentIDs, `${factPath}.sourceSegmentIDs`, ids),
      };
    }
    const reference = text(item.referenceSummary, `${path}.referenceSummary`, 4_000);
    summaries[sid] = {
      language,
      segments,
      summarizedIDs: summarized,
      maximumRows,
      maximumCharacters,
      selectedIDs: selected,
      backlog,
      facts,
      referenceSummary: reference,
    };
  }

  const translations = {};
  const rawTranslations = array(root.translationScenarios, 'fixture.translationScenarios', 6, 32);
  for (let index = 0; index < rawTranslations.length; index += 1) {
    const path = `fixture.translationScenarios[${index}]`;
    const item = shape(rawTranslations[index], path, [
      'id',
      'targetLanguage',
      'segments',
      'translatedSourceTexts',
      'unsupportedIDs',
      'expectedPair',
      'expectedPendingIDs',
    ]);
    const [sid, segments, ids] = scenarioSegments(item, path);
    const target = enumValue(item.targetLanguage, `${path}.targetLanguage`, LANGUAGES);
    const translatedRaw = item.translatedSourceTexts;
    if (!isPlainObject(translatedRaw) || Object.keys(translatedRaw).some((k) => !ids.has(k))) {
      throw new LiveAssistValidationError(`${path}.translatedSourceTexts contains unknown identity`);
    }
    const translated = {};
    for (const [key, value] of Object.entries(translatedRaw)) {
      translated[key] = text(value, `${path}.translatedSourceTexts.${key}`, 2_000);
    }
    const unsupported = uniqueStrings(item.unsupportedIDs, `${path}.unsupportedIDs`, ids);
    const pairRaw = item.expectedPair;
    let pair = null;
    if (pairRaw !== null) {
      const pairItem = shape(pairRaw, `${path}.expectedPair`, ['source', 'target']);
      pair = {
        source: enumValue(pairItem.source, `${path}.expectedPair.source`, LANGUAGES),
        target: enumValue(pairItem.target, `${path}.expectedPair.target`, LANGUAGES),
      };
      if (pair.source === pair.target || pair.target !== target) {
        throw new LiveAssistValidationError(`${path}.expectedPair is invalid`);
      }
    }
    const pending = uniqueStrings(item.expectedPendingIDs, `${path}.expectedPendingIDs`, ids);
    if (pair === null && pending.length > 0) {
      throw new LiveAssistValidationError(`${path} cannot expect pending rows without a pair`);
    }
    translations[sid] = {target, segments, translated, unsupported, pair, pendingIDs: pending};
  }

  const faults = {};
  const distribution = new Map();
  const rawFaults = array(root.faultScenarios, 'fixture.faultScenarios', 8, 8);
  for (let index = 0; index < rawFaults.length; index += 1) {
    const path = `fixture.faultScenarios[${index}]`;
    const item = shape(rawFaults[index], path, [
      'id',
      'domain',
      'fault',
      'expectedOutcome',
      'maximumLatePublications',
    ]);
    const sid = admit(identifier(item.id, `${path}.id`), `${path}.id`);
    const domain = enumValue(item.domain, `${path}.domain`, DOMAINS);
    const fault = enumValue(item.fault, `${path}.fault`, FAULTS);
    const outcome = enumValue(item.expectedOutcome, `${path}.expectedOutcome`, FAULT_OUTCOME_VALUES);
    if (outcome !== FAULT_OUTCOMES[fault]) {
      throw new LiveAssistValidationError(`${path}.expectedOutcome differs`);
    }
    const maximumLate = integer(item.maximumLatePublications, `${path}.maximumLatePublications`, 0, 0);
    const key = `${domain}:${fault}`;
    distribution.set(key, (distribution.get(key) ?? 0) + 1);
    faults[sid] = {domain, fault, outcome, maximumLate};
  }
  const expectedFaultCount = DOMAINS.size * FAULTS.size;
  if (
    distribution.size !== expectedFaultCount
    || [...DOMAINS].some((d) => [...FAULTS].some((f) => distribution.get(`${d}:${f}`) !== 1))
  ) {
    throw new LiveAssistValidationError('fault matrix differs');
  }

  return {sessions, interviews, summaries, translations, faults, exposureSeconds: exposure};
}

export function validateBudget(document, fixtureChecksum) {
  const root = shape(document, 'budget', [
    'schemaVersion',
    'kind',
    'fixtureGeneration',
    'fixtureChecksum',
    'quality',
    'latency',
    'resources',
  ]);
  if (
    integer(root.schemaVersion, 'budget.schemaVersion') !== 1
    || root.kind !== BUDGET_KIND
    || root.fixtureGeneration !== GENERATION
  ) {
    throw new LiveAssistValidationError('budget identity differs');
  }
  if (identifier(root.fixtureChecksum, 'budget.fixtureChecksum', SHA256) !== fixtureChecksum) {
    throw new LiveAssistValidationError('budget.fixtureChecksum is stale');
  }
  const quality = shape(root.quality, 'budget.quality', [
    'minimumPrecision',
    'minimumRecall',
    'maximumFalsePromptsPerHour',
    'minimumAbstentionAccuracy',
    'minimumInterviewExactAccuracy',
    'minimumSummaryPolicyExactAccuracy',
    'minimumTranslationPolicyExactAccuracy',
    'minimumFaultOutcomeAccuracy',
    'maximumLatePublications',
  ]);
  const latency = shape(root.latency, 'budget.latency', [
    'maximumFirstResultMilliseconds',
    'maximumSteadyStateP95Milliseconds',
  ]);
  const resources = shape(root.resources, 'budget.resources', [
    'maximumFootprintGrowthBytes',
    'maximumThermalState',
    'energyPolicy',
  ]);
  const firstShape = shape(
    latency.maximumFirstResultMilliseconds,
    'budget.latency.maximumFirstResultMilliseconds',
    DOMAINS,
  );
  const steadyShape = shape(
    latency.maximumSteadyStateP95Milliseconds,
    'budget.latency.maximumSteadyStateP95Milliseconds',
    DOMAINS,
  );
  return {
    quality: {
      precision: number(quality.minimumPrecision, 'budget.quality.minimumPrecision', 0, 1),
      recall: number(quality.minimumRecall, 'budget.quality.minimumRecall', 0, 1),
      falsePromptsPerHour: number(
        quality.maximumFalsePromptsPerHour,
        'budget.quality.maximumFalsePromptsPerHour',
        0,
        100,
      ),
      abstention: number(
        quality.minimumAbstentionAccuracy,
        'budget.quality.minimumAbstentionAccuracy',
        0,
        1,
      ),
      interview: number(
        quality.minimumInterviewExactAccuracy,
        'budget.quality.minimumInterviewExactAccuracy',
        0,
        1,
      ),
      summary: number(
        quality.minimumSummaryPolicyExactAccuracy,
        'budget.quality.minimumSummaryPolicyExactAccuracy',
        0,
        1,
      ),
      translation: number(
        quality.minimumTranslationPolicyExactAccuracy,
        'budget.quality.minimumTranslationPolicyExactAccuracy',
        0,
        1,
      ),
      fault: number(
        quality.minimumFaultOutcomeAccuracy,
        'budget.quality.minimumFaultOutcomeAccuracy',
        0,
        1,
      ),
      late: integer(quality.maximumLatePublications, 'budget.quality.maximumLatePublications', 0, 0),
    },
    latency: {
      first: Object.fromEntries(
        Object.entries(firstShape).map(([key, value]) => [
          key,
          number(value, `budget.latency.maximumFirstResultMilliseconds.${key}`, 0.001, 60_000),
        ]),
      ),
      steady: Object.fromEntries(
        Object.entries(steadyShape).map(([key, value]) => [
          key,
          number(value, `budget.latency.maximumSteadyStateP95Milliseconds.${key}`, 0.001, 60_000),
        ]),
      ),
    },
    resources: {
      growth: integer(
        resources.maximumFootprintGrowthBytes,
        'budget.resources.maximumFootprintGrowthBytes',
        0,
        2 ** 40,
      ),
      thermal: enumValue(
        resources.maximumThermalState,
        'budget.resources.maximumThermalState',
        THERMAL_SET,
      ),
      energyPolicy: enumValue(
        resources.energyPolicy,
        'budget.resources.energyPolicy',
        new Set(['measure-only']),
      ),
    },
  };
}

export function validateObservations(document, fixture, fixtureChecksum) {
  const root = shape(document, 'observations', [
    'schemaVersion',
    'kind',
    'fixtureGeneration',
    'fixtureChecksum',
    'adapter',
    'run',
    'questionEvents',
    'interviewScenarios',
    'rollingSummaryScenarios',
    'translationScenarios',
    'faultScenarios',
    'timings',
    'resources',
  ]);
  if (
    integer(root.schemaVersion, 'observations.schemaVersion') !== 1
    || root.kind !== OBSERVATION_KIND
    || root.fixtureGeneration !== GENERATION
    || root.fixtureChecksum !== fixtureChecksum
  ) {
    throw new LiveAssistValidationError('observations identity differs');
  }
  const adapter = shape(root.adapter, 'observations.adapter', [
    'id',
    'version',
    'class',
    'installedModel',
  ]);
  const adapterValue = {
    id: identifier(adapter.id, 'observations.adapter.id'),
    version: identifier(adapter.version, 'observations.adapter.version'),
    class: enumValue(
      adapter.class,
      'observations.adapter.class',
      new Set(['released-prefilter', 'bundled-model', 'installed-model']),
    ),
    installedModel: boolean(adapter.installedModel, 'observations.adapter.installedModel'),
  };
  if ((adapterValue.class !== 'released-prefilter') !== adapterValue.installedModel) {
    throw new LiveAssistValidationError('observations adapter model identity differs');
  }
  const run = shape(root.run, 'observations.run', [
    'commit',
    'build',
    'platform',
    'osVersion',
    'architecture',
    'sourceState',
  ]);
  const runValue = {
    commit: identifier(run.commit, 'observations.run.commit', COMMIT),
    build: identifier(run.build, 'observations.run.build'),
    platform: enumValue(run.platform, 'observations.run.platform', new Set(['macos'])),
    osVersion: identifier(run.osVersion, 'observations.run.osVersion'),
    architecture: identifier(run.architecture, 'observations.run.architecture'),
    sourceState: enumValue(run.sourceState, 'observations.run.sourceState', SOURCE_STATES),
  };

  const expectedEvents = new Set();
  for (const session of Object.values(fixture.sessions)) {
    for (const eventId of Object.keys(session.events)) {
      expectedEvents.add(eventId);
    }
  }
  const question = {};
  const rawQuestions = array(
    root.questionEvents,
    'observations.questionEvents',
    expectedEvents.size,
    expectedEvents.size,
  );
  for (let index = 0; index < rawQuestions.length; index += 1) {
    const path = `observations.questionEvents[${index}]`;
    const item = shape(rawQuestions[index], path, ['eventID', 'decision']);
    const eid = identifier(item.eventID, `${path}.eventID`, UUID);
    if (Object.prototype.hasOwnProperty.call(question, eid) || !expectedEvents.has(eid)) {
      throw new LiveAssistValidationError(`${path}.eventID is duplicate or unknown`);
    }
    question[eid] = enumValue(item.decision, `${path}.decision`, OBSERVED_DECISIONS);
  }
  if (Object.keys(question).length !== expectedEvents.size) {
    throw new LiveAssistValidationError('observations.questionEvents is incomplete');
  }

  const exactScenarios = (rawRows, label, expectedSet, required, parseRow) => {
    const result = {};
    const rows = array(rawRows, label, expectedSet.size, expectedSet.size);
    for (let index = 0; index < rows.length; index += 1) {
      const path = `${label}[${index}]`;
      const item = shape(rows[index], path, required);
      const sid = identifier(item.scenarioID, `${path}.scenarioID`);
      if (Object.prototype.hasOwnProperty.call(result, sid) || !expectedSet.has(sid)) {
        throw new LiveAssistValidationError(`${path}.scenarioID is duplicate or unknown`);
      }
      result[sid] = parseRow(item, path);
    }
    if (Object.keys(result).length !== expectedSet.size) {
      throw new LiveAssistValidationError(`${label} is incomplete`);
    }
    return result;
  };

  const interviews = exactScenarios(
    root.interviewScenarios,
    'observations.interviewScenarios',
    new Set(Object.keys(fixture.interviews)),
    ['scenarioID', 'questionID', 'evidenceIDs'],
    (item, path) => ({
      questionID: nullable(
        item.questionID,
        (value, p) => identifier(value, p, UUID),
        `${path}.questionID`,
      ),
      evidenceIDs: uniqueStrings(item.evidenceIDs, `${path}.evidenceIDs`),
    }),
  );

  const summaries = exactScenarios(
    root.rollingSummaryScenarios,
    'observations.rollingSummaryScenarios',
    new Set(Object.keys(fixture.summaries)),
    [
      'scenarioID',
      'selectedIDs',
      'hasBacklog',
      'checkpointIDs',
      'checkpointLanguage',
      'checkpointCharacterCount',
    ],
    (item, path) => ({
      selectedIDs: uniqueStrings(item.selectedIDs, `${path}.selectedIDs`),
      hasBacklog: boolean(item.hasBacklog, `${path}.hasBacklog`),
      checkpointIDs: uniqueStrings(item.checkpointIDs, `${path}.checkpointIDs`),
      checkpointLanguage: enumValue(item.checkpointLanguage, `${path}.checkpointLanguage`, LANGUAGES),
      checkpointCharacterCount: integer(
        item.checkpointCharacterCount,
        `${path}.checkpointCharacterCount`,
        1,
        6_000,
      ),
    }),
  );

  const translations = exactScenarios(
    root.translationScenarios,
    'observations.translationScenarios',
    new Set(Object.keys(fixture.translations)),
    [
      'scenarioID',
      'pair',
      'pendingIDs',
      'installedAssetAction',
      'downloadableAssetAction',
      'retryDelaysMilliseconds',
      'invalidPublicationCount',
    ],
    (item, path) => ({
      pair:
        item.pair === null
          ? null
          : Object.fromEntries(
              Object.entries(shape(item.pair, `${path}.pair`, ['source', 'target'])).map(
                ([key, value]) => [key, enumValue(value, `${path}.pair.${key}`, LANGUAGES)],
              ),
            ),
      pendingIDs: uniqueStrings(item.pendingIDs, `${path}.pendingIDs`),
      installedAssetAction: enumValue(
        item.installedAssetAction,
        `${path}.installedAssetAction`,
        new Set(['translate']),
      ),
      downloadableAssetAction: enumValue(
        item.downloadableAssetAction,
        `${path}.downloadableAssetAction`,
        new Set(['requestDownloadConsent']),
      ),
      retryDelaysMilliseconds: array(
        item.retryDelaysMilliseconds,
        `${path}.retryDelaysMilliseconds`,
        5,
        5,
      ).map((value, idx) => integer(value, `${path}.retryDelaysMilliseconds[${idx}]`, 1, 8_000)),
      invalidPublicationCount: integer(
        item.invalidPublicationCount,
        `${path}.invalidPublicationCount`,
        0,
        1_000,
      ),
    }),
  );

  const faults = exactScenarios(
    root.faultScenarios,
    'observations.faultScenarios',
    new Set(Object.keys(fixture.faults)),
    ['scenarioID', 'outcome', 'latePublicationCount'],
    (item, path) => ({
      outcome: enumValue(item.outcome, `${path}.outcome`, FAULT_OUTCOME_VALUES),
      late: integer(item.latePublicationCount, `${path}.latePublicationCount`, 0, 1_000),
    }),
  );

  const timingRoot = shape(root.timings, 'observations.timings', DOMAINS);
  const timings = {};
  for (const [domain, raw] of Object.entries(timingRoot)) {
    const item = shape(raw, `observations.timings.${domain}`, [
      'firstResultMilliseconds',
      'steadyStateMilliseconds',
    ]);
    const samples = array(
      item.steadyStateMilliseconds,
      `observations.timings.${domain}.steadyStateMilliseconds`,
      5,
      512,
    ).map((value, idx) =>
      number(value, `observations.timings.${domain}.steadyStateMilliseconds[${idx}]`, 0, 60_000),
    );
    timings[domain] = {
      first: number(
        item.firstResultMilliseconds,
        `observations.timings.${domain}.firstResultMilliseconds`,
        0,
        60_000,
      ),
      samples,
    };
  }

  const resource = shape(root.resources, 'observations.resources', [
    'iterations',
    'wallDurationMilliseconds',
    'cpuTimeMilliseconds',
    'initialPhysicalFootprintBytes',
    'finalPhysicalFootprintBytes',
    'peakPhysicalFootprintBytes',
    'energyNanojoules',
    'maximumThermalState',
    'powerSource',
    'lowPowerModeEnabled',
  ]);
  const resources = {
    iterations: integer(resource.iterations, 'observations.resources.iterations', 5, 100),
    wall: number(resource.wallDurationMilliseconds, 'observations.resources.wallDurationMilliseconds', 0),
    cpu: number(resource.cpuTimeMilliseconds, 'observations.resources.cpuTimeMilliseconds', 0),
    initial: integer(
      resource.initialPhysicalFootprintBytes,
      'observations.resources.initialPhysicalFootprintBytes',
      1,
    ),
    final: integer(
      resource.finalPhysicalFootprintBytes,
      'observations.resources.finalPhysicalFootprintBytes',
      1,
    ),
    peak: integer(
      resource.peakPhysicalFootprintBytes,
      'observations.resources.peakPhysicalFootprintBytes',
      1,
    ),
    energy: integer(resource.energyNanojoules, 'observations.resources.energyNanojoules', 0),
    thermal: enumValue(
      resource.maximumThermalState,
      'observations.resources.maximumThermalState',
      THERMAL_SET,
    ),
    power: enumValue(resource.powerSource, 'observations.resources.powerSource', POWER),
    lowPower: boolean(resource.lowPowerModeEnabled, 'observations.resources.lowPowerModeEnabled'),
  };
  if (resources.peak < Math.max(resources.initial, resources.final)) {
    throw new LiveAssistValidationError('observations.resources peak is inconsistent');
  }
  for (const [domain, timing] of Object.entries(timings)) {
    if (timing.samples.length !== resources.iterations) {
      throw new LiveAssistValidationError(
        `observations.timings.${domain} sample count differs from iterations`,
      );
    }
  }
  return {
    adapter: adapterValue,
    run: runValue,
    question,
    interviews,
    summaries,
    translations,
    faults,
    timings,
    resources,
  };
}

export function ratio(numerator, denominator) {
  return denominator === 0 ? 1.0 : numerator / denominator;
}

export function nearestRank(values, percentile) {
  const ordered = [...values].sort((a, b) => a - b);
  return ordered[Math.max(0, Math.ceil(percentile * ordered.length) - 1)];
}

export function evaluate(fixture, checksum, observations, budget) {
  const expectedByEvent = {};
  for (const session of Object.values(fixture.sessions)) {
    for (const [eventId, event] of Object.entries(session.events)) {
      expectedByEvent[eventId] = event.expectedDecision;
    }
  }
  let truePositive = 0;
  let falsePositive = 0;
  let falseNegative = 0;
  let abstentions = 0;
  let correctAbstentions = 0;
  for (const [eventId, expected] of Object.entries(expectedByEvent)) {
    const observed = observations.question[eventId];
    if (expected === 'question' && observed === 'prompt') {
      truePositive += 1;
    }
    if (expected !== 'question' && observed === 'prompt') {
      falsePositive += 1;
    }
    if (expected === 'question' && observed !== 'prompt') {
      falseNegative += 1;
    }
    if (expected === 'abstain') {
      abstentions += 1;
      if (observed === 'abstain') {
        correctAbstentions += 1;
      }
    }
  }
  const precision = ratio(truePositive, truePositive + falsePositive);
  const recall = ratio(truePositive, truePositive + falseNegative);
  const abstention = ratio(correctAbstentions, abstentions);
  const falsePerHour = falsePositive / (fixture.exposureSeconds / 3_600);

  let interviewCorrect = 0;
  for (const [sid, expected] of Object.entries(fixture.interviews)) {
    if (
      observations.interviews[sid].questionID === expected.questionID
      && deepEqual(observations.interviews[sid].evidenceIDs, expected.evidenceIDs)
    ) {
      interviewCorrect += 1;
    }
  }
  let summaryCorrect = 0;
  for (const [sid, expected] of Object.entries(fixture.summaries)) {
    const obs = observations.summaries[sid];
    if (
      deepEqual(obs.selectedIDs, expected.selectedIDs)
      && obs.hasBacklog === expected.backlog
      && deepEqual(obs.checkpointIDs, expected.selectedIDs)
      && obs.checkpointLanguage === expected.language
      && obs.checkpointCharacterCount <= 6_000
    ) {
      summaryCorrect += 1;
    }
  }
  let translationCorrect = 0;
  for (const [sid, expected] of Object.entries(fixture.translations)) {
    const obs = observations.translations[sid];
    if (
      deepEqual(obs.pair, expected.pair)
      && deepEqual(obs.pendingIDs, expected.pendingIDs)
      && obs.installedAssetAction === 'translate'
      && obs.downloadableAssetAction === 'requestDownloadConsent'
      && deepEqual(obs.retryDelaysMilliseconds, [1_000, 2_000, 4_000, 8_000, 8_000])
      && obs.invalidPublicationCount === 0
    ) {
      translationCorrect += 1;
    }
  }
  let faultCorrect = 0;
  let late = 0;
  for (const [sid, expected] of Object.entries(fixture.faults)) {
    if (observations.faults[sid].outcome === expected.outcome) {
      faultCorrect += 1;
    }
    late += observations.faults[sid].late;
  }

  const timingMetrics = {};
  for (const [domain, value] of Object.entries(observations.timings)) {
    timingMetrics[domain] = {
      firstResultMilliseconds: roundTo(value.first, 6),
      steadyStateP50Milliseconds: roundTo(nearestRank(value.samples, 0.5), 6),
      steadyStateP95Milliseconds: roundTo(nearestRank(value.samples, 0.95), 6),
      sampleCount: value.samples.length,
    };
  }
  const metrics = {
    questionPrecision: roundTo(precision, 6),
    questionRecall: roundTo(recall, 6),
    falsePromptsPerHour: roundTo(falsePerHour, 6),
    abstentionAccuracy: roundTo(abstention, 6),
    interviewExactAccuracy: roundTo(ratio(interviewCorrect, Object.keys(fixture.interviews).length), 6),
    summaryPolicyExactAccuracy: roundTo(ratio(summaryCorrect, Object.keys(fixture.summaries).length), 6),
    translationPolicyExactAccuracy: roundTo(
      ratio(translationCorrect, Object.keys(fixture.translations).length),
      6,
    ),
    faultOutcomeAccuracy: roundTo(ratio(faultCorrect, Object.keys(fixture.faults).length), 6),
    latePublicationCount: late,
    timing: timingMetrics,
    resources: {
      iterations: observations.resources.iterations,
      wallDurationMilliseconds: roundTo(observations.resources.wall, 6),
      cpuTimeMilliseconds: roundTo(observations.resources.cpu, 6),
      initialPhysicalFootprintBytes: observations.resources.initial,
      finalPhysicalFootprintBytes: observations.resources.final,
      peakPhysicalFootprintBytes: observations.resources.peak,
      footprintGrowthBytes: Math.max(0, observations.resources.final - observations.resources.initial),
      energyNanojoules: observations.resources.energy,
      maximumThermalState: observations.resources.thermal,
      powerSource: observations.resources.power,
      lowPowerModeEnabled: observations.resources.lowPower,
    },
  };

  const quality = budget.quality;
  const gates = {
    questionPrecision: precision >= quality.precision,
    questionRecall: recall >= quality.recall,
    falsePromptsPerHour: falsePerHour <= quality.falsePromptsPerHour,
    abstentionAccuracy: abstention >= quality.abstention,
    interviewExactAccuracy: metrics.interviewExactAccuracy >= quality.interview,
    summaryPolicyExactAccuracy: metrics.summaryPolicyExactAccuracy >= quality.summary,
    translationPolicyExactAccuracy: metrics.translationPolicyExactAccuracy >= quality.translation,
    faultOutcomeAccuracy: metrics.faultOutcomeAccuracy >= quality.fault,
    noLatePublication: late <= quality.late,
  };
  for (const domain of DOMAINS) {
    gates[`${domain}FirstResultLatency`] =
      observations.timings[domain].first <= budget.latency.first[domain];
    gates[`${domain}SteadyStateLatency`] =
      nearestRank(observations.timings[domain].samples, 0.95) <= budget.latency.steady[domain];
  }
  const maximumThermalRank = THERMAL.indexOf(budget.resources.thermal);
  gates.footprintGrowth = metrics.resources.footprintGrowthBytes <= budget.resources.growth;
  gates.thermalState = THERMAL.indexOf(observations.resources.thermal) <= maximumThermalRank;

  const target = Object.values(gates).every(Boolean) ? 'pass' : 'belowTarget';
  const authority =
    observations.run.sourceState === 'clean'
    && observations.resources.thermal === 'nominal'
    && observations.resources.power === 'ac'
    && !observations.resources.lowPower
      ? 'controlled-local'
      : 'informational';

  return {
    schemaVersion: 1,
    kind: SCORECARD_KIND,
    fixture: {
      generation: GENERATION,
      sha256: checksum,
      questionEventCount: Object.keys(expectedByEvent).length,
      exposureSeconds: fixture.exposureSeconds,
      interviewScenarioCount: Object.keys(fixture.interviews).length,
      summaryScenarioCount: Object.keys(fixture.summaries).length,
      translationScenarioCount: Object.keys(fixture.translations).length,
      faultScenarioCount: Object.keys(fixture.faults).length,
    },
    adapter: observations.adapter,
    run: observations.run,
    measurementStatus: 'complete',
    servingCandidateStatus: target,
    authority,
    gates,
    metrics,
    energyBudget: 'measureOnly',
    summaryContentQuality: 'separateInstalledModelLaneRequired',
    translationContentQuality: 'separateInstalledModelLaneRequired',
    fieldEvidence: 'notEvaluated',
  };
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

export function writeJson(filePath, document) {
  const target = String(filePath);
  const parent = dirname(target);
  mkdirSync(parent, {recursive: true, mode: 0o700});
  chmodSync(parent, 0o700);
  if (pathExistsOrSymlink(target)) {
    throw new LiveAssistValidationError(`output already exists: ${target}`);
  }
  const encoded = Buffer.from(`${JSON.stringify(sortKeysDeep(document), null, 2)}\n`, 'utf8');
  const temporary = join(parent, `.${basename(target)}.${process.pid}.tmp`);
  let fd = null;
  try {
    fd = openSync(temporary, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    writeFileSync(fd, encoded);
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    try {
      linkSync(temporary, target);
    } catch (error) {
      if (error && error.code === 'EEXIST') {
        throw new LiveAssistValidationError(`output already exists: ${target}`, {cause: error});
      }
      throw error;
    }
    const dirFd = openSync(parent, constants.O_RDONLY);
    try {
      fsyncSync(dirFd);
    } finally {
      closeSync(dirFd);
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

export function parseArgs(argv) {
  if (!argv || argv.length === 0) {
    throw new LiveAssistValidationError('command is required (verify-public, score)');
  }
  const command = argv[0];
  if (command !== 'verify-public' && command !== 'score') {
    throw new LiveAssistValidationError(`unknown command: ${command}`);
  }
  const parsed = {command, requireTargets: false};
  const valueFlags =
    command === 'verify-public'
      ? new Map([
          ['--fixture', 'fixture'],
          ['--budget', 'budget'],
        ])
      : new Map([
          ['--fixture', 'fixture'],
          ['--budget', 'budget'],
          ['--observations', 'observations'],
          ['--output', 'output'],
        ]);
  for (let index = 1; index < argv.length; index += 1) {
    const token = argv[index];
    if (command === 'score' && token === '--require-targets') {
      parsed.requireTargets = true;
      continue;
    }
    let flag = token;
    let value;
    const eqIndex = token.indexOf('=');
    if (eqIndex !== -1) {
      flag = token.slice(0, eqIndex);
      value = token.slice(eqIndex + 1);
    } else {
      if (index + 1 >= argv.length) {
        throw new LiveAssistValidationError(`option ${flag} requires a value`);
      }
      index += 1;
      value = argv[index];
    }
    if (!valueFlags.has(flag)) {
      throw new LiveAssistValidationError(`unrecognized argument: ${flag}`);
    }
    parsed[valueFlags.get(flag)] = value;
  }
  for (const [flag, key] of valueFlags.entries()) {
    if (parsed[key] === undefined) {
      throw new LiveAssistValidationError(`missing required option ${flag}`);
    }
  }
  return parsed;
}

export function main(
  argv = process.argv.slice(2),
  {stdout = process.stdout, stderr = process.stderr} = {},
) {
  try {
    const args = parseArgs(argv);
    const fixtureChecksum = fileSha256(args.fixture);
    const fixture = validateFixture(loadJson(args.fixture, 'fixture'));
    const budget = validateBudget(loadJson(args.budget, 'budget'), fixtureChecksum);
    if (args.command === 'verify-public') {
      if (fixtureChecksum !== CANONICAL_FIXTURE_SHA256) {
        throw new LiveAssistValidationError('canonical fixture checksum differs');
      }
      const budgetChecksum = fileSha256(args.budget);
      if (budgetChecksum !== CANONICAL_BUDGET_SHA256) {
        throw new LiveAssistValidationError('canonical budget checksum differs');
      }
      const summary = {
        faults: Object.keys(fixture.faults).length,
        generation: GENERATION,
        interviews: Object.keys(fixture.interviews).length,
        kind: FIXTURE_KIND,
        questionEvents: Object.values(fixture.sessions).reduce(
          (sum, item) => sum + Object.keys(item.events).length,
          0,
        ),
        sha256: fixtureChecksum,
        summaries: Object.keys(fixture.summaries).length,
        translations: Object.keys(fixture.translations).length,
      };
      stdout.write(`${JSON.stringify(sortKeysDeep(summary))}\n`);
      return 0;
    }
    const observations = validateObservations(
      loadJson(args.observations, 'observations'),
      fixture,
      fixtureChecksum,
    );
    const scorecard = evaluate(fixture, fixtureChecksum, observations, budget);
    writeJson(args.output, scorecard);
    stdout.write(
      `${scorecard.measurementStatus} / ${scorecard.servingCandidateStatus} -> ${args.output}\n`,
    );
    return args.requireTargets && scorecard.servingCandidateStatus !== 'pass' ? 1 : 0;
  } catch (error) {
    if (error instanceof LiveAssistValidationError) {
      stderr.write(`live-assist-validation: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
