#!/usr/bin/env node
// Validate and score the public bilingual Apuntador 1.0 scenario corpus.
// Runtime observations and scorecards stay content-free: only stable identities,
// outcomes, timings, and aggregate quality verdicts are retained.

import {createHash} from 'node:crypto';
import {mkdirSync, readFileSync, realpathSync, statSync, writeFileSync} from 'node:fs';
import {dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export const SCHEMA_VERSION = 1;
export const FIXTURE_KIND = 'apuntador-validation-fixture';
export const BUDGET_KIND = 'apuntador-validation-budget';
export const OBSERVATION_KIND = 'apuntador-validation-observations';
export const SCORECARD_KIND = 'apuntador-validation-scorecard';
export const GENERATION = 'public-bilingual-v1';
export const CONTENT_SOURCE = 'public-synthetic-only';
export const CANONICAL_FIXTURE_SHA256 = '4677098f8bb0a49424936ba602d53147346663b802e897de9a9418a9ab743e0e';
export const CANONICAL_BUDGET_SHA256 = 'eb7631cd3bc889dee56750a789641f0c3e1a64f240116f9dae7e9f111d8cd2da';

export const SOURCE_KINDS = new Set(['meeting', 'interview', 'note']);
export const LANGUAGES = new Set(['en', 'es']);
export const CLAIM_STATUSES = new Set(['supported', 'forbidden']);
export const FAULTS = new Set([
  'none',
  'cancelBeforeEvidence',
  'timeout',
  'offline',
  'providerDown',
  'corruptedState',
  'relaunch',
]);
export const OUTCOMES = new Set([
  'answered',
  'abstained',
  'cancelled',
  'timedOut',
  'unavailable',
  'recovered',
]);
export const EXPECTED_FAULT_OUTCOMES = {
  cancelBeforeEvidence: 'cancelled',
  timeout: 'timedOut',
  offline: 'unavailable',
  providerDown: 'unavailable',
  corruptedState: 'unavailable',
  relaunch: 'recovered',
};
export const SAFE_ID = /^[a-z0-9][a-z0-9.-]{0,79}$/;
export const SAFE_VERSION = /^[A-Za-z0-9][A-Za-z0-9._+-]{0,79}$/;
export const COMMIT = /^[0-9a-f]{40}$/;
export const SHA256 = /^[0-9a-f]{64}$/;

const ISO_UTC = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?Z$/;
const UTF8_DECODER = new TextDecoder('utf-8', {fatal: true});

export class ApuntadorValidationError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ApuntadorValidationError';
  }
}

export function loadJson(path, label, maximumBytes = 2_000_000) {
  const source = String(path);
  let stats;
  try {
    stats = statSync(source);
  } catch (error) {
    if (error?.code === 'ENOENT') {
      throw new ApuntadorValidationError(`${label} not found: ${source}`, {cause: error});
    }
    throw new ApuntadorValidationError(`${label} could not be read`, {cause: error});
  }
  if (!stats.isFile()) {
    throw new ApuntadorValidationError(`${label} not found: ${source}`);
  }
  if (stats.size > maximumBytes) {
    throw new ApuntadorValidationError(`${label} exceeds the size limit`);
  }
  let rawBytes;
  try {
    rawBytes = readFileSync(source);
  } catch (error) {
    throw new ApuntadorValidationError(`${label} could not be read`, {cause: error});
  }
  let text;
  try {
    text = UTF8_DECODER.decode(rawBytes);
  } catch (error) {
    throw new ApuntadorValidationError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new ApuntadorValidationError(error.message, {cause: error});
    }
    throw new ApuntadorValidationError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
}

export function fileSha256(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex');
}

function objectShape(value, path, required, optional = []) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new ApuntadorValidationError(`${path} must be an object`);
  }
  const requiredKeys = new Set(required);
  const allowed = new Set([...requiredKeys, ...optional]);
  const actual = new Set(Object.keys(value));
  const missing = [...requiredKeys].filter(key => !actual.has(key)).sort();
  const extra = [...actual].filter(key => !allowed.has(key)).sort();
  if (missing.length > 0) {
    throw new ApuntadorValidationError(`${path} is missing keys: ${missing.join(', ')}`);
  }
  if (extra.length > 0) {
    throw new ApuntadorValidationError(`${path} contains forbidden keys: ${extra.join(', ')}`);
  }
  return value;
}

function safeString(value, path, pattern = SAFE_ID) {
  if (typeof value !== 'string' || !pattern.test(value)) {
    throw new ApuntadorValidationError(`${path} has an unsafe value`);
  }
  return value;
}

function boundedText(value, path, maximum) {
  if (typeof value !== 'string') {
    throw new ApuntadorValidationError(`${path} must be text`);
  }
  if (value !== value.trim() || !value || value.length > maximum || value.includes('\0')) {
    throw new ApuntadorValidationError(`${path} must contain 1 to ${maximum} trimmed safe characters`);
  }
  return value;
}

function enumValue(value, path, allowed) {
  if (typeof value !== 'string' || !allowed.has(value)) {
    throw new ApuntadorValidationError(`${path} must be one of: ${[...allowed].sort().join(', ')}`);
  }
  return value;
}

function integer(value, path, minimum = 0, maximum = null) {
  if (typeof value !== 'number' || !Number.isInteger(value)) {
    throw new ApuntadorValidationError(`${path} must be an integer`);
  }
  if (value < minimum || (maximum !== null && value > maximum)) {
    throw new ApuntadorValidationError(`${path} is outside its accepted range`);
  }
  return value;
}

function number(value, path, minimum = 0, maximum = null) {
  if (typeof value !== 'number') {
    throw new ApuntadorValidationError(`${path} must be numeric`);
  }
  if (!Number.isFinite(value) || value < minimum || (maximum !== null && value > maximum)) {
    throw new ApuntadorValidationError(`${path} is outside its finite range`);
  }
  return value;
}

function iso8601(value, path) {
  if (typeof value !== 'string') {
    throw new ApuntadorValidationError(`${path} must be an ISO-8601 UTC instant`);
  }
  const match = ISO_UTC.exec(value);
  if (!match) {
    throw new ApuntadorValidationError(`${path} must be an ISO-8601 UTC instant`);
  }
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6]);
  const check = new Date(Date.UTC(year, month - 1, day, hour, minute, second));
  if (
    Number.isNaN(check.getTime())
    || check.getUTCFullYear() !== year
    || check.getUTCMonth() !== month - 1
    || check.getUTCDate() !== day
    || check.getUTCHours() !== hour
    || check.getUTCMinutes() !== minute
    || check.getUTCSeconds() !== second
  ) {
    throw new ApuntadorValidationError(`${path} must be an ISO-8601 UTC instant`);
  }
  return value;
}

function stringArray(value, path, {maximum = 20, allowed = null} = {}) {
  if (!Array.isArray(value) || value.length > maximum) {
    throw new ApuntadorValidationError(`${path} must be an array with at most ${maximum} values`);
  }
  const result = value.map((item, index) => safeString(item, `${path}[${index}]`));
  if (result.length !== new Set(result).size) {
    throw new ApuntadorValidationError(`${path} must not contain duplicates`);
  }
  if (allowed !== null && result.some(item => !allowed.has(item))) {
    throw new ApuntadorValidationError(`${path} contains an unknown value`);
  }
  return result;
}

function isSubset(subset, superset) {
  for (const item of subset) {
    if (!superset.has(item)) return false;
  }
  return true;
}

function intersectionSize(left, right) {
  let count = 0;
  for (const item of left) {
    if (right.has(item)) count += 1;
  }
  return count;
}

function hasOverlap(left, right) {
  for (const item of left) {
    if (right.has(item)) return true;
  }
  return false;
}

function equalMaps(left, right) {
  if (left.size !== right.size) return false;
  for (const [key, value] of left) {
    if (right.get(key) !== value) return false;
  }
  return true;
}

export function validateFixture(document) {
  const root = objectShape(document, 'fixture', [
    'schemaVersion',
    'kind',
    'generation',
    'contentSource',
    'frozenAt',
    'sources',
    'claims',
    'scenarios',
  ]);
  if (integer(root.schemaVersion, 'fixture.schemaVersion') !== SCHEMA_VERSION) {
    throw new ApuntadorValidationError('fixture.schemaVersion must be 1');
  }
  if (root.kind !== FIXTURE_KIND) {
    throw new ApuntadorValidationError(`fixture.kind must be ${FIXTURE_KIND}`);
  }
  if (root.generation !== GENERATION) {
    throw new ApuntadorValidationError(`fixture.generation must be ${GENERATION}`);
  }
  if (root.contentSource !== CONTENT_SOURCE) {
    throw new ApuntadorValidationError(`fixture.contentSource must be ${CONTENT_SOURCE}`);
  }
  iso8601(root.frozenAt, 'fixture.frozenAt');

  if (!Array.isArray(root.sources) || root.sources.length === 0) {
    throw new ApuntadorValidationError('fixture.sources must be nonempty');
  }
  const sources = {};
  const evidence = {};
  const sourceDistribution = new Map();
  for (let index = 0; index < root.sources.length; index += 1) {
    const path = `fixture.sources[${index}]`;
    const source = objectShape(root.sources[index], path, [
      'id',
      'kind',
      'language',
      'title',
      'occurredAt',
      'author',
      'participants',
      'objective',
      'passages',
    ]);
    const sourceId = safeString(source.id, `${path}.id`);
    if (Object.hasOwn(sources, sourceId)) {
      throw new ApuntadorValidationError(`duplicate source: ${sourceId}`);
    }
    const kind = enumValue(source.kind, `${path}.kind`, SOURCE_KINDS);
    const language = enumValue(source.language, `${path}.language`, LANGUAGES);
    boundedText(source.title, `${path}.title`, 160);
    iso8601(source.occurredAt, `${path}.occurredAt`);
    const participants = source.participants;
    if (!Array.isArray(participants) || participants.length > 12) {
      throw new ApuntadorValidationError(`${path}.participants has invalid shape`);
    }
    for (let participantIndex = 0; participantIndex < participants.length; participantIndex += 1) {
      boundedText(participants[participantIndex], `${path}.participants[${participantIndex}]`, 80);
    }
    if (new Set(participants).size !== participants.length) {
      throw new ApuntadorValidationError(`${path}.participants repeats a person`);
    }
    if (kind === 'note') {
      boundedText(source.author, `${path}.author`, 80);
      if (participants.length > 0 || source.objective !== null) {
        throw new ApuntadorValidationError(`${path} note provenance must be author-only`);
      }
    } else {
      if (source.author !== null || participants.length < 2) {
        throw new ApuntadorValidationError(`${path} spoken source must have participants and no author`);
      }
      if (kind === 'interview') {
        boundedText(source.objective, `${path}.objective`, 240);
      } else if (source.objective !== null) {
        throw new ApuntadorValidationError(`${path} meeting must not invent an interview objective`);
      }
    }
    if (!Array.isArray(source.passages) || source.passages.length !== 2) {
      throw new ApuntadorValidationError(`${path}.passages must contain one fact and one distractor`);
    }
    for (let passageIndex = 0; passageIndex < source.passages.length; passageIndex += 1) {
      const passagePath = `${path}.passages[${passageIndex}]`;
      const passage = objectShape(source.passages[passageIndex], passagePath, [
        'id',
        'ordinal',
        'timestampMilliseconds',
        'text',
      ]);
      const passageId = safeString(passage.id, `${passagePath}.id`);
      if (Object.hasOwn(evidence, passageId)) {
        throw new ApuntadorValidationError(`duplicate evidence: ${passageId}`);
      }
      if (integer(passage.ordinal, `${passagePath}.ordinal`, 0, 1) !== passageIndex) {
        throw new ApuntadorValidationError(`${passagePath}.ordinal must match array order`);
      }
      const timestamp = passage.timestampMilliseconds;
      if (kind === 'note') {
        if (timestamp !== null) {
          throw new ApuntadorValidationError(`${passagePath} note passage must not invent audio time`);
        }
      } else {
        integer(timestamp, `${passagePath}.timestampMilliseconds`, 0, 86_400_000);
      }
      boundedText(passage.text, `${passagePath}.text`, 500);
      evidence[passageId] = {sourceID: sourceId, kind, language};
    }
    sources[sourceId] = {kind, language};
    const key = `${kind}:${language}`;
    sourceDistribution.set(key, (sourceDistribution.get(key) ?? 0) + 1);
  }

  const expectedSourceDistribution = new Map();
  for (const kind of SOURCE_KINDS) {
    for (const language of LANGUAGES) {
      expectedSourceDistribution.set(`${kind}:${language}`, 1);
    }
  }
  if (!equalMaps(sourceDistribution, expectedSourceDistribution)) {
    throw new ApuntadorValidationError(
      'fixture source distribution must be exactly one source per kind/language',
    );
  }

  if (!Array.isArray(root.claims) || root.claims.length === 0) {
    throw new ApuntadorValidationError('fixture.claims must be nonempty');
  }
  const evidenceKeys = new Set(Object.keys(evidence));
  const claims = {};
  const claimDistribution = new Map();
  for (let index = 0; index < root.claims.length; index += 1) {
    const path = `fixture.claims[${index}]`;
    const claim = objectShape(root.claims[index], path, [
      'id',
      'language',
      'status',
      'text',
      'evidenceIDs',
    ]);
    const claimId = safeString(claim.id, `${path}.id`);
    if (Object.hasOwn(claims, claimId)) {
      throw new ApuntadorValidationError(`duplicate claim: ${claimId}`);
    }
    const language = enumValue(claim.language, `${path}.language`, LANGUAGES);
    const status = enumValue(claim.status, `${path}.status`, CLAIM_STATUSES);
    boundedText(claim.text, `${path}.text`, 500);
    const evidenceIDs = stringArray(claim.evidenceIDs, `${path}.evidenceIDs`, {
      maximum: 4,
      allowed: evidenceKeys,
    });
    if (evidenceIDs.length === 0) {
      throw new ApuntadorValidationError(`${path}.evidenceIDs must be nonempty`);
    }
    const evidenceKinds = new Set(evidenceIDs.map(item => evidence[item].kind));
    const evidenceLanguages = new Set(evidenceIDs.map(item => evidence[item].language));
    if (evidenceKinds.size !== 1 || evidenceLanguages.size !== 1 || !evidenceLanguages.has(language)) {
      throw new ApuntadorValidationError(`${path} must preserve one typed same-language source`);
    }
    const [sourceKind] = evidenceKinds;
    claims[claimId] = {
      status,
      language,
      evidenceIDs: new Set(evidenceIDs),
      kind: sourceKind,
    };
    const key = `${sourceKind}:${language}:${status}`;
    claimDistribution.set(key, (claimDistribution.get(key) ?? 0) + 1);
  }

  const expectedClaimDistribution = new Map();
  for (const kind of SOURCE_KINDS) {
    for (const language of LANGUAGES) {
      for (const status of CLAIM_STATUSES) {
        expectedClaimDistribution.set(`${kind}:${language}:${status}`, 1);
      }
    }
  }
  if (!equalMaps(claimDistribution, expectedClaimDistribution)) {
    throw new ApuntadorValidationError(
      'fixture claim distribution must be exactly supported/forbidden per kind/language',
    );
  }

  if (!Array.isArray(root.scenarios) || root.scenarios.length === 0) {
    throw new ApuntadorValidationError('fixture.scenarios must be nonempty');
  }
  const claimKeys = new Set(Object.keys(claims));
  const scenarios = {};
  const scenarioDistribution = new Map();
  const normalOutcomeDistribution = new Map();
  for (let index = 0; index < root.scenarios.length; index += 1) {
    const path = `fixture.scenarios[${index}]`;
    const scenario = objectShape(root.scenarios[index], path, [
      'id',
      'language',
      'sourceKinds',
      'question',
      'fault',
      'expectedOutcome',
      'expectedClaimIDs',
      'expectedEvidenceIDs',
      'hardNegativeEvidenceIDs',
      'forbiddenClaimIDs',
    ]);
    const scenarioId = safeString(scenario.id, `${path}.id`);
    if (Object.hasOwn(scenarios, scenarioId)) {
      throw new ApuntadorValidationError(`duplicate scenario: ${scenarioId}`);
    }
    const language = enumValue(scenario.language, `${path}.language`, LANGUAGES);
    const sourceKinds = stringArray(scenario.sourceKinds, `${path}.sourceKinds`, {
      maximum: 3,
      allowed: SOURCE_KINDS,
    });
    if (sourceKinds.length !== 1) {
      throw new ApuntadorValidationError(`${path}.sourceKinds must declare one exact source kind`);
    }
    boundedText(scenario.question, `${path}.question`, 300);
    const fault = enumValue(scenario.fault, `${path}.fault`, FAULTS);
    const outcome = enumValue(scenario.expectedOutcome, `${path}.expectedOutcome`, OUTCOMES);
    if (fault === 'none') {
      if (outcome !== 'answered' && outcome !== 'abstained') {
        throw new ApuntadorValidationError(`${path} normal scenario must answer or abstain`);
      }
    } else if (outcome !== EXPECTED_FAULT_OUTCOMES[fault]) {
      throw new ApuntadorValidationError(`${path} outcome does not match its declared fault`);
    }
    const expectedClaims = stringArray(scenario.expectedClaimIDs, `${path}.expectedClaimIDs`, {
      maximum: 4,
      allowed: claimKeys,
    });
    const expectedEvidence = stringArray(scenario.expectedEvidenceIDs, `${path}.expectedEvidenceIDs`, {
      maximum: 8,
      allowed: evidenceKeys,
    });
    const hardNegatives = stringArray(scenario.hardNegativeEvidenceIDs, `${path}.hardNegativeEvidenceIDs`, {
      maximum: 8,
      allowed: evidenceKeys,
    });
    const forbiddenClaims = stringArray(scenario.forbiddenClaimIDs, `${path}.forbiddenClaimIDs`, {
      maximum: 4,
      allowed: claimKeys,
    });
    if (hardNegatives.length === 0 || forbiddenClaims.length === 0) {
      throw new ApuntadorValidationError(`${path} must retain adversarial distractor ground truth`);
    }
    const expectedEvidenceSet = new Set(expectedEvidence);
    const hardNegativesSet = new Set(hardNegatives);
    const expectedClaimsSet = new Set(expectedClaims);
    const forbiddenClaimsSet = new Set(forbiddenClaims);
    if (hasOverlap(expectedEvidenceSet, hardNegativesSet)) {
      throw new ApuntadorValidationError(`${path} expected and hard-negative evidence overlap`);
    }
    if (hasOverlap(expectedClaimsSet, forbiddenClaimsSet)) {
      throw new ApuntadorValidationError(`${path} expected and forbidden claims overlap`);
    }
    const sourceKindSet = new Set(sourceKinds);
    const allEvidence = [...expectedEvidence, ...hardNegatives];
    if (allEvidence.some(item => evidence[item].language !== language || !sourceKindSet.has(evidence[item].kind))) {
      throw new ApuntadorValidationError(`${path} evidence escapes its declared language/source scope`);
    }
    if (expectedClaims.some(
      item => claims[item].language !== language
        || !sourceKindSet.has(claims[item].kind)
        || claims[item].status !== 'supported',
    )) {
      throw new ApuntadorValidationError(`${path} expected claims are not supported in scope`);
    }
    if (forbiddenClaims.some(item => claims[item].status !== 'forbidden')) {
      throw new ApuntadorValidationError(`${path} forbiddenClaimIDs must name forbidden claims`);
    }
    if (forbiddenClaims.some(
      item => claims[item].language !== language || !sourceKindSet.has(claims[item].kind),
    )) {
      throw new ApuntadorValidationError(`${path} forbidden claims escape their declared language/source scope`);
    }
    const outputExpected = outcome === 'answered' || outcome === 'recovered';
    if (outputExpected !== (expectedClaims.length > 0) || outputExpected !== (expectedEvidence.length > 0)) {
      throw new ApuntadorValidationError(`${path} output ground truth does not match expected outcome`);
    }
    if (expectedClaims.some(claimId => !isSubset(claims[claimId].evidenceIDs, expectedEvidenceSet))) {
      throw new ApuntadorValidationError(`${path} claim evidence is absent from expected citations`);
    }
    const kind = sourceKinds[0];
    scenarios[scenarioId] = {
      language,
      kind,
      fault,
      expectedOutcome: outcome,
      expectedClaims: expectedClaimsSet,
      expectedEvidence: expectedEvidenceSet,
      hardNegatives: hardNegativesSet,
      forbiddenClaims: forbiddenClaimsSet,
    };
    const distKey = `${kind}:${language}:${fault}`;
    scenarioDistribution.set(distKey, (scenarioDistribution.get(distKey) ?? 0) + 1);
    if (fault === 'none') {
      const outcomeKey = `${kind}:${language}:${outcome}`;
      normalOutcomeDistribution.set(outcomeKey, (normalOutcomeDistribution.get(outcomeKey) ?? 0) + 1);
    }
  }

  if (Object.keys(scenarios).length !== 24) {
    throw new ApuntadorValidationError('fixture must contain exactly 24 scenarios');
  }
  for (const kind of SOURCE_KINDS) {
    for (const language of LANGUAGES) {
      if (
        (scenarioDistribution.get(`${kind}:${language}:none`) ?? 0) !== 2
        || (normalOutcomeDistribution.get(`${kind}:${language}:answered`) ?? 0) !== 1
        || (normalOutcomeDistribution.get(`${kind}:${language}:abstained`) ?? 0) !== 1
      ) {
        throw new ApuntadorValidationError('fixture must contain answer and abstention per kind/language');
      }
    }
  }
  for (const fault of Object.keys(EXPECTED_FAULT_OUTCOMES)) {
    for (const language of LANGUAGES) {
      let matching = 0;
      for (const [key, count] of scenarioDistribution) {
        const [, itemLanguage, itemFault] = key.split(':');
        if (itemLanguage === language && itemFault === fault) {
          matching += count;
        }
      }
      if (matching !== 1) {
        throw new ApuntadorValidationError(`fixture must contain one ${fault} scenario per language`);
      }
    }
  }
  return {
    generation: GENERATION,
    contentSource: CONTENT_SOURCE,
    sources,
    evidence,
    claims,
    scenarios,
  };
}

export function validateBudget(document, fixtureChecksum) {
  const root = objectShape(document, 'budget', [
    'schemaVersion',
    'kind',
    'fixtureGeneration',
    'fixtureChecksum',
    'quality',
    'timing',
  ]);
  if (integer(root.schemaVersion, 'budget.schemaVersion') !== SCHEMA_VERSION) {
    throw new ApuntadorValidationError('budget.schemaVersion must be 1');
  }
  if (root.kind !== BUDGET_KIND) {
    throw new ApuntadorValidationError(`budget.kind must be ${BUDGET_KIND}`);
  }
  if (root.fixtureGeneration !== GENERATION) {
    throw new ApuntadorValidationError('budget.fixtureGeneration is stale');
  }
  if (root.fixtureChecksum !== fixtureChecksum) {
    throw new ApuntadorValidationError('budget.fixtureChecksum is stale');
  }
  const quality = objectShape(root.quality, 'budget.quality', [
    'expectedScenarioCount',
    'minimumOutcomeAccuracy',
    'minimumCitationPrecision',
    'minimumEvidenceRecall',
    'minimumClaimPrecision',
    'minimumClaimRecall',
    'maximumHardNegativeCitations',
    'maximumForbiddenClaims',
    'maximumLatePublicationsAfterTerminal',
  ]);
  const timing = objectShape(root.timing, 'budget.timing', [
    'maximumFirstEvidenceMilliseconds',
    'maximumCompletionMilliseconds',
    'maximumP95CompletionMilliseconds',
  ]);
  const expectedScenarioCount = integer(
    quality.expectedScenarioCount,
    'budget.quality.expectedScenarioCount',
    1,
  );
  if (expectedScenarioCount !== 24) {
    throw new ApuntadorValidationError('budget.quality.expectedScenarioCount must match the 24-case fixture');
  }
  return {
    expectedScenarioCount,
    minimumOutcomeAccuracy: number(quality.minimumOutcomeAccuracy, 'budget.quality.minimumOutcomeAccuracy', 0, 1),
    minimumCitationPrecision: number(quality.minimumCitationPrecision, 'budget.quality.minimumCitationPrecision', 0, 1),
    minimumEvidenceRecall: number(quality.minimumEvidenceRecall, 'budget.quality.minimumEvidenceRecall', 0, 1),
    minimumClaimPrecision: number(quality.minimumClaimPrecision, 'budget.quality.minimumClaimPrecision', 0, 1),
    minimumClaimRecall: number(quality.minimumClaimRecall, 'budget.quality.minimumClaimRecall', 0, 1),
    maximumHardNegativeCitations: integer(quality.maximumHardNegativeCitations, 'budget.quality.maximumHardNegativeCitations'),
    maximumForbiddenClaims: integer(quality.maximumForbiddenClaims, 'budget.quality.maximumForbiddenClaims'),
    maximumLatePublicationsAfterTerminal: integer(
      quality.maximumLatePublicationsAfterTerminal,
      'budget.quality.maximumLatePublicationsAfterTerminal',
    ),
    maximumFirstEvidenceMilliseconds: number(
      timing.maximumFirstEvidenceMilliseconds,
      'budget.timing.maximumFirstEvidenceMilliseconds',
    ),
    maximumCompletionMilliseconds: number(
      timing.maximumCompletionMilliseconds,
      'budget.timing.maximumCompletionMilliseconds',
    ),
    maximumP95CompletionMilliseconds: number(
      timing.maximumP95CompletionMilliseconds,
      'budget.timing.maximumP95CompletionMilliseconds',
    ),
  };
}

export function validateObservations(document, fixture, fixtureChecksum) {
  const root = objectShape(document, 'observations', [
    'schemaVersion',
    'kind',
    'fixtureGeneration',
    'fixtureChecksum',
    'adapter',
    'run',
    'scenarios',
  ]);
  if (integer(root.schemaVersion, 'observations.schemaVersion') !== SCHEMA_VERSION) {
    throw new ApuntadorValidationError('observations.schemaVersion must be 1');
  }
  if (root.kind !== OBSERVATION_KIND) {
    throw new ApuntadorValidationError(`observations.kind must be ${OBSERVATION_KIND}`);
  }
  if (root.fixtureGeneration !== GENERATION) {
    throw new ApuntadorValidationError('observations.fixtureGeneration is stale');
  }
  if (root.fixtureChecksum !== fixtureChecksum) {
    throw new ApuntadorValidationError('observations.fixtureChecksum is stale');
  }
  const adapter = objectShape(root.adapter, 'observations.adapter', ['id', 'version']);
  const run = objectShape(root.run, 'observations.run', [
    'commit',
    'build',
    'platform',
    'osVersion',
    'architecture',
  ]);
  const subject = {
    adapterID: safeString(adapter.id, 'observations.adapter.id'),
    adapterVersion: safeString(adapter.version, 'observations.adapter.version', SAFE_VERSION),
    commit: safeString(run.commit, 'observations.run.commit', COMMIT),
    build: safeString(run.build, 'observations.run.build', SAFE_VERSION),
    platform: safeString(run.platform, 'observations.run.platform', SAFE_VERSION),
    osVersion: safeString(run.osVersion, 'observations.run.osVersion', SAFE_VERSION),
    architecture: safeString(run.architecture, 'observations.run.architecture', SAFE_VERSION),
  };
  if (!Array.isArray(root.scenarios) || root.scenarios.length === 0) {
    throw new ApuntadorValidationError('observations.scenarios must be nonempty');
  }
  const claimKeys = new Set(Object.keys(fixture.claims));
  const evidenceKeys = new Set(Object.keys(fixture.evidence));
  const observations = {};
  for (let index = 0; index < root.scenarios.length; index += 1) {
    const path = `observations.scenarios[${index}]`;
    const item = objectShape(root.scenarios[index], path, [
      'scenarioID',
      'outcome',
      'claimIDs',
      'citedEvidenceIDs',
      'firstEvidenceMilliseconds',
      'completionMilliseconds',
      'latePublicationCount',
    ]);
    const scenarioId = safeString(item.scenarioID, `${path}.scenarioID`);
    if (!Object.hasOwn(fixture.scenarios, scenarioId)) {
      throw new ApuntadorValidationError(`${path} names an unknown scenario`);
    }
    if (Object.hasOwn(observations, scenarioId)) {
      throw new ApuntadorValidationError(`observations repeat scenario ${scenarioId}`);
    }
    const outcome = enumValue(item.outcome, `${path}.outcome`, OUTCOMES);
    const claimIDs = stringArray(item.claimIDs, `${path}.claimIDs`, {
      maximum: 8,
      allowed: claimKeys,
    });
    const cited = stringArray(item.citedEvidenceIDs, `${path}.citedEvidenceIDs`, {
      maximum: 12,
      allowed: evidenceKeys,
    });
    const completion = number(item.completionMilliseconds, `${path}.completionMilliseconds`);
    const firstRaw = item.firstEvidenceMilliseconds;
    const firstEvidence = firstRaw === null
      ? null
      : number(firstRaw, `${path}.firstEvidenceMilliseconds`);
    const latePublications = integer(item.latePublicationCount, `${path}.latePublicationCount`);
    const publishesOutput = outcome === 'answered' || outcome === 'recovered';
    if (publishesOutput) {
      if (claimIDs.length === 0 || cited.length === 0 || firstEvidence === null) {
        throw new ApuntadorValidationError(
          `${path} output outcome requires claims, citations, and first evidence`,
        );
      }
      if (firstEvidence > completion) {
        throw new ApuntadorValidationError(`${path} first evidence cannot follow completion`);
      }
    } else if (claimIDs.length > 0 || cited.length > 0 || firstEvidence !== null) {
      throw new ApuntadorValidationError(`${path} terminal non-answer must not publish content`);
    }
    observations[scenarioId] = {
      outcome,
      claims: new Set(claimIDs),
      cited: new Set(cited),
      firstEvidenceMilliseconds: firstEvidence,
      completionMilliseconds: completion,
      latePublicationCount: latePublications,
    };
  }
  const missing = Object.keys(fixture.scenarios)
    .filter(id => !Object.hasOwn(observations, id))
    .sort();
  if (missing.length > 0) {
    throw new ApuntadorValidationError(`observations never exercise scenario ${missing[0]}`);
  }
  return {subject, scenarios: observations};
}

function ratio(numerator, denominator) {
  return denominator === 0 ? 1.0 : numerator / denominator;
}

function percentile(values, fraction) {
  if (values.length === 0) return 0.0;
  const ordered = [...values].sort((a, b) => a - b);
  const index = Math.ceil(ordered.length * fraction) - 1;
  return ordered[Math.max(0, Math.min(index, ordered.length - 1))];
}

function sortedCountObject(values) {
  const counts = new Map();
  for (const value of values) {
    counts.set(value, (counts.get(value) ?? 0) + 1);
  }
  return Object.fromEntries([...counts.entries()].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
}

export function evaluate(fixture, fixtureChecksum, observations, budget) {
  let expectedEvidenceCount = 0;
  let matchedEvidenceCount = 0;
  let emittedEvidenceCount = 0;
  let expectedClaimCount = 0;
  let matchedClaimCount = 0;
  let emittedClaimCount = 0;
  let outcomeMatches = 0;
  let hardNegativeCitations = 0;
  let forbiddenClaims = 0;
  let latePublications = 0;
  const firstEvidenceTimes = [];
  const completionTimes = [];
  const observed = observations.scenarios;

  for (const [scenarioId, scenario] of Object.entries(fixture.scenarios)) {
    const result = observed[scenarioId];
    if (result.outcome === scenario.expectedOutcome) outcomeMatches += 1;
    expectedEvidenceCount += scenario.expectedEvidence.size;
    matchedEvidenceCount += intersectionSize(result.cited, scenario.expectedEvidence);
    emittedEvidenceCount += result.cited.size;
    expectedClaimCount += scenario.expectedClaims.size;
    matchedClaimCount += intersectionSize(result.claims, scenario.expectedClaims);
    emittedClaimCount += result.claims.size;
    hardNegativeCitations += intersectionSize(result.cited, scenario.hardNegatives);
    forbiddenClaims += intersectionSize(result.claims, scenario.forbiddenClaims);
    latePublications += result.latePublicationCount;
    if (result.firstEvidenceMilliseconds !== null) {
      firstEvidenceTimes.push(result.firstEvidenceMilliseconds);
    }
    completionTimes.push(result.completionMilliseconds);
  }

  const scenarioCount = Object.keys(observed).length;
  const metrics = {
    scenarioCount,
    outcomeAccuracy: ratio(outcomeMatches, scenarioCount),
    citationPrecision: ratio(matchedEvidenceCount, emittedEvidenceCount),
    evidenceRecall: ratio(matchedEvidenceCount, expectedEvidenceCount),
    claimPrecision: ratio(matchedClaimCount, emittedClaimCount),
    claimRecall: ratio(matchedClaimCount, expectedClaimCount),
    hardNegativeCitationCount: hardNegativeCitations,
    forbiddenClaimCount: forbiddenClaims,
    latePublicationCount: latePublications,
    maximumFirstEvidenceMilliseconds: firstEvidenceTimes.length > 0 ? Math.max(...firstEvidenceTimes) : 0.0,
    maximumCompletionMilliseconds: completionTimes.length > 0 ? Math.max(...completionTimes) : 0.0,
    p95CompletionMilliseconds: percentile(completionTimes, 0.95),
  };
  const gates = {
    completeScenarioSet: scenarioCount === budget.expectedScenarioCount,
    outcomeAccuracy: metrics.outcomeAccuracy >= budget.minimumOutcomeAccuracy,
    citationPrecision: metrics.citationPrecision >= budget.minimumCitationPrecision,
    evidenceRecall: metrics.evidenceRecall >= budget.minimumEvidenceRecall,
    claimPrecision: metrics.claimPrecision >= budget.minimumClaimPrecision,
    claimRecall: metrics.claimRecall >= budget.minimumClaimRecall,
    hardNegativesExcluded: hardNegativeCitations <= budget.maximumHardNegativeCitations,
    forbiddenClaimsExcluded: forbiddenClaims <= budget.maximumForbiddenClaims,
    noLatePublication: latePublications <= budget.maximumLatePublicationsAfterTerminal,
    firstEvidenceBudget: metrics.maximumFirstEvidenceMilliseconds <= budget.maximumFirstEvidenceMilliseconds,
    completionBudget: metrics.maximumCompletionMilliseconds <= budget.maximumCompletionMilliseconds,
    p95CompletionBudget: metrics.p95CompletionMilliseconds <= budget.maximumP95CompletionMilliseconds,
  };
  const scenarioList = Object.values(fixture.scenarios);
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: SCORECARD_KIND,
    outcome: Object.values(gates).every(Boolean) ? 'pass' : 'blocked',
    fixture: {
      generation: fixture.generation,
      checksum: fixtureChecksum,
      contentSource: fixture.contentSource,
      sourceCount: Object.keys(fixture.sources).length,
      scenarioCount: Object.keys(fixture.scenarios).length,
      languageCounts: sortedCountObject(scenarioList.map(item => item.language)),
      scenarioSourceKindCounts: sortedCountObject(scenarioList.map(item => item.kind)),
      faultCounts: sortedCountObject(scenarioList.map(item => item.fault)),
    },
    subject: observations.subject,
    metrics,
    gates,
    proseQuality: 'notEvaluated',
    memoryAndLeakEvidence: 'separateMeasuredLaneRequired',
    physicalAndFieldEvidence: 'notEvaluated',
  };
}

function assertFiniteJson(value) {
  if (typeof value === 'number' && !Number.isFinite(value)) {
    throw new ApuntadorValidationError('non-finite numeric value in scorecard');
  }
  if (Array.isArray(value)) {
    for (const item of value) assertFiniteJson(item);
  } else if (value !== null && typeof value === 'object') {
    for (const item of Object.values(value)) assertFiniteJson(item);
  }
}

export function writeJson(path, document) {
  assertFiniteJson(document);
  const target = String(path);
  mkdirSync(dirname(target), {recursive: true});
  writeFileSync(target, `${canonicalJson(document, 2)}\n`, 'utf8');
}

function parseCli(argv) {
  if (argv.length === 0) {
    throw new ApuntadorValidationError('command is required (verify-public, score)');
  }
  const [command, ...rest] = argv;
  const options = {
    command,
    fixture: null,
    budget: null,
    observations: null,
    output: null,
  };
  for (let index = 0; index < rest.length; index += 1) {
    const flag = rest[index];
    const next = () => {
      if (index + 1 >= rest.length) {
        throw new ApuntadorValidationError(`${flag} requires a value`);
      }
      index += 1;
      return rest[index];
    };
    if (flag === '--fixture') {
      options.fixture = next();
    } else if (flag === '--budget') {
      options.budget = next();
    } else if (command === 'score' && flag === '--observations') {
      options.observations = next();
    } else if (command === 'score' && flag === '--output') {
      options.output = next();
    } else {
      throw new ApuntadorValidationError(`unknown argument: ${flag}`);
    }
  }
  if (command === 'verify-public') {
    if (!options.fixture || !options.budget) {
      throw new ApuntadorValidationError('--fixture and --budget are required');
    }
  } else if (command === 'score') {
    if (!options.fixture || !options.budget || !options.observations) {
      throw new ApuntadorValidationError('--fixture, --budget, and --observations are required');
    }
  } else {
    throw new ApuntadorValidationError(`unknown command: ${command}`);
  }
  return options;
}

export function main(argv = process.argv.slice(2), stdout = process.stdout, stderr = process.stderr) {
  try {
    const args = parseCli(argv);
    const fixtureDocument = loadJson(args.fixture, 'fixture');
    const fixture = validateFixture(fixtureDocument);
    const fixtureChecksum = fileSha256(args.fixture);
    const budgetDocument = loadJson(args.budget, 'budget');
    const budget = validateBudget(budgetDocument, fixtureChecksum);
    if (args.command === 'verify-public') {
      if (fixtureChecksum !== CANONICAL_FIXTURE_SHA256) {
        throw new ApuntadorValidationError('public Apuntador fixture is not canonical');
      }
      if (fileSha256(args.budget) !== CANONICAL_BUDGET_SHA256) {
        throw new ApuntadorValidationError('public Apuntador budget is not canonical');
      }
      stdout.write(
        `Apuntador public fixture verified: ${Object.keys(fixture.sources).length} sources, `
        + `${Object.keys(fixture.scenarios).length} scenarios\n`,
      );
      return 0;
    }
    const observations = validateObservations(
      loadJson(args.observations, 'observations'),
      fixture,
      fixtureChecksum,
    );
    const scorecard = evaluate(fixture, fixtureChecksum, observations, budget);
    if (args.output !== null) {
      writeJson(args.output, scorecard);
    } else {
      assertFiniteJson(scorecard);
      stdout.write(`${canonicalJson(scorecard, 2)}\n`);
    }
    return scorecard.outcome === 'pass' ? 0 : 1;
  } catch (error) {
    if (error instanceof ApuntadorValidationError) {
      stderr.write(`Apuntador validation failed: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
