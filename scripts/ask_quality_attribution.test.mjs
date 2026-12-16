import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as quality from './ask_quality.mjs';
import * as attribution from './ask_quality_attribution.mjs';

const ROOT = fileURLToPath(new URL('../', import.meta.url));
const ATTRIBUTION_SCRIPT = join(ROOT, 'scripts', 'ask_quality_attribution.mjs');

function makeCounts(number) {
  return {
    requestedTexts: number,
    returnedVectors: number,
    nonzeroFiniteVectors: number,
    zeroVectors: 0,
    malformedVectors: 0,
  };
}

function makeHit(fixture, segmentId) {
  const segment = fixture.segments[segmentId];
  return {
    unitID: segmentId,
    sourceSegmentIDs: [segmentId],
    meetingID: segment.meetingID,
    timestampMilliseconds: segment.timestampMilliseconds,
    transcriptRevision: segment.transcriptRevision,
  };
}

function makeFixtureState() {
  const rawFixture = quality.publicFixture();
  const fixture = quality.validateFixture(rawFixture);
  const profile = {
    modelIdentifier: 'Apple.Test-Model',
    modelRevision: 1,
    vectorDimension: 2,
    pipelineIdentifier: 'test',
    pipelineRevision: 1,
    vectorSchemaVersion: 1,
  };
  const rows = Object.keys(fixture.segments).length;
  const corpus = {
    profile,
    profileFingerprint: attribution.profileFingerprint(profile),
    projectedUnitCount: rows,
    embeddedRows: rows,
    excludedRows: 0,
    skippedRows: 0,
    invalidatedRows: 0,
    pendingRowsRemain: false,
    pausedByPolicy: false,
    embeddingResults: makeCounts(rows),
  };
  const queries = [];
  const stages = [];
  for (const query of rawFixture.queries) {
    const hits = query.relevant.length > 0 ? [makeHit(fixture, query.relevant[0].segmentID)] : [];
    queries.push({
      queryID: query.id,
      hits,
      answer: {
        outcome: 'notEvaluated',
        factuality: null,
        citationCoverage: null,
        unsupportedClaims: 0,
      },
    });
    stages.push({
      queryID: query.id,
      lexical: structuredClone(hits),
      semanticRequests: [{
        outcome: 'succeeded',
        profileFingerprint: corpus.profileFingerprint,
        candidateLimit: 12,
        queryVectors: makeCounts(1),
        variants: [structuredClone(hits)],
      }],
    });
  }
  const document = {
    schemaVersion: 1,
    kind: 'ask-quality-attribution',
    outcome: 'diagnostic-only',
    corpus,
    stages,
    observation: {
      schemaVersion: 2,
      kind: 'ask-quality-observations',
      fixtureGeneration: fixture.generation,
      adapter: 'test',
      build: 'test',
      commit: 'a'.repeat(40),
      queries,
    },
  };
  return {rawFixture, fixture, document};
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'ask-attribution-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('natural reference fixture rejects pinned digest drift', () => {
  assert.throws(
    () => quality.publicFixture(quality.PUBLIC_NATURAL_GENERATION, {naturalChecksum: '0'.repeat(64)}),
    quality.AskQualityError,
  );
});

test('natural reference fixture is frozen and never a release corpus', () => {
  const raw = quality.publicFixture(quality.PUBLIC_NATURAL_GENERATION);
  const fixture = quality.validateFixture(raw, {exactDistribution: false});
  assert.equal(Object.keys(fixture.queries).length, 24);
  assert.equal(Object.keys(fixture.segments).length, 44);
  const disk = JSON.parse(
    readFileSync(join(ROOT, 'Fixtures', 'AskQuality', 'public-natural-reference-v1.json'), 'utf8'),
  );
  assert.deepEqual(raw, disk);
  const naturalQueries = raw.queries.filter(query => !/[A-Za-z]+-\d+/.test(query.text)).length;
  assert.ok(naturalQueries >= 14);
  assert.deepEqual(new Set(raw.queries.map(query => query.intent)), quality.INTENTS);
  assert.equal(raw.queries.filter(query => query.answerPolicy === 'abstain').length, 2);
  assert.equal(
    quality.mainFromArgs([
      'verify-public',
      '--fixture',
      join(ROOT, 'Fixtures', 'AskQuality', 'public-natural-reference-v1.json'),
    ]),
    0,
  );
  assert.throws(() => quality.validateFixture(raw), quality.AskQualityError);
  raw.queries[0].text = 'A convenient replacement question';
  assert.throws(() => quality.validateFixture(raw, {exactDistribution: false}), quality.AskQualityError);
});

test('diagnostic cli accepts small frozen corpus without qualifying it', () => {
  const state = makeFixtureState();
  const rawFixture = quality.publicFixture(quality.PUBLIC_NATURAL_GENERATION);
  const fixture = quality.validateFixture(rawFixture, {exactDistribution: false});
  const rows = Object.keys(fixture.segments).length;
  Object.assign(state.document.corpus, {
    projectedUnitCount: rows,
    embeddedRows: rows,
    embeddingResults: makeCounts(rows),
  });
  Object.assign(state.document.observation, {
    fixtureGeneration: fixture.generation,
    queries: [],
  });
  state.document.stages = [];
  for (const query of rawFixture.queries) {
    const hits = query.relevant.length > 0 ? [makeHit(fixture, query.relevant[0].segmentID)] : [];
    state.document.observation.queries.push({
      queryID: query.id,
      hits,
      answer: {outcome: 'notEvaluated', factuality: null, citationCoverage: null, unsupportedClaims: 0},
    });
    state.document.stages.push({queryID: query.id, lexical: hits, semanticRequests: []});
  }
  withTempDir(dir => {
    const fixturePath = join(dir, 'fixture.json');
    const observationPath = join(dir, 'input.json');
    const outputPath = join(dir, 'output.json');
    writeFileSync(fixturePath, JSON.stringify(rawFixture));
    writeFileSync(observationPath, JSON.stringify(state.document));
    const result = spawnSync(
      process.execPath,
      [ATTRIBUTION_SCRIPT, '--fixture', fixturePath, '--observations', observationPath, '--output', outputPath],
      {encoding: 'utf8', timeout: 30_000},
    );
    assert.equal(result.status, 0, result.stderr);
    const summary = JSON.parse(readFileSync(outputPath, 'utf8'));
    assert.equal(summary.outcome, 'diagnostic-only');
    assert.ok(!Object.hasOwn(summary, 'gates'));
    assert.equal(summary.stages.fused.overall.factuality, null);
  });
});

test('summary is non-serving and reuses canonical scoring without mutation', () => {
  const {fixture, document} = makeFixtureState();
  const original = structuredClone(document);
  const result = attribution.summarize(fixture, document);
  const expected = quality.evaluate(
    fixture,
    quality.validateObservations(document.observation, fixture),
  );
  assert.deepEqual(result.stages.fused.overall, expected.overall);
  assert.equal(result.outcome, 'diagnostic-only');
  assert.ok(!Object.hasOwn(result, 'gates'));
  assert.deepEqual(result.semanticOutcomes, {notInvoked: 0, failed: 0, succeeded: 240});
  assert.equal(result.stages.fused.overall.factuality, null);
  assert.deepEqual(document, original);
});

test('unavailable and failed scans are excluded from successful semantic cohort', () => {
  const {fixture, document} = makeFixtureState();
  document.stages[0].semanticRequests = [];
  Object.assign(document.stages[1].semanticRequests[0], {outcome: 'failed', variants: []});
  const result = attribution.summarize(fixture, document);
  assert.deepEqual(result.semanticOutcomes, {notInvoked: 1, failed: 1, succeeded: 238});
  assert.equal(result.stages.successfulOriginalSemanticTop10.overall.queryCount, 238);
  assert.equal(result.stages.fused.overall.queryCount, 240);
});

test('all raw candidates are validated but not merged into original ranking', () => {
  const {fixture, document} = makeFixtureState();
  const request = document.stages[0].semanticRequests[0];
  const hits = Object.keys(fixture.segments).slice(0, 12).map(id => makeHit(fixture, id));
  Object.assign(request, {queryVectors: makeCounts(2), variants: [hits, [...hits].reverse()]});
  attribution.summarize(fixture, document);
  assert.deepEqual(request.variants[0], hits);
  request.variants[0][11].transcriptRevision += 1;
  assert.throws(() => attribution.summarize(fixture, document), quality.AskQualityError);
});

test('duplicate across validation batches is rejected', () => {
  const {fixture, document} = makeFixtureState();
  const request = document.stages[0].semanticRequests[0];
  const hits = Object.keys(fixture.segments).slice(0, 11).map(id => makeHit(fixture, id));
  hits.push(structuredClone(hits[0]));
  request.variants = [hits];
  assert.throws(() => attribution.validate(document, fixture), quality.AskQualityError);
});

test('contract rejects tampered profiles, coverage, shapes, and stage order', () => {
  const {fixture, document: base} = makeFixtureState();
  const mutations = [
    doc => { doc.outcome = 'pass'; },
    doc => { doc.schemaVersion = true; },
    doc => { doc.transcript = 'secret'; },
    doc => { doc.corpus.profileFingerprint = 'a'.repeat(64); },
    doc => { doc.corpus.pendingRowsRemain = true; },
    doc => { doc.corpus.pausedByPolicy = 0; },
    doc => { doc.corpus.embeddedRows = 0; },
    doc => { doc.corpus.embeddingResults.zeroVectors = 1; },
    doc => { doc.stages.pop(); },
    doc => { doc.stages.reverse(); },
    doc => { doc.stages[0].semanticRequests[0].variants = []; },
    doc => { doc.stages[0].semanticRequests[0].candidateLimit = true; },
    doc => { doc.stages[0].semanticRequests[0].profileFingerprint = 'b'.repeat(64); },
    doc => { doc.stages[0].semanticRequests[0].error = 'private provider error'; },
  ];
  for (const mutate of mutations) {
    const mutated = structuredClone(base);
    mutate(mutated);
    assert.throws(() => attribution.validate(mutated, fixture), quality.AskQualityError);
  }
});

test('zero vectors are honest published rows, not positive coverage', () => {
  const {fixture, document} = makeFixtureState();
  const counts = document.corpus.embeddingResults;
  counts.zeroVectors = counts.nonzeroFiniteVectors;
  counts.nonzeroFiniteVectors = 0;
  const result = attribution.summarize(fixture, document);
  assert.equal(result.corpus.embeddingResults.nonzeroFiniteVectors, 0);
  assert.equal(result.outcome, 'diagnostic-only');
});

test('command publishes owner-only atomically and refuses overwrite', () => {
  const {rawFixture, document} = makeFixtureState();
  withTempDir(dir => {
    const fixturePath = join(dir, 'fixture.json');
    const observationPath = join(dir, 'input.json');
    const outputPath = join(dir, 'output.json');
    writeFileSync(fixturePath, JSON.stringify(rawFixture));
    writeFileSync(observationPath, JSON.stringify(document));
    const args = [
      ATTRIBUTION_SCRIPT,
      '--fixture', fixturePath,
      '--observations', observationPath,
      '--output', outputPath,
    ];
    const first = spawnSync(process.execPath, args, {encoding: 'utf8', timeout: 30_000});
    assert.equal(first.status, 0, first.stderr);
    assert.equal(statSync(outputPath).mode & 0o777, 0o600);
    const before = readFileSync(outputPath);
    const second = spawnSync(process.execPath, args, {encoding: 'utf8', timeout: 30_000});
    assert.equal(second.status, 2);
    assert.ok(readFileSync(outputPath).equals(before));
    const leftover = readdirSync(dir).filter(name => name.startsWith('.') && name.endsWith('.tmp'));
    assert.deepEqual(leftover, []);
  });
});

test('command rejects duplicate keys and does not echo hostile payload', () => {
  const {rawFixture} = makeFixtureState();
  withTempDir(dir => {
    const fixturePath = join(dir, 'fixture.json');
    const observationPath = join(dir, 'input.json');
    const outputPath = join(dir, 'output.json');
    writeFileSync(fixturePath, JSON.stringify(rawFixture));
    writeFileSync(observationPath, '{"secret-transcript":1,"secret-transcript":2}');
    const result = spawnSync(
      process.execPath,
      [ATTRIBUTION_SCRIPT, '--fixture', fixturePath, '--observations', observationPath, '--output', outputPath],
      {encoding: 'utf8', timeout: 30_000},
    );
    assert.equal(result.status, 2);
    assert.ok(!(result.stderr + result.stdout).includes('secret-transcript'));
    assert.equal(existsSync(outputPath), false);
  });
});
