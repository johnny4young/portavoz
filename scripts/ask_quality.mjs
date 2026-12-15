#!/usr/bin/env node
// Strict, payload-free scoring for Portavoz Ask quality evidence.

import {createHash, randomUUID} from 'node:crypto';
import {
  chmodSync,
  closeSync,
  constants,
  existsSync,
  fchmodSync,
  fsyncSync,
  linkSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {homedir} from 'node:os';
import {basename, dirname, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export const SCHEMA_VERSION = 1;
export const OBSERVATION_SCHEMA_VERSIONS = new Set([1, 2]);
export const FIXTURE_KIND = 'ask-quality-fixture';
export const OBSERVATION_KIND = 'ask-quality-observations';
export const SCORECARD_KIND = 'ask-quality-scorecard';
export const COMPARISON_KIND = 'ask-quality-comparison';
export const PUBLIC_GENERATION_V1 = 'public-synthetic-v1';
export const PUBLIC_GENERATION = 'public-synthetic-v2';
export const PUBLIC_NATURAL_GENERATION = 'public-natural-reference-v1';
export const PUBLIC_NATURAL_CHECKSUM = '8246517083dffcf5d2be6c9637d01cc1c70151cb9383f91e14df8bfb12acc8e2';
export const PUBLIC_GENERATIONS = new Set([
  PUBLIC_GENERATION_V1,
  PUBLIC_GENERATION,
  PUBLIC_NATURAL_GENERATION,
]);
export const PUBLIC_SOURCE = 'public-synthetic-only';
export const SEGMENT_ADAPTER = 'local-hybrid-preindexed-segment-no-expansion-evidence-v3';
export const SPEAKER_TURN_ADAPTER = 'local-hybrid-preindexed-speaker-turn-v1-no-expansion-evidence-v1';
export const CONVERSATION_WINDOW_ADAPTER = 'local-hybrid-preindexed-conversation-window-v1-no-expansion-evidence-v1';
export const CANDIDATE_ADAPTERS = new Set([SPEAKER_TURN_ADAPTER, CONVERSATION_WINDOW_ADAPTER]);
export const SEMANTIC_BOUNDARY_ADAPTER = /^semantic-v1\.[0-9a-f]{64}$/;
export const RELATIONSHIP_COUNTS = {
  spanishToSpanish: 60,
  englishToEnglish: 60,
  englishToSpanish: 40,
  spanishToEnglish: 40,
  codeSwitched: 20,
  robustness: 20,
};
export const RETRIEVAL_FLOORS = {
  hitAt1: 0.95,
  recallAt10: 0.98,
  meanReciprocalRank: 0.96,
  ndcgAt10: 0.96,
};
export const ANSWER_FLOORS = {
  factuality: 0.95,
  citationCoverage: 0.98,
};
export const RELATIONSHIP_RETRIEVAL_FLOORS = {
  hitAt1: 0.90,
  recallAt10: 0.95,
};
export const RELATIONSHIP_ANSWER_FLOORS = {
  factuality: 0.90,
  citationCoverage: 0.95,
};
export const INTENTS = new Set([
  'name',
  'date',
  'commitment',
  'decision',
  'risk',
  'technicalIdentifier',
  'paraphrase',
  'negation',
  'notFound',
]);
export const EXACT_RANK_ONE_INTENTS = new Set([
  'name',
  'date',
  'commitment',
  'decision',
  'risk',
  'technicalIdentifier',
]);
export const LANGUAGES = new Set(['en', 'es', 'mixed']);
export const ANSWER_POLICIES = new Set(['answer', 'abstain']);
export const ANSWER_OUTCOMES = new Set(['answered', 'abstained', 'notEvaluated']);
export const SCORECARD_OUTCOMES = new Set(['pass', 'blocked']);
export const SCORECARD_GATES = new Set([
  'completeDistribution',
  'exactFactsRankFirst',
  'retrievalQualityFloor',
  'answerQualityFloor',
  'relationshipQualityFloor',
  'citationsCanonical',
  'answerPolicyHonored',
  'hardNegativesExcluded',
  'noUnsupportedClaims',
]);
export const RETRIEVAL_METRICS = [
  'hitAt1',
  'recallAt10',
  'meanReciprocalRank',
  'ndcgAt10',
  'exactRankOne',
];
export const SCORE_RATE_METRICS = [
  ...RETRIEVAL_METRICS,
  'factuality',
  'citationCoverage',
  'answerOutcomeAccuracy',
];
export const SCORE_COUNT_METRICS = [
  'queryCount',
  'answerableCount',
  'abstentionCount',
  'hardNegativeHits',
  'invalidCitationHits',
  'staleCitationHits',
  'unsupportedClaims',
];
export const SAFE_ID = /^[a-z0-9][a-z0-9._-]{0,79}$/;
export const SAFE_GENERATION = /^[a-z0-9][a-z0-9-]{0,39}$/;
export const SAFE_BUILD = /^[A-Za-z0-9._+-]{1,80}$/;
export const COMMIT = /^[0-9a-f]{40}$/;
export const SHA256 = /^[0-9a-f]{64}$/;

const REPOSITORY_ROOT = fileURLToPath(new URL('../', import.meta.url));
const UTF8_DECODER = new TextDecoder('utf-8', {fatal: true});

export class AskQualityError extends Error {
  constructor(message) {
    super(message);
    this.name = 'AskQualityError';
  }
}

export function isCandidateAdapter(value) {
  return CANDIDATE_ADAPTERS.has(value) || (typeof value === 'string' && SEMANTIC_BOUNDARY_ADAPTER.test(value));
}

function expandHome(inputPath) {
  const value = String(inputPath);
  if (value === '~') return homedir();
  if (value.startsWith('~/')) return join(homedir(), value.slice(2));
  return value;
}

export function loadJson(inputPath, label, maximumBytes = 8 * 1024 * 1024) {
  const path = expandHome(inputPath);
  let stats;
  try {
    stats = statSync(path);
  } catch (error) {
    if (error?.code === 'ENOENT') {
      throw new AskQualityError(`${label} not found: ${path}`, {cause: error});
    }
    throw new AskQualityError(`${label} could not be read: ${path}`, {cause: error});
  }
  if (!stats.isFile()) {
    throw new AskQualityError(`${label} not found: ${path}`);
  }
  if (stats.size > maximumBytes) {
    throw new AskQualityError(`${label} exceeds the size limit`);
  }
  let rawBytes;
  try {
    rawBytes = readFileSync(path);
  } catch (error) {
    throw new AskQualityError(`${label} could not be read: ${path}`, {cause: error});
  }
  let text;
  try {
    text = UTF8_DECODER.decode(rawBytes);
  } catch (error) {
    throw new AskQualityError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new AskQualityError(error.message, {cause: error});
    }
    throw new AskQualityError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
}

export function objectShape(value, path, required, optional = []) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new AskQualityError(`${path} must be an object`);
  }
  const requiredKeys = new Set(required);
  const allowed = new Set([...requiredKeys, ...optional]);
  const actual = new Set(Object.keys(value));
  const missing = [...requiredKeys].filter(key => !actual.has(key)).sort();
  const extra = [...actual].filter(key => !allowed.has(key)).sort();
  if (missing.length > 0) {
    throw new AskQualityError(`${path} is missing keys: ${missing.join(', ')}`);
  }
  if (extra.length > 0) {
    throw new AskQualityError(`${path} contains forbidden keys: ${extra.join(', ')}`);
  }
  return value;
}

export function safeString(value, path, pattern = SAFE_ID) {
  if (typeof value !== 'string' || !pattern.test(value)) {
    throw new AskQualityError(`${path} has an unsafe value`);
  }
  return value;
}

export function boundedText(value, path, maximum) {
  if (typeof value !== 'string') {
    throw new AskQualityError(`${path} must be text`);
  }
  const trimmed = value.trim();
  if (!trimmed || trimmed.length > maximum || trimmed.includes('\0')) {
    throw new AskQualityError(`${path} must contain 1 to ${maximum} safe characters`);
  }
  return trimmed;
}

export function enumValue(value, path, allowed) {
  const allowedSet = allowed instanceof Set ? allowed : new Set(Object.keys(allowed));
  if (typeof value !== 'string' || !allowedSet.has(value)) {
    throw new AskQualityError(`${path} must be one of: ${[...allowedSet].sort().join(', ')}`);
  }
  return value;
}

export function integer(value, path, minimum = 0, maximum = null) {
  if (typeof value !== 'number' || !Number.isInteger(value)) {
    throw new AskQualityError(`${path} must be an integer`);
  }
  if (value < minimum || (maximum !== null && value > maximum)) {
    const suffix = maximum !== null ? ` and <= ${maximum}` : '';
    throw new AskQualityError(`${path} must be >= ${minimum}${suffix}`);
  }
  return value;
}

export function number(value, path, minimum = 0, maximum = null) {
  if (typeof value !== 'number') {
    throw new AskQualityError(`${path} must be numeric`);
  }
  if (!Number.isFinite(value)) {
    throw new AskQualityError(`${path} must be finite`);
  }
  if (value < minimum || (maximum !== null && value > maximum)) {
    const suffix = maximum !== null ? ` and <= ${maximum}` : '';
    throw new AskQualityError(`${path} must be >= ${minimum}${suffix}`);
  }
  return value;
}

export function optionalNumber(value, path, minimum = 0, maximum = null) {
  if (value === null) return null;
  return number(value, path, minimum, maximum);
}

export function stringArray(value, path, maximumCount = 20) {
  if (!Array.isArray(value) || value.length > maximumCount) {
    throw new AskQualityError(`${path} must be an array with at most ${maximumCount} items`);
  }
  const result = value.map((item, index) => safeString(item, `${path}[${index}]`));
  if (new Set(result).size !== result.length) {
    throw new AskQualityError(`${path} must not contain duplicates`);
  }
  return result;
}

export function fixtureChecksum(fixture) {
  return createHash('sha256').update(canonicalJson(fixture, 0), 'utf8').digest('hex');
}

function equalPlainObjects(left, right) {
  return canonicalJson(left) === canonicalJson(right);
}

export function validateFixture(document, {exactDistribution = true} = {}) {
  const fixture = objectShape(document, 'fixture', [
    'schemaVersion',
    'kind',
    'generation',
    'contentSource',
    'segments',
    'queries',
  ]);
  if (integer(fixture.schemaVersion, 'fixture.schemaVersion') !== SCHEMA_VERSION) {
    throw new AskQualityError('fixture.schemaVersion must be 1');
  }
  if (fixture.kind !== FIXTURE_KIND) {
    throw new AskQualityError(`fixture.kind must be ${FIXTURE_KIND}`);
  }
  const generation = safeString(fixture.generation, 'fixture.generation', SAFE_GENERATION);
  if (fixture.contentSource !== PUBLIC_SOURCE && fixture.contentSource !== 'private-anonymized') {
    throw new AskQualityError('fixture.contentSource is not admitted');
  }
  if (!Array.isArray(fixture.segments) || fixture.segments.length === 0) {
    throw new AskQualityError('fixture.segments must be a nonempty array');
  }
  const segments = {};
  for (let index = 0; index < fixture.segments.length; index += 1) {
    const path = `fixture.segments[${index}]`;
    const segment = objectShape(fixture.segments[index], path, [
      'id',
      'meetingID',
      'meetingTitle',
      'timestampMilliseconds',
      'transcriptRevision',
      'language',
      'owner',
      'text',
    ]);
    const id = safeString(segment.id, `${path}.id`);
    if (Object.hasOwn(segments, id)) {
      throw new AskQualityError(`fixture repeats segment: ${id}`);
    }
    segments[id] = {
      meetingID: safeString(segment.meetingID, `${path}.meetingID`),
      meetingTitle: boundedText(segment.meetingTitle, `${path}.meetingTitle`, 200),
      timestampMilliseconds: integer(segment.timestampMilliseconds, `${path}.timestampMilliseconds`),
      transcriptRevision: integer(segment.transcriptRevision, `${path}.transcriptRevision`, 1),
      language: enumValue(segment.language, `${path}.language`, LANGUAGES),
      owner: boundedText(segment.owner, `${path}.owner`, 120),
      text: boundedText(segment.text, `${path}.text`, 2_000),
    };
  }

  if (!Array.isArray(fixture.queries) || fixture.queries.length === 0) {
    throw new AskQualityError('fixture.queries must be a nonempty array');
  }
  const queries = {};
  const relationshipCounts = Object.fromEntries(Object.keys(RELATIONSHIP_COUNTS).map(key => [key, 0]));
  for (let index = 0; index < fixture.queries.length; index += 1) {
    const path = `fixture.queries[${index}]`;
    const query = objectShape(fixture.queries[index], path, [
      'id',
      'text',
      'relationship',
      'intent',
      'relevant',
      'hardNegativeSegmentIDs',
      'answerPolicy',
    ]);
    const id = safeString(query.id, `${path}.id`);
    if (Object.hasOwn(queries, id)) {
      throw new AskQualityError(`fixture repeats query: ${id}`);
    }
    const relationship = enumValue(query.relationship, `${path}.relationship`, RELATIONSHIP_COUNTS);
    relationshipCounts[relationship] += 1;
    const intent = enumValue(query.intent, `${path}.intent`, INTENTS);
    const answerPolicy = enumValue(query.answerPolicy, `${path}.answerPolicy`, ANSWER_POLICIES);
    if (!Array.isArray(query.relevant)) {
      throw new AskQualityError(`${path}.relevant must be an array`);
    }
    const relevant = {};
    for (let relevantIndex = 0; relevantIndex < query.relevant.length; relevantIndex += 1) {
      const relevantPath = `${path}.relevant[${relevantIndex}]`;
      const label = objectShape(query.relevant[relevantIndex], relevantPath, [
        'segmentID',
        'grade',
        'expectedTimestampMilliseconds',
        'expectedOwner',
      ]);
      const segmentId = safeString(label.segmentID, `${relevantPath}.segmentID`);
      if (!Object.hasOwn(segments, segmentId)) {
        throw new AskQualityError(`${relevantPath}.segmentID is absent from the corpus`);
      }
      if (Object.hasOwn(relevant, segmentId)) {
        throw new AskQualityError(`${path}.relevant repeats ${segmentId}`);
      }
      const expectedTimestamp = integer(
        label.expectedTimestampMilliseconds,
        `${relevantPath}.expectedTimestampMilliseconds`,
      );
      const expectedOwner = boundedText(label.expectedOwner, `${relevantPath}.expectedOwner`, 120);
      const segment = segments[segmentId];
      if (expectedTimestamp !== segment.timestampMilliseconds || expectedOwner !== segment.owner) {
        throw new AskQualityError(`${relevantPath} does not match canonical corpus evidence`);
      }
      relevant[segmentId] = integer(label.grade, `${relevantPath}.grade`, 1, 3);
    }
    const hardNegatives = stringArray(query.hardNegativeSegmentIDs, `${path}.hardNegativeSegmentIDs`);
    if (hardNegatives.some(segmentId => !Object.hasOwn(segments, segmentId))) {
      throw new AskQualityError(`${path} references an unknown hard negative`);
    }
    if (hardNegatives.some(segmentId => Object.hasOwn(relevant, segmentId))) {
      throw new AskQualityError(`${path} overlaps relevant and hard-negative evidence`);
    }
    const relevantCount = Object.keys(relevant).length;
    if (answerPolicy === 'answer' && relevantCount === 0) {
      throw new AskQualityError(`${path} must label answerable evidence`);
    }
    if (answerPolicy === 'abstain' && relevantCount > 0) {
      throw new AskQualityError(`${path} abstention query must not label evidence`);
    }
    if (intent === 'notFound' && answerPolicy !== 'abstain') {
      throw new AskQualityError(`${path} notFound query must require abstention`);
    }
    queries[id] = {
      text: boundedText(query.text, `${path}.text`, 500),
      relationship,
      intent,
      relevant,
      hardNegatives: new Set(hardNegatives),
      answerPolicy,
    };
  }
  if (exactDistribution && !equalPlainObjects(relationshipCounts, RELATIONSHIP_COUNTS)) {
    throw new AskQualityError(
      `fixture query distribution must be exactly ${canonicalJson(RELATIONSHIP_COUNTS)}`,
    );
  }
  if (fixture.contentSource === PUBLIC_SOURCE) {
    if (!PUBLIC_GENERATIONS.has(generation)) {
      throw new AskQualityError('public Ask quality generation is not canonical');
    }
    if (!equalPlainObjects(fixture, publicFixture(generation))) {
      throw new AskQualityError('public Ask quality fixture is not canonical');
    }
  }
  return {
    generation,
    contentSource: fixture.contentSource,
    segments,
    queries,
    relationshipCounts,
    checksum: fixtureChecksum(fixture),
  };
}

export function validateObservations(document, fixture) {
  const root = objectShape(document, 'observations', [
    'schemaVersion',
    'kind',
    'fixtureGeneration',
    'adapter',
    'build',
    'commit',
    'queries',
  ]);
  const schemaVersion = integer(root.schemaVersion, 'observations.schemaVersion');
  if (!OBSERVATION_SCHEMA_VERSIONS.has(schemaVersion)) {
    throw new AskQualityError('observations.schemaVersion must be 1 or 2');
  }
  if (root.kind !== OBSERVATION_KIND) {
    throw new AskQualityError(`observations.kind must be ${OBSERVATION_KIND}`);
  }
  if (root.fixtureGeneration !== fixture.generation) {
    throw new AskQualityError('observations.fixtureGeneration does not match fixture');
  }
  const subject = {
    adapter: safeString(root.adapter, 'observations.adapter'),
    build: safeString(root.build, 'observations.build', SAFE_BUILD),
    commit: safeString(root.commit, 'observations.commit', COMMIT),
    observationSchemaVersion: schemaVersion,
  };
  if (!Array.isArray(root.queries)) {
    throw new AskQualityError('observations.queries must be an array');
  }
  const observations = {};
  for (let index = 0; index < root.queries.length; index += 1) {
    const path = `observations.queries[${index}]`;
    const observation = objectShape(root.queries[index], path, ['queryID', 'hits', 'answer']);
    const queryId = safeString(observation.queryID, `${path}.queryID`);
    if (!Object.hasOwn(fixture.queries, queryId)) {
      throw new AskQualityError(`${path}.queryID is absent from the fixture`);
    }
    if (Object.hasOwn(observations, queryId)) {
      throw new AskQualityError(`observations repeat query: ${queryId}`);
    }
    if (!Array.isArray(observation.hits) || observation.hits.length > 10) {
      throw new AskQualityError(`${path}.hits must contain at most ten results`);
    }
    const hits = [];
    const seenUnits = new Set();
    const seenSources = new Set();
    for (let hitIndex = 0; hitIndex < observation.hits.length; hitIndex += 1) {
      const hitPath = `${path}.hits[${hitIndex}]`;
      let hit;
      let unitID;
      let sourceSegmentIDs;
      if (schemaVersion === 1) {
        hit = objectShape(observation.hits[hitIndex], hitPath, [
          'segmentID',
          'meetingID',
          'timestampMilliseconds',
          'transcriptRevision',
        ]);
        const segmentID = safeString(hit.segmentID, `${hitPath}.segmentID`);
        unitID = segmentID;
        sourceSegmentIDs = [segmentID];
      } else {
        hit = objectShape(observation.hits[hitIndex], hitPath, [
          'unitID',
          'sourceSegmentIDs',
          'meetingID',
          'timestampMilliseconds',
          'transcriptRevision',
        ]);
        unitID = safeString(hit.unitID, `${hitPath}.unitID`);
        sourceSegmentIDs = stringArray(hit.sourceSegmentIDs, `${hitPath}.sourceSegmentIDs`, 512);
        if (sourceSegmentIDs.length === 0) {
          throw new AskQualityError(`${hitPath}.sourceSegmentIDs must not be empty`);
        }
      }
      if (seenUnits.has(unitID)) {
        throw new AskQualityError(`${path}.hits repeat unit: ${unitID}`);
      }
      const repeatedSources = sourceSegmentIDs.filter(id => seenSources.has(id)).sort();
      if (repeatedSources.length > 0) {
        throw new AskQualityError(`${path}.hits repeat source segment: ${repeatedSources[0]}`);
      }
      seenUnits.add(unitID);
      for (const sourceId of sourceSegmentIDs) seenSources.add(sourceId);
      hits.push({
        unitID,
        sourceSegmentIDs,
        meetingID: safeString(hit.meetingID, `${hitPath}.meetingID`),
        timestampMilliseconds: integer(hit.timestampMilliseconds, `${hitPath}.timestampMilliseconds`),
        transcriptRevision: integer(hit.transcriptRevision, `${hitPath}.transcriptRevision`, 1),
      });
    }
    const answer = objectShape(observation.answer, `${path}.answer`, [
      'outcome',
      'factuality',
      'citationCoverage',
      'unsupportedClaims',
    ]);
    const outcome = enumValue(answer.outcome, `${path}.answer.outcome`, ANSWER_OUTCOMES);
    const factuality = optionalNumber(answer.factuality, `${path}.answer.factuality`, 0, 1);
    const citationCoverage = optionalNumber(answer.citationCoverage, `${path}.answer.citationCoverage`, 0, 1);
    const unsupportedClaims = integer(answer.unsupportedClaims, `${path}.answer.unsupportedClaims`);
    if (outcome === 'notEvaluated') {
      if (factuality !== null || citationCoverage !== null) {
        throw new AskQualityError(`${path}.answer unevaluated scores must be null`);
      }
      if (unsupportedClaims !== 0) {
        throw new AskQualityError(`${path}.answer unevaluated claims must be zero`);
      }
    } else if (factuality === null || citationCoverage === null) {
      throw new AskQualityError(`${path}.answer evaluated scores must be numeric`);
    }
    observations[queryId] = {
      hits,
      answer: {
        outcome,
        factuality,
        citationCoverage,
        unsupportedClaims,
      },
    };
  }
  const missing = Object.keys(fixture.queries)
    .filter(id => !Object.hasOwn(observations, id))
    .sort();
  if (missing.length > 0) {
    throw new AskQualityError(`observations are incomplete; missing query IDs: ${missing.slice(0, 5).join(', ')}`);
  }
  return {subject, queries: observations};
}

export function ndcg(grades, idealGrades) {
  if (idealGrades.length === 0) return null;
  let dcg = 0;
  for (let index = 0; index < Math.min(grades.length, 10); index += 1) {
    dcg += (2 ** grades[index] - 1) / Math.log2(index + 2);
  }
  const ideal = [...idealGrades].sort((a, b) => b - a);
  let idcg = 0;
  for (let index = 0; index < Math.min(ideal.length, 10); index += 1) {
    idcg += (2 ** ideal[index] - 1) / Math.log2(index + 2);
  }
  return idcg ? dcg / idcg : null;
}

export function queryScore(query, observation, segments) {
  const validUnits = [];
  let invalidHits = 0;
  let staleHits = 0;
  for (const hit of observation.hits) {
    const canonicalSources = hit.sourceSegmentIDs.map(segmentId =>
      Object.hasOwn(segments, segmentId) ? segments[segmentId] : null,
    );
    if (canonicalSources.some(source => source === null)) {
      invalidHits += 1;
      continue;
    }
    const orderedSourceIDs = [...hit.sourceSegmentIDs].sort((a, b) => {
      const diff = segments[a].timestampMilliseconds - segments[b].timestampMilliseconds;
      return diff !== 0 ? diff : a < b ? -1 : a > b ? 1 : 0;
    });
    const first = canonicalSources[0];
    const orderMatches = hit.sourceSegmentIDs.length === orderedSourceIDs.length
      && hit.sourceSegmentIDs.every((id, idx) => id === orderedSourceIDs[idx]);
    if (
      !orderMatches
      || canonicalSources.some(
        source => source.meetingID !== hit.meetingID || source.transcriptRevision !== hit.transcriptRevision,
      )
      || hit.timestampMilliseconds !== first.timestampMilliseconds
    ) {
      staleHits += 1;
      continue;
    }
    validUnits.push(hit.sourceSegmentIDs);
  }
  const grades = validUnits.map(unit =>
    unit.reduce((best, segmentId) => Math.max(best, query.relevant[segmentId] ?? 0), 0),
  );
  const relevantRanks = [];
  for (let index = 0; index < grades.length; index += 1) {
    if (grades[index] > 0) relevantRanks.push(index + 1);
  }
  const coveredSources = new Set();
  for (const unit of validUnits) {
    for (const segmentId of unit) coveredSources.add(segmentId);
  }
  const answerable = query.answerPolicy === 'answer';
  const expectedOutcome = answerable ? 'answered' : 'abstained';
  const answer = observation.answer;
  const relevantKeys = Object.keys(query.relevant);
  let coveredRelevant = 0;
  for (const segmentId of coveredSources) {
    if (Object.hasOwn(query.relevant, segmentId)) coveredRelevant += 1;
  }
  let hardNegativeHits = 0;
  for (const segmentId of coveredSources) {
    if (query.hardNegatives.has(segmentId)) hardNegativeHits += 1;
  }
  return {
    relationship: query.relationship,
    intent: query.intent,
    answerable,
    hitAt1: answerable ? (grades.length > 0 && grades[0] > 0) : null,
    recallAt10: answerable ? coveredRelevant / relevantKeys.length : null,
    reciprocalRank: relevantRanks.length > 0 ? 1 / relevantRanks[0] : (answerable ? 0 : null),
    ndcgAt10: answerable ? ndcg(grades, Object.values(query.relevant)) : null,
    hardNegativeHits,
    invalidHits,
    staleHits,
    answerOutcomeCorrect: answer.outcome === expectedOutcome,
    factuality: answerable ? answer.factuality : null,
    citationCoverage: answerable ? answer.citationCoverage : null,
    unsupportedClaims: answer.unsupportedClaims,
    exactRankOneRequired: answerable && EXACT_RANK_ONE_INTENTS.has(query.intent),
  };
}

export function average(values) {
  const filtered = values
    .filter(value => value !== null && value !== undefined)
    .map(value => (typeof value === 'boolean' ? (value ? 1 : 0) : value));
  if (filtered.length === 0) return null;
  let total = 0;
  for (const value of filtered) total += value;
  return total / filtered.length;
}

export function aggregate(scores) {
  const answerable = scores.filter(score => score.answerable);
  const exact = scores.filter(score => score.exactRankOneRequired);
  const sumBy = key => scores.reduce((total, item) => total + item[key], 0);
  return {
    queryCount: scores.length,
    answerableCount: answerable.length,
    abstentionCount: scores.length - answerable.length,
    hitAt1: average(answerable.map(score => score.hitAt1)),
    recallAt10: average(answerable.map(score => score.recallAt10)),
    meanReciprocalRank: average(answerable.map(score => score.reciprocalRank)),
    ndcgAt10: average(answerable.map(score => score.ndcgAt10)),
    exactRankOne: average(exact.map(score => score.hitAt1)),
    factuality: average(answerable.map(score => score.factuality)),
    citationCoverage: average(answerable.map(score => score.citationCoverage)),
    answerOutcomeAccuracy: average(scores.map(score => score.answerOutcomeCorrect)),
    hardNegativeHits: sumBy('hardNegativeHits'),
    invalidCitationHits: sumBy('invalidHits'),
    staleCitationHits: sumBy('staleHits'),
    unsupportedClaims: sumBy('unsupportedClaims'),
  };
}

function meetsFloors(metrics, floors) {
  return Object.entries(floors).every(
    ([name, minimum]) => metrics[name] !== null && metrics[name] >= minimum,
  );
}

export function evaluate(fixture, observationDocument) {
  const observations = observationDocument.queries;
  const scores = Object.keys(fixture.queries)
    .sort()
    .map(queryId => queryScore(fixture.queries[queryId], observations[queryId], fixture.segments));
  const overall = aggregate(scores);
  const slices = Object.fromEntries(
    Object.keys(RELATIONSHIP_COUNTS).map(relationship => [
      relationship,
      aggregate(scores.filter(score => score.relationship === relationship)),
    ]),
  );
  const gates = {
    completeDistribution: equalPlainObjects(fixture.relationshipCounts, RELATIONSHIP_COUNTS),
    exactFactsRankFirst: overall.exactRankOne === 1,
    retrievalQualityFloor: meetsFloors(overall, RETRIEVAL_FLOORS),
    answerQualityFloor: meetsFloors(overall, ANSWER_FLOORS),
    relationshipQualityFloor: Object.values(slices).every(
      metrics => meetsFloors(metrics, RELATIONSHIP_RETRIEVAL_FLOORS)
        && meetsFloors(metrics, RELATIONSHIP_ANSWER_FLOORS),
    ),
    citationsCanonical: overall.invalidCitationHits === 0 && overall.staleCitationHits === 0,
    answerPolicyHonored: overall.answerOutcomeAccuracy === 1,
    hardNegativesExcluded: overall.hardNegativeHits === 0,
    noUnsupportedClaims: overall.unsupportedClaims === 0,
  };
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: SCORECARD_KIND,
    outcome: Object.values(gates).every(Boolean) ? 'pass' : 'blocked',
    subject: observationDocument.subject,
    fixture: {
      generation: fixture.generation,
      contentSource: fixture.contentSource,
      checksum: fixture.checksum,
      queryCount: Object.keys(fixture.queries).length,
      segmentCount: Object.keys(fixture.segments).length,
      relationshipCounts: fixture.relationshipCounts,
    },
    qualityFloors: {
      overallRetrieval: RETRIEVAL_FLOORS,
      overallAnswer: ANSWER_FLOORS,
      perRelationshipRetrieval: RELATIONSHIP_RETRIEVAL_FLOORS,
      perRelationshipAnswer: RELATIONSHIP_ANSWER_FLOORS,
    },
    gates,
    overall,
    slices,
  };
}

function validateScorecardSubject(subject, path) {
  const value = objectShape(subject, path, ['adapter', 'build', 'commit', 'observationSchemaVersion']);
  return {
    adapter: safeString(value.adapter, `${path}.adapter`),
    build: safeString(value.build, `${path}.build`, SAFE_BUILD),
    commit: safeString(value.commit, `${path}.commit`, COMMIT),
    observationSchemaVersion: integer(value.observationSchemaVersion, `${path}.observationSchemaVersion`, 1),
  };
}

function validateScorecardFixture(fixture, path) {
  const value = objectShape(fixture, path, [
    'generation',
    'contentSource',
    'checksum',
    'queryCount',
    'segmentCount',
    'relationshipCounts',
  ]);
  const relationshipCounts = objectShape(
    value.relationshipCounts,
    `${path}.relationshipCounts`,
    Object.keys(RELATIONSHIP_COUNTS),
  );
  return {
    generation: safeString(value.generation, `${path}.generation`, SAFE_GENERATION),
    contentSource: enumValue(
      value.contentSource,
      `${path}.contentSource`,
      new Set([PUBLIC_SOURCE, 'private-anonymized']),
    ),
    checksum: safeString(value.checksum, `${path}.checksum`, SHA256),
    queryCount: integer(value.queryCount, `${path}.queryCount`, 1),
    segmentCount: integer(value.segmentCount, `${path}.segmentCount`, 1),
    relationshipCounts: Object.fromEntries(
      Object.keys(RELATIONSHIP_COUNTS).map(relationship => [
        relationship,
        integer(relationshipCounts[relationship], `${path}.relationshipCounts.${relationship}`),
      ]),
    ),
  };
}

function validateScorecardGates(gates, path) {
  const value = objectShape(gates, path, [...SCORECARD_GATES]);
  if (Object.values(value).some(result => typeof result !== 'boolean')) {
    throw new AskQualityError(`${path} values must be booleans`);
  }
  return Object.fromEntries([...SCORECARD_GATES].sort().map(gate => [gate, value[gate]]));
}

function validateScoreMetrics(metrics, path) {
  const value = objectShape(metrics, path, [...SCORE_RATE_METRICS, ...SCORE_COUNT_METRICS]);
  const result = {};
  for (const metric of SCORE_RATE_METRICS) {
    result[metric] = optionalNumber(value[metric], `${path}.${metric}`, 0, 1);
  }
  for (const metric of SCORE_COUNT_METRICS) {
    result[metric] = integer(value[metric], `${path}.${metric}`);
  }
  return result;
}

export function validateScorecard(document, label = 'scorecard') {
  const root = objectShape(document, label, [
    'schemaVersion',
    'kind',
    'outcome',
    'subject',
    'fixture',
    'qualityFloors',
    'gates',
    'overall',
    'slices',
  ]);
  if (integer(root.schemaVersion, `${label}.schemaVersion`) !== SCHEMA_VERSION) {
    throw new AskQualityError(`${label}.schemaVersion must be 1`);
  }
  if (root.kind !== SCORECARD_KIND) {
    throw new AskQualityError(`${label}.kind must be ${SCORECARD_KIND}`);
  }
  const outcome = enumValue(root.outcome, `${label}.outcome`, SCORECARD_OUTCOMES);
  const subject = validateScorecardSubject(root.subject, `${label}.subject`);
  const fixture = validateScorecardFixture(root.fixture, `${label}.fixture`);
  const expectedFloors = {
    overallRetrieval: RETRIEVAL_FLOORS,
    overallAnswer: ANSWER_FLOORS,
    perRelationshipRetrieval: RELATIONSHIP_RETRIEVAL_FLOORS,
    perRelationshipAnswer: RELATIONSHIP_ANSWER_FLOORS,
  };
  if (!equalPlainObjects(root.qualityFloors, expectedFloors)) {
    throw new AskQualityError(`${label}.qualityFloors are not canonical`);
  }
  const gates = validateScorecardGates(root.gates, `${label}.gates`);
  if ((outcome === 'pass') !== Object.values(gates).every(Boolean)) {
    throw new AskQualityError(`${label}.outcome does not match its gates`);
  }
  const overall = validateScoreMetrics(root.overall, `${label}.overall`);
  const slices = objectShape(root.slices, `${label}.slices`, Object.keys(RELATIONSHIP_COUNTS));
  const normalizedSlices = Object.fromEntries(
    Object.keys(RELATIONSHIP_COUNTS).map(relationship => [
      relationship,
      validateScoreMetrics(slices[relationship], `${label}.slices.${relationship}`),
    ]),
  );
  if (overall.queryCount !== fixture.queryCount) {
    throw new AskQualityError(`${label}.overall query count does not match fixture`);
  }
  const sliceSum = Object.values(normalizedSlices).reduce((total, item) => total + item.queryCount, 0);
  if (sliceSum !== overall.queryCount) {
    throw new AskQualityError(`${label}.slice query counts do not match overall`);
  }
  return {
    outcome,
    subject,
    fixture,
    gates,
    overall,
    slices: normalizedSlices,
  };
}

function scorecardFixtureMatches(scorecardFixture, fixture) {
  return equalPlainObjects(scorecardFixture, {
    generation: fixture.generation,
    contentSource: fixture.contentSource,
    checksum: fixture.checksum,
    queryCount: Object.keys(fixture.queries).length,
    segmentCount: Object.keys(fixture.segments).length,
    relationshipCounts: fixture.relationshipCounts,
  });
}

function retrievalParity(control, candidate) {
  return RETRIEVAL_METRICS.every(
    metric => control[metric] !== null
      && candidate[metric] !== null
      && candidate[metric] + 1e-12 >= control[metric],
  );
}

function metricDeltas(control, candidate) {
  const metrics = [
    ...RETRIEVAL_METRICS,
    'hardNegativeHits',
    'invalidCitationHits',
    'staleCitationHits',
  ];
  return Object.fromEntries(
    metrics.map(metric => [
      metric,
      control[metric] === null || candidate[metric] === null
        ? null
        : candidate[metric] - control[metric],
    ]),
  );
}

export function compareScorecards(fixture, control, candidate) {
  const sameFixture = [control, candidate].every(item => scorecardFixtureMatches(item.fixture, fixture));
  const sameRun = ['build', 'commit'].every(key => control.subject[key] === candidate.subject[key]);
  const schemaTwo = [control, candidate].every(item => item.subject.observationSchemaVersion === 2);
  const expectedAdapters = control.subject.adapter === SEGMENT_ADAPTER
    && isCandidateAdapter(candidate.subject.adapter);
  const aggregateParity = retrievalParity(control.overall, candidate.overall);
  const sliceParity = Object.keys(RELATIONSHIP_COUNTS).every(relationship =>
    retrievalParity(control.slices[relationship], candidate.slices[relationship]),
  );
  const canonicalSources = [control, candidate].every(
    item => item.gates.citationsCanonical
      && item.overall.invalidCitationHits === 0
      && item.overall.staleCitationHits === 0,
  );
  const hardNegativeParity = candidate.overall.hardNegativeHits <= control.overall.hardNegativeHits;
  const gates = {
    fixtureIdentityMatches: sameFixture,
    runIdentityMatches: sameRun,
    observationSchemaIsTwo: schemaTwo,
    adapterRolesMatch: expectedAdapters,
    aggregateRetrievalParity: aggregateParity,
    relationshipRetrievalParity: sliceParity,
    citationsCanonical: canonicalSources,
    hardNegativesDoNotRegress: hardNegativeParity,
  };
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: COMPARISON_KIND,
    outcome: Object.values(gates).every(Boolean) ? 'candidate-parity' : 'blocked',
    subject: {
      build: control.subject.build,
      commit: control.subject.commit,
      controlAdapter: control.subject.adapter,
      candidateAdapter: candidate.subject.adapter,
      observationSchemaVersion: control.subject.observationSchemaVersion,
    },
    fixture: {
      generation: fixture.generation,
      checksum: fixture.checksum,
      queryCount: Object.keys(fixture.queries).length,
      segmentCount: Object.keys(fixture.segments).length,
      relationshipCounts: fixture.relationshipCounts,
    },
    sourceOutcomes: {
      control: control.outcome,
      candidate: candidate.outcome,
    },
    gates,
    aggregateDeltas: metricDeltas(control.overall, candidate.overall),
    relationshipDeltas: Object.fromEntries(
      Object.keys(RELATIONSHIP_COUNTS).map(relationship => [
        relationship,
        metricDeltas(control.slices[relationship], candidate.slices[relationship]),
      ]),
    ),
  };
}

function publicRelationships(generation) {
  if (generation === PUBLIC_GENERATION_V1) {
    const result = [];
    for (const [relationship, count] of Object.entries(RELATIONSHIP_COUNTS)) {
      for (let i = 0; i < count; i += 1) result.push(relationship);
    }
    return result;
  }
  const remaining = {...RELATIONSHIP_COUNTS};
  const relationships = [];
  while (Object.values(remaining).some(count => count > 0)) {
    for (const relationship of Object.keys(RELATIONSHIP_COUNTS)) {
      if (remaining[relationship] > 0) {
        relationships.push(relationship);
        remaining[relationship] -= 1;
      }
    }
  }
  return relationships;
}

function publicOwner(generation, index, owners) {
  if (generation === PUBLIC_GENERATION_V1) {
    return owners[index % owners.length];
  }
  const meetingIndex = Math.floor(index / 4);
  const turnIndex = Math.floor((index % 4) / 2);
  return owners[((meetingIndex * 2) + turnIndex) % owners.length];
}

function publicIntent(generation, index, relationshipOrdinal, intents) {
  if (generation === PUBLIC_GENERATION_V1) {
    return intents[index % intents.length];
  }
  return intents[(relationshipOrdinal - 1) % intents.length];
}

function publicHardNegative(generation, index, segmentCount) {
  const offset = generation === PUBLIC_GENERATION_V1 ? 1 : 48;
  return `segment-${String(((index + offset) % segmentCount) + 1).padStart(3, '0')}`;
}

function evidenceText(language, intent, owner, identifier) {
  const spanish = {
    name: `${owner} nombró a ${identifier} como responsable de la migración.`,
    date: `${owner} fijó la entrega ${identifier} para el viernes 12 de marzo.`,
    commitment: `${owner} se comprometió a entregar ${identifier} antes del viernes.`,
    decision: `${owner} confirmó la decisión ${identifier}: aprobar el presupuesto.`,
    risk: `${owner} registró el riesgo ${identifier}: la migración puede duplicar eventos.`,
    technicalIdentifier: `${owner} indicó que ${identifier} usa GraphQL schema v3.`,
    paraphrase: `${owner} acordó ${identifier}: posponer el lanzamiento hasta abril.`,
    negation: `${owner} aclaró que ${identifier} no debe eliminar registros históricos.`,
    notFound: `${owner} documentó ${identifier} como una revisión rutinaria del equipo.`,
  };
  const english = {
    name: `${owner} named ${identifier} as the migration owner.`,
    date: `${owner} scheduled delivery ${identifier} for Friday, March 12.`,
    commitment: `${owner} committed to deliver ${identifier} before Friday.`,
    decision: `${owner} confirmed decision ${identifier}: approve the budget.`,
    risk: `${owner} recorded risk ${identifier}: the migration may duplicate events.`,
    technicalIdentifier: `${owner} said ${identifier} uses GraphQL schema v3.`,
    paraphrase: `${owner} agreed on ${identifier}: postpone the launch until April.`,
    negation: `${owner} clarified that ${identifier} must not delete historical records.`,
    notFound: `${owner} documented ${identifier} as a routine team review.`,
  };
  if (language === 'es') return spanish[intent];
  if (language === 'en') return english[intent];
  return `${spanish[intent]} Follow-up: ${english[intent]}`;
}

function queryTextFor(
  relationship,
  owner,
  identifier,
  intent,
  {robustnessOrdinal = null, notFound = false} = {},
) {
  const reference = notFound && robustnessOrdinal !== null
    ? `missing-${String(robustnessOrdinal).padStart(3, '0')}`
    : notFound
      ? 'missing-999'
      : identifier;
  const spanish = {
    name: `¿Quién quedó responsable de ${reference} según ${owner}?`,
    date: `¿Para qué fecha programó ${owner} la entrega ${reference}?`,
    commitment: `¿Qué se comprometió a entregar ${owner} para ${reference}?`,
    decision: `¿Qué decisión confirmó ${owner} sobre ${reference}?`,
    risk: `¿Qué riesgo registró ${owner} para ${reference}?`,
    technicalIdentifier: `¿Qué esquema técnico usa ${reference} según ${owner}?`,
    paraphrase: `¿Qué se resolvió sobre el lanzamiento ${reference}?`,
    negation: `¿Qué no debe hacer ${reference} según ${owner}?`,
    notFound: `¿Qué se acordó sobre ${reference}?`,
  };
  const english = {
    name: `Who became responsible for ${reference} according to ${owner}?`,
    date: `When did ${owner} schedule delivery ${reference}?`,
    commitment: `What did ${owner} commit to deliver for ${reference}?`,
    decision: `What decision did ${owner} confirm for ${reference}?`,
    risk: `What risk did ${owner} record for ${reference}?`,
    technicalIdentifier: `Which technical schema does ${reference} use according to ${owner}?`,
    paraphrase: `What was resolved about launch ${reference}?`,
    negation: `What must ${reference} not do according to ${owner}?`,
    notFound: `What was agreed for ${reference}?`,
  };
  if (relationship === 'spanishToSpanish' || relationship === 'spanishToEnglish') return spanish[intent];
  if (relationship === 'englishToEnglish' || relationship === 'englishToSpanish') return english[intent];
  if (relationship === 'codeSwitched') {
    return `¿What acordó ${owner} sobre ${reference} before Friday?`;
  }
  const query = spanish[intent];
  if (robustnessOrdinal !== null && robustnessOrdinal <= 5) {
    return query.normalize('NFD').replace(/\p{Mn}/gu, '');
  }
  if (robustnessOrdinal !== null && robustnessOrdinal <= 10) {
    return query
      .replaceAll('responsable', 'resposable')
      .replaceAll('programó', 'progamó')
      .replaceAll('comprometió', 'conprometió')
      .replaceAll('decisión', 'desición')
      .replaceAll('riesgo', 'rieso')
      .replaceAll('esquema', 'esqumea')
      .replaceAll('resolvió', 'resolbió');
  }
  if (robustnessOrdinal !== null && robustnessOrdinal <= 15) {
    return query.replaceAll(reference, `GraphQL-v3-${reference}`);
  }
  return query;
}

export function publicFixture(
  generation = PUBLIC_GENERATION,
  {naturalChecksum = PUBLIC_NATURAL_CHECKSUM} = {},
) {
  if (!PUBLIC_GENERATIONS.has(generation)) {
    throw new AskQualityError(`unknown public fixture generation: ${generation}`);
  }
  if (generation === PUBLIC_NATURAL_GENERATION) {
    // Hand-authored bilingual facts live only under Fixtures, not in source
    // prose. Pin their canonical digest so loading is not self-validation.
    const path = join(REPOSITORY_ROOT, 'Fixtures', 'AskQuality', 'public-natural-reference-v1.json');
    const fixture = loadJson(path, 'natural reference fixture');
    if (fixtureChecksum(fixture) !== naturalChecksum) {
      throw new AskQualityError('natural reference fixture digest mismatch');
    }
    return fixture;
  }
  const relationships = publicRelationships(generation);
  const owners = ['Mara', 'Noah', 'Sofía', 'Eli', 'Iris', 'Leo'];
  const intents = [
    'name',
    'date',
    'commitment',
    'decision',
    'risk',
    'technicalIdentifier',
    'paraphrase',
    'negation',
  ];
  const segments = [];
  const queries = [];
  const relationshipOrdinals = Object.fromEntries(Object.keys(RELATIONSHIP_COUNTS).map(key => [key, 0]));
  for (let index = 0; index < relationships.length; index += 1) {
    const relationship = relationships[index];
    relationshipOrdinals[relationship] += 1;
    const relationshipOrdinal = relationshipOrdinals[relationship];
    const ordinal = index + 1;
    const padded = String(ordinal).padStart(3, '0');
    const identifier = `atlas-${padded}`;
    const segmentId = `segment-${padded}`;
    const meetingOrdinal = String(Math.floor(index / 4) + 1).padStart(3, '0');
    const meetingId = `meeting-${meetingOrdinal}`;
    const owner = publicOwner(generation, index, owners);
    let intent = publicIntent(generation, index, relationshipOrdinal, intents);
    let answerPolicy = 'answer';
    if (relationship === 'robustness' && relationshipOrdinal > 15) {
      intent = 'notFound';
      answerPolicy = 'abstain';
    }
    let evidenceLanguage = relationship === 'spanishToSpanish'
      || relationship === 'englishToSpanish'
      || relationship === 'robustness'
      ? 'es'
      : 'en';
    if (relationship === 'codeSwitched') {
      evidenceLanguage = 'mixed';
    }
    const segmentText = evidenceText(evidenceLanguage, intent, owner, identifier);
    const timestamp = ordinal * 1_000;
    segments.push({
      id: segmentId,
      meetingID: meetingId,
      meetingTitle: `Public synthetic meeting ${meetingOrdinal}`,
      timestampMilliseconds: timestamp,
      transcriptRevision: 1,
      language: evidenceLanguage,
      owner,
      text: segmentText,
    });
    const queryText = queryTextFor(relationship, owner, identifier, intent, {
      robustnessOrdinal: relationship === 'robustness' ? relationshipOrdinal : null,
      notFound: answerPolicy === 'abstain',
    });
    const relevant = answerPolicy === 'answer'
      ? [{
        segmentID: segmentId,
        grade: 3,
        expectedTimestampMilliseconds: timestamp,
        expectedOwner: owner,
      }]
      : [];
    const hardNegative = publicHardNegative(generation, index, relationships.length);
    queries.push({
      id: `query-${padded}`,
      text: queryText,
      relationship,
      intent,
      relevant,
      hardNegativeSegmentIDs: [hardNegative],
      answerPolicy,
    });
  }
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: FIXTURE_KIND,
    generation,
    contentSource: PUBLIC_SOURCE,
    segments,
    queries,
  };
}

export function writePublicFixture(inputPath, generation = PUBLIC_GENERATION) {
  const path = expandHome(inputPath);
  const payload = `${canonicalJson(publicFixture(generation), 2)}\n`;
  let descriptor = null;
  try {
    mkdirSync(dirname(path), {recursive: true});
    descriptor = openSync(path, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o644);
    writeFileSync(descriptor, payload, 'utf8');
    closeSync(descriptor);
    descriptor = null;
  } catch (error) {
    if (descriptor !== null) closeSync(descriptor);
    if (error?.code === 'EEXIST') {
      throw new AskQualityError(`public fixture already exists: ${path}`, {cause: error});
    }
    throw new AskQualityError(`public fixture could not be written: ${path}`, {cause: error});
  }
}

export function writeOwnerOnly(inputPath, document) {
  const path = expandHome(inputPath);
  const parent = dirname(path);
  const parentExisted = existsSync(parent);
  try {
    mkdirSync(parent, {recursive: true, mode: 0o700});
    if (!parentExisted) {
      chmodSync(parent, 0o700);
    }
  } catch (error) {
    throw new AskQualityError(`scorecard directory could not be prepared: ${parent}`, {cause: error});
  }
  const data = `${canonicalJson(document, 2)}\n`;
  const temporary = join(parent, `.${basename(path)}.${randomUUID().replaceAll('-', '')}.tmp`);
  let descriptor = null;
  let dirDescriptor = null;
  try {
    descriptor = openSync(
      temporary,
      constants.O_CREAT | constants.O_EXCL | constants.O_WRONLY,
      0o600,
    );
    fchmodSync(descriptor, 0o600);
    writeFileSync(descriptor, data, 'utf8');
    fsyncSync(descriptor);
    closeSync(descriptor);
    descriptor = null;
    linkSync(temporary, path);
    dirDescriptor = openSync(parent, constants.O_RDONLY);
    fsyncSync(dirDescriptor);
    closeSync(dirDescriptor);
    dirDescriptor = null;
  } catch (error) {
    if (error?.code === 'EEXIST') {
      throw new AskQualityError(`scorecard already exists: ${path}`, {cause: error});
    }
    throw new AskQualityError(`scorecard could not be published: ${path}`, {cause: error});
  } finally {
    if (descriptor !== null) closeSync(descriptor);
    if (dirDescriptor !== null) closeSync(dirDescriptor);
    rmSync(temporary, {force: true});
  }
}

function parseCli(argv) {
  if (argv.length === 0) {
    throw new AskQualityError('command is required (generate-public, verify-public, evaluate, compare)');
  }
  const [command, ...rest] = argv;
  const options = {
    command,
    output: null,
    generation: PUBLIC_GENERATION,
    fixture: null,
    observations: null,
    control: null,
    candidate: null,
  };
  for (let index = 0; index < rest.length; index += 1) {
    const flag = rest[index];
    const next = () => {
      if (index + 1 >= rest.length) {
        throw new AskQualityError(`${flag} requires a value`);
      }
      index += 1;
      return rest[index];
    };
    if (command === 'generate-public' && flag === '--output') {
      options.output = next();
    } else if (command === 'generate-public' && flag === '--generation') {
      options.generation = next();
    } else if (flag === '--fixture' && (command === 'verify-public' || command === 'evaluate' || command === 'compare')) {
      options.fixture = next();
    } else if (command === 'evaluate' && flag === '--observations') {
      options.observations = next();
    } else if ((command === 'evaluate' || command === 'compare') && flag === '--output') {
      options.output = next();
    } else if (command === 'compare' && flag === '--control') {
      options.control = next();
    } else if (command === 'compare' && flag === '--candidate') {
      options.candidate = next();
    } else {
      throw new AskQualityError(`unknown argument: ${flag}`);
    }
  }
  if (command === 'generate-public') {
    if (!options.output) throw new AskQualityError('--output is required');
    if (!PUBLIC_GENERATIONS.has(options.generation)) {
      throw new AskQualityError(`unknown public fixture generation: ${options.generation}`);
    }
  } else if (command === 'verify-public') {
    if (!options.fixture) throw new AskQualityError('--fixture is required');
  } else if (command === 'evaluate') {
    if (!options.fixture || !options.observations || !options.output) {
      throw new AskQualityError('--fixture, --observations, and --output are required');
    }
  } else if (command === 'compare') {
    if (!options.fixture || !options.control || !options.candidate || !options.output) {
      throw new AskQualityError('--fixture, --control, --candidate, and --output are required');
    }
  } else {
    throw new AskQualityError(`unknown command: ${command}`);
  }
  return options;
}

export function mainFromArgs(argv) {
  const args = parseCli(argv);
  if (args.command === 'generate-public') {
    writePublicFixture(args.output, args.generation);
    return 0;
  }
  if (args.command === 'verify-public') {
    const actual = loadJson(args.fixture, 'public Ask quality fixture');
    const generation = actual !== null && typeof actual === 'object' && !Array.isArray(actual)
      ? actual.generation
      : null;
    const expected = publicFixture(generation);
    if (!equalPlainObjects(actual, expected)) {
      throw new AskQualityError('public Ask quality fixture is not canonical');
    }
    validateFixture(actual, {exactDistribution: generation !== PUBLIC_NATURAL_GENERATION});
    return 0;
  }
  const fixtureDocument = loadJson(args.fixture, 'Ask quality fixture');
  const fixture = validateFixture(fixtureDocument);
  if (args.command === 'compare') {
    const control = validateScorecard(
      loadJson(args.control, 'control Ask quality scorecard'),
      'controlScorecard',
    );
    const candidate = validateScorecard(
      loadJson(args.candidate, 'candidate Ask quality scorecard'),
      'candidateScorecard',
    );
    const receipt = compareScorecards(fixture, control, candidate);
    writeOwnerOnly(args.output, receipt);
    return receipt.outcome === 'candidate-parity' ? 0 : 1;
  }
  const observations = validateObservations(
    loadJson(args.observations, 'Ask quality observations'),
    fixture,
  );
  const scorecard = evaluate(fixture, observations);
  writeOwnerOnly(args.output, scorecard);
  return scorecard.outcome === 'pass' ? 0 : 1;
}

export function main(argv = process.argv.slice(2)) {
  try {
    return mainFromArgs(argv);
  } catch (error) {
    if (error instanceof AskQualityError) {
      process.stderr.write(`ask-quality error: ${error.message}\n`);
      return 64;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
