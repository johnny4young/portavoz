#!/usr/bin/env node
// Validate non-serving retrieval-stage evidence; never approve a model or route.

import {createHash} from 'node:crypto';
import {realpathSync} from 'node:fs';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as quality from './ask_quality.mjs';

export const PROFILE_KEYS = [
  'modelIdentifier',
  'modelRevision',
  'vectorDimension',
  'pipelineIdentifier',
  'pipelineRevision',
  'vectorSchemaVersion',
];
export const COUNT_KEYS = [
  'requestedTexts',
  'returnedVectors',
  'nonzeroFiniteVectors',
  'zeroVectors',
  'malformedVectors',
];
export const CORPUS_KEYS = [
  'profile',
  'profileFingerprint',
  'projectedUnitCount',
  'embeddedRows',
  'excludedRows',
  'skippedRows',
  'invalidatedRows',
  'pendingRowsRemain',
  'pausedByPolicy',
  'embeddingResults',
];

const SAFE_PROFILE_NAME = /^[A-Za-z0-9._-]{1,256}$/;

function requireCondition(condition, label) {
  if (!condition) {
    throw new quality.AskQualityError(label);
  }
}

export function profileFingerprint(profile) {
  const parts = ['semantic-embedding-profile-v1', ...PROFILE_KEYS.map(key => String(profile[key]))];
  const value = parts.map(part => `${Buffer.byteLength(part, 'utf8')}:${part}`).join('|');
  return createHash('sha256').update(value, 'utf8').digest('hex');
}

function validateCounts(value, maximum) {
  quality.objectShape(value, 'vector counts', COUNT_KEYS);
  for (const key of COUNT_KEYS) {
    quality.integer(value[key], `vector counts.${key}`, 0, maximum);
  }
  const partitionSum = COUNT_KEYS.slice(2).reduce((sum, key) => sum + value[key], 0);
  requireCondition(value.returnedVectors === partitionSum, 'vector classes must partition returned vectors');
  return value;
}

function validateCorpus(corpus, fixture) {
  quality.objectShape(corpus, 'corpus', CORPUS_KEYS);
  const profile = quality.objectShape(corpus.profile, 'profile', PROFILE_KEYS);
  for (const key of ['modelIdentifier', 'pipelineIdentifier']) {
    quality.safeString(profile[key], `profile.${key}`, SAFE_PROFILE_NAME);
  }
  for (const key of PROFILE_KEYS) {
    if (key !== 'modelIdentifier' && key !== 'pipelineIdentifier') {
      quality.integer(profile[key], `profile.${key}`, key === 'modelRevision' ? 0 : 1, 1_000_000);
    }
  }
  requireCondition(corpus.profileFingerprint === profileFingerprint(profile), 'profile fingerprint mismatch');
  const segmentCount = Object.keys(fixture.segments).length;
  for (const key of ['projectedUnitCount', 'embeddedRows', 'excludedRows', 'skippedRows', 'invalidatedRows']) {
    quality.integer(corpus[key], `corpus.${key}`, 0, segmentCount);
  }
  requireCondition(corpus.projectedUnitCount > 0, 'nonempty fixture must project at least one unit');
  for (const key of ['pendingRowsRemain', 'pausedByPolicy']) {
    requireCondition(corpus[key] === false, 'corpus must be completely prepared');
  }
  requireCondition(
    corpus.skippedRows === 0 && corpus.invalidatedRows === 0,
    'corpus cannot skip or invalidate rows',
  );
  requireCondition(
    corpus.embeddedRows + corpus.excludedRows === corpus.projectedUnitCount,
    'corpus rows do not conserve projected units',
  );
  const counts = validateCounts(corpus.embeddingResults, segmentCount);
  requireCondition(
    counts.requestedTexts === counts.returnedVectors && counts.returnedVectors === corpus.embeddedRows,
    'embedding results do not cover published rows',
  );
  // Published zero vectors are counted, never mislabeled as useful semantic coverage.
  requireCondition(counts.malformedVectors === 0, 'malformed embedding results cannot qualify a diagnostic');
}

function checkedHits(hits, maximum, queryId, observation, fixture) {
  requireCondition(Array.isArray(hits) && hits.length <= maximum, 'stage candidate count is invalid');
  const units = new Set();
  const sources = new Set();
  for (let offset = 0; offset < Math.max(1, hits.length); offset += 10) {
    // Reuse the canonical exact-shape, duplicate and revision validators;
    // only split validation, never reorder or truncate the raw candidate list.
    const sample = {
      ...observation,
      queries: [{
        queryID: queryId,
        hits: hits.slice(offset, offset + 10),
        answer: {
          outcome: 'notEvaluated',
          factuality: null,
          citationCoverage: null,
          unsupportedClaims: 0,
        },
      }],
    };
    const sampleFixture = {
      ...fixture,
      queries: {[queryId]: fixture.queries[queryId]},
    };
    const validated = quality.validateObservations(sample, sampleFixture).queries[queryId];
    const score = quality.queryScore(fixture.queries[queryId], validated, fixture.segments);
    requireCondition(
      score.invalidHits === 0 && score.staleHits === 0,
      'stage citation is not current canonical evidence',
    );
    for (const hit of validated.hits) {
      requireCondition(!units.has(hit.unitID), 'stage repeats unit');
      requireCondition(
        !hit.sourceSegmentIDs.some(sourceId => sources.has(sourceId)),
        'stage repeats source',
      );
      units.add(hit.unitID);
      for (const sourceId of hit.sourceSegmentIDs) sources.add(sourceId);
    }
  }
  return hits;
}

function validateRequest(request, queryId, document, fixture) {
  quality.objectShape(request, 'semantic request', [
    'outcome',
    'profileFingerprint',
    'candidateLimit',
    'queryVectors',
    'variants',
  ]);
  requireCondition(request.outcome === 'succeeded' || request.outcome === 'failed', 'invalid semantic outcome');
  requireCondition(request.profileFingerprint === document.corpus.profileFingerprint, 'semantic profile drift');
  requireCondition(
    typeof request.candidateLimit === 'number' && Number.isInteger(request.candidateLimit) && request.candidateLimit === 12,
    'expected production Library candidate limit',
  );
  const counts = validateCounts(request.queryVectors, 12);
  requireCondition(
    counts.returnedVectors > 0 && counts.returnedVectors === counts.requestedTexts,
    'incomplete semantic query vectors',
  );
  const variants = request.variants;
  requireCondition(Array.isArray(variants), 'variants must be an array');
  requireCondition(
    variants.length === (request.outcome === 'succeeded' ? counts.returnedVectors : 0),
    'variant count does not match semantic outcome',
  );
  for (const hits of variants) {
    checkedHits(hits, request.candidateLimit, queryId, document.observation, fixture);
  }
}

export function validate(document, fixture) {
  quality.objectShape(document, 'attribution', [
    'schemaVersion',
    'kind',
    'outcome',
    'observation',
    'corpus',
    'stages',
  ]);
  requireCondition(
    typeof document.schemaVersion === 'number' && Number.isInteger(document.schemaVersion) && document.schemaVersion === 1,
    'attribution schema must be 1',
  );
  requireCondition(
    document.kind === 'ask-quality-attribution' && document.outcome === 'diagnostic-only',
    'attribution is diagnostic only',
  );
  const observation = document.observation;
  requireCondition(
    observation !== null && typeof observation === 'object' && !Array.isArray(observation)
      && observation.schemaVersion === 2,
    'attribution requires canonical schema 2',
  );
  const validated = quality.validateObservations(observation, fixture);
  validateCorpus(document.corpus, fixture);
  requireCondition(Array.isArray(document.stages), 'stages must be an array');
  requireCondition(document.stages.length === observation.queries.length, 'incomplete stages');
  for (let index = 0; index < document.stages.length; index += 1) {
    const stage = document.stages[index];
    const query = observation.queries[index];
    quality.objectShape(stage, 'stage', ['queryID', 'lexical', 'semanticRequests']);
    requireCondition(stage.queryID === query.queryID, 'stage order does not match canonical queries');
    requireCondition(query.answer.outcome === 'notEvaluated', 'attribution never evaluates generated answers');
    checkedHits(query.hits, 10, query.queryID, observation, fixture);
    checkedHits(stage.lexical, 10, query.queryID, observation, fixture);
    const requests = stage.semanticRequests;
    // No generative expansion: one original deterministic batch at most.
    requireCondition(Array.isArray(requests) && requests.length <= 1, 'unexpected semantic batch count');
    for (const request of requests) {
      validateRequest(request, query.queryID, document, fixture);
    }
  }
  return validated;
}

export function summarize(fixture, document) {
  const canonical = validate(document, fixture);
  const lexical = structuredClone(canonical);
  const semanticScores = [];
  const outcomes = {notInvoked: 0, failed: 0, succeeded: 0};
  for (const stage of document.stages) {
    const queryId = stage.queryID;
    lexical.queries[queryId].hits = stage.lexical;
    const requests = stage.semanticRequests;
    if (requests.length === 0) {
      outcomes.notInvoked += 1;
      continue;
    }
    const request = requests[0];
    outcomes[request.outcome] += 1;
    if (request.outcome === 'succeeded') {
      // Variant 0 is the original question. Do not invent a merged ranking.
      const original = {...canonical.queries[queryId], hits: request.variants[0].slice(0, 10)};
      semanticScores.push(quality.queryScore(fixture.queries[queryId], original, fixture.segments));
    }
  }
  const stages = {};
  for (const [name, observations] of [['lexical', lexical], ['fused', canonical]]) {
    const scorecard = quality.evaluate(fixture, observations);
    stages[name] = {overall: scorecard.overall, slices: scorecard.slices};
  }
  stages.successfulOriginalSemanticTop10 = {
    overall: quality.aggregate(semanticScores),
    slices: Object.fromEntries(
      Object.keys(quality.RELATIONSHIP_COUNTS).map(relationship => [
        relationship,
        quality.aggregate(semanticScores.filter(score => score.relationship === relationship)),
      ]),
    ),
  };
  return {
    schemaVersion: 1,
    kind: 'ask-quality-attribution-summary',
    outcome: 'diagnostic-only',
    subject: canonical.subject,
    fixtureChecksum: fixture.checksum,
    corpus: document.corpus,
    semanticOutcomes: outcomes,
    stages,
  };
}

function parseCli(argv) {
  const options = {fixture: null, observations: null, output: null};
  for (let index = 0; index < argv.length; index += 1) {
    const flag = argv[index];
    const next = () => {
      if (index + 1 >= argv.length) {
        throw new quality.AskQualityError(`${flag} requires a value`);
      }
      index += 1;
      return argv[index];
    };
    if (flag === '--fixture') {
      options.fixture = next();
    } else if (flag === '--observations') {
      options.observations = next();
    } else if (flag === '--output') {
      options.output = next();
    } else {
      throw new quality.AskQualityError(`unknown argument: ${flag}`);
    }
  }
  if (!options.fixture || !options.observations || !options.output) {
    throw new quality.AskQualityError('--fixture, --observations, and --output are required');
  }
  return options;
}

function canonicalPath(path) {
  try {
    return realpathSync(path);
  } catch {
    return resolve(path);
  }
}

export function main(argv = process.argv.slice(2)) {
  try {
    const args = parseCli(argv);
    const outPath = canonicalPath(args.output);
    requireCondition(
      outPath !== canonicalPath(args.fixture) && outPath !== canonicalPath(args.observations),
      'output would overwrite input',
    );
    // Diagnostics may use the small, frozen natural-reference corpus. Public
    // fixture equality, labels and provenance stay strict; this is not the
    // canonical release scorecard's exact 240-query distribution gate.
    const fixture = quality.validateFixture(
      quality.loadJson(args.fixture, 'fixture'),
      {exactDistribution: false},
    );
    const document = quality.loadJson(args.observations, 'attribution', 64 * 1024 * 1024);
    quality.writeOwnerOnly(args.output, summarize(fixture, document));
  } catch {
    // No untrusted JSON keys, paths or provider payloads on stderr.
    process.stderr.write('Ask attribution validation failed; no qualification granted.\n');
    return 2;
  }
  process.stdout.write('Ask attribution summarized; diagnostic only, no serving approval.\n');
  return 0;
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
