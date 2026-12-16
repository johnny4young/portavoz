import test from 'node:test';
import assert from 'node:assert/strict';
import {chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {canonicalJson} from './strict_json.mjs';
import * as quality from './ask_quality.mjs';

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'ask-quality-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function makeHit(segment) {
  return {
    unitID: segment.id,
    sourceSegmentIDs: [segment.id],
    meetingID: segment.meetingID,
    timestampMilliseconds: segment.timestampMilliseconds,
    transcriptRevision: segment.transcriptRevision,
  };
}

function perfectObservations(fixture) {
  const segments = Object.fromEntries(fixture.segments.map(segment => [segment.id, segment]));
  const queries = fixture.queries.map(query => {
    const hits = query.relevant.map(label => makeHit(segments[label.segmentID]));
    const answerable = query.answerPolicy === 'answer';
    return {
      queryID: query.id,
      hits,
      answer: {
        outcome: answerable ? 'answered' : 'abstained',
        factuality: 1,
        citationCoverage: 1,
        unsupportedClaims: 0,
      },
    };
  });
  return {
    schemaVersion: 2,
    kind: 'ask-quality-observations',
    fixtureGeneration: fixture.generation,
    adapter: 'accelerate-exact-control',
    build: 'test',
    commit: '0'.repeat(40),
    queries,
  };
}

function buildScorecard(fixtureDocument, fixture, adapter) {
  const scorecard = quality.evaluate(
    fixture,
    quality.validateObservations(perfectObservations(fixtureDocument), fixture),
  );
  scorecard.subject.adapter = adapter;
  return scorecard;
}

test('public fixture is deterministic and has the exact distribution', () => {
  const first = quality.publicFixture();
  const second = quality.publicFixture();

  assert.deepEqual(first, second);
  const validated = quality.validateFixture(first);
  assert.equal(Object.keys(validated.queries).length, 240);
  assert.deepEqual(validated.relationshipCounts, quality.RELATIONSHIP_COUNTS);
  assert.equal(validated.checksum.length, 64);
  assert.equal(validated.contentSource, 'public-synthetic-only');
  assert.equal(validated.generation, 'public-synthetic-v2');
});

test('public fixture v1 remains reproducible', () => {
  const fixture = quality.publicFixture('public-synthetic-v1');
  const validated = quality.validateFixture(fixture);

  assert.equal(
    validated.checksum,
    'a44be7a1a90af377d45ebc5cfa97e807f9c270c70778bfe5f75d36707ec26303',
  );
});

test('v2 topology has two multilingual turns per meeting', () => {
  const fixture = quality.publicFixture();
  const segments = Object.fromEntries(fixture.segments.map(segment => [segment.id, segment]));
  const meetings = new Map();
  for (const segment of fixture.segments) {
    if (!meetings.has(segment.meetingID)) meetings.set(segment.meetingID, []);
    meetings.get(segment.meetingID).push(segment);
  }

  assert.equal(meetings.size, 60);
  let hasMultilingualTurn = false;
  for (const meetingSegments of meetings.values()) {
    meetingSegments.sort((a, b) => a.timestampMilliseconds - b.timestampMilliseconds);
    assert.equal(meetingSegments.length, 4);
    assert.equal(meetingSegments[0].owner, meetingSegments[1].owner);
    assert.equal(meetingSegments[2].owner, meetingSegments[3].owner);
    assert.notEqual(meetingSegments[0].owner, meetingSegments[2].owner);
    if (
      meetingSegments[0].language !== meetingSegments[1].language
      || meetingSegments[2].language !== meetingSegments[3].language
    ) {
      hasMultilingualTurn = true;
    }
  }
  assert.equal(hasMultilingualTurn, true);
  for (const query of fixture.queries) {
    const querySegment = segments[`segment-${query.id.slice(-3)}`];
    const hardNegative = segments[query.hardNegativeSegmentIDs[0]];
    assert.notEqual(querySegment.meetingID, hardNegative.meetingID);
  }
});

test('robustness cases isolate Spanish spelling and identifier noise', () => {
  const fixture = quality.publicFixture();
  const segments = Object.fromEntries(fixture.segments.map(segment => [segment.id, segment]));
  const queries = fixture.queries.filter(query => query.relationship === 'robustness');

  assert.equal(queries.length, 20);
  for (const query of queries.slice(0, 15)) {
    const segmentId = query.relevant[0].segmentID;
    assert.equal(segments[segmentId].language, 'es');
  }
  const typoByIntent = {
    name: 'resposable',
    date: 'progamó',
    commitment: 'conprometió',
    decision: 'desición',
    risk: 'rieso',
    technicalIdentifier: 'esqumea',
    paraphrase: 'resolbió',
  };
  for (const query of queries.slice(5, 10)) {
    const expectedTypo = typoByIntent[query.intent];
    if (expectedTypo !== undefined) {
      assert.ok(query.text.includes(expectedTypo), `expected ${expectedTypo} in ${query.text}`);
    }
  }
  assert.ok(queries.slice(10, 15).every(query => query.text.includes('GraphQL-v3-atlas')));
  assert.ok(queries.slice(15).every(query => query.answerPolicy === 'abstain'));
});

test('public fixture verifier rejects drift', () => {
  withTempDir(dir => {
    const fixturePath = join(dir, 'fixture.json');
    const document = quality.publicFixture();
    document.queries[0].text = 'drift';
    writeFileSync(fixturePath, JSON.stringify(document));

    assert.throws(
      () => quality.mainFromArgs(['verify-public', '--fixture', fixturePath]),
      error => error instanceof quality.AskQualityError && /is not canonical/.test(error.message),
    );
  });
});

test('evaluator rejects a modified public fixture', () => {
  const fixture = quality.publicFixture();
  fixture.queries[0].text = 'synthetic but not canonical';

  assert.throws(
    () => quality.validateFixture(fixture),
    error => error instanceof quality.AskQualityError && /public Ask quality fixture is not canonical/.test(error.message),
  );
});

test('fixture rejects incomplete language distribution', () => {
  const fixture = quality.publicFixture();
  fixture.queries.pop();

  assert.throws(
    () => quality.validateFixture(fixture),
    error => error instanceof quality.AskQualityError && /distribution must be exactly/.test(error.message),
  );
});

test('fixture rejects labels that do not match canonical evidence', () => {
  const fixture = quality.publicFixture();
  fixture.queries[0].relevant[0].expectedTimestampMilliseconds += 1;

  assert.throws(
    () => quality.validateFixture(fixture),
    error => error instanceof quality.AskQualityError && /does not match canonical corpus evidence/.test(error.message),
  );
});

test('fixture rejects duplicate json keys', () => {
  withTempDir(dir => {
    const target = join(dir, 'duplicate.json');
    writeFileSync(target, '{"schemaVersion": 1, "schemaVersion": 1}');

    assert.throws(
      () => quality.loadJson(target, 'fixture'),
      error => error instanceof quality.AskQualityError && /duplicate key: schemaVersion/.test(error.message),
    );
  });
});

test('perfect observations pass without copying payloads to scorecard', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = quality.validateObservations(perfectObservations(fixtureDocument), fixture);

  const scorecard = quality.evaluate(fixture, observations);
  const encoded = canonicalJson(scorecard);

  assert.equal(scorecard.outcome, 'pass');
  assert.equal(scorecard.overall.hitAt1, 1);
  assert.equal(scorecard.overall.ndcgAt10, 1);
  assert.ok(Object.values(scorecard.gates).every(Boolean));
  assert.equal(scorecard.subject.adapter, 'accelerate-exact-control');
  assert.equal(scorecard.subject.observationSchemaVersion, 2);
  assert.ok(!encoded.includes('"text"'));
  assert.ok(!encoded.includes('"queryID"'));
  assert.ok(!encoded.includes('Mara'));
});

test('paired receipt accepts exact segment parity without payloads', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const control = buildScorecard(fixtureDocument, fixture, quality.SEGMENT_ADAPTER);
  const candidate = structuredClone(control);
  candidate.subject.adapter = quality.SPEAKER_TURN_ADAPTER;

  const receipt = quality.compareScorecards(
    fixture,
    quality.validateScorecard(control, 'controlScorecard'),
    quality.validateScorecard(candidate, 'candidateScorecard'),
  );
  const encoded = canonicalJson(receipt);

  assert.equal(receipt.outcome, 'candidate-parity');
  assert.ok(Object.values(receipt.gates).every(Boolean));
  assert.ok(Object.values(receipt.aggregateDeltas).every(value => value === 0));
  assert.ok(!encoded.includes('"text"'));
  assert.ok(!encoded.includes('"queryID"'));
  assert.ok(!encoded.includes('Mara'));
});

test('paired receipt accepts conversation window candidate', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const control = buildScorecard(fixtureDocument, fixture, quality.SEGMENT_ADAPTER);
  const candidate = structuredClone(control);
  candidate.subject.adapter = quality.CONVERSATION_WINDOW_ADAPTER;

  const receipt = quality.compareScorecards(
    fixture,
    quality.validateScorecard(control, 'controlScorecard'),
    quality.validateScorecard(candidate, 'candidateScorecard'),
  );

  assert.equal(receipt.outcome, 'candidate-parity');
  assert.equal(receipt.gates.adapterRolesMatch, true);
  assert.equal(receipt.subject.candidateAdapter, quality.CONVERSATION_WINDOW_ADAPTER);
});

test('paired receipt accepts exact semantic boundary fingerprint', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const control = buildScorecard(fixtureDocument, fixture, quality.SEGMENT_ADAPTER);
  const candidate = structuredClone(control);
  const semanticAdapter = `semantic-v1.${'b'.repeat(64)}`;
  candidate.subject.adapter = semanticAdapter;

  const receipt = quality.compareScorecards(
    fixture,
    quality.validateScorecard(control, 'controlScorecard'),
    quality.validateScorecard(candidate, 'candidateScorecard'),
  );

  assert.equal(receipt.outcome, 'candidate-parity');
  assert.equal(receipt.gates.adapterRolesMatch, true);
  assert.equal(receipt.subject.candidateAdapter, semanticAdapter);
});

test('paired receipt blocks malformed semantic boundary fingerprint', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const control = buildScorecard(fixtureDocument, fixture, quality.SEGMENT_ADAPTER);
  const candidate = structuredClone(control);
  candidate.subject.adapter = `semantic-v1.${'g'.repeat(64)}`;

  const receipt = quality.compareScorecards(
    fixture,
    quality.validateScorecard(control, 'controlScorecard'),
    quality.validateScorecard(candidate, 'candidateScorecard'),
  );

  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.gates.adapterRolesMatch, false);
});

test('paired receipt blocks unknown candidate adapter', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const control = buildScorecard(fixtureDocument, fixture, quality.SEGMENT_ADAPTER);
  const candidate = structuredClone(control);
  candidate.subject.adapter = 'unregistered-retrieval-candidate';

  const receipt = quality.compareScorecards(
    fixture,
    quality.validateScorecard(control, 'controlScorecard'),
    quality.validateScorecard(candidate, 'candidateScorecard'),
  );

  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.gates.adapterRolesMatch, false);
});

test('paired receipt blocks run identity and retrieval regressions', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const control = buildScorecard(fixtureDocument, fixture, quality.SEGMENT_ADAPTER);
  const candidateObservations = perfectObservations(fixtureDocument);
  candidateObservations.queries[0].hits = [];
  const candidate = quality.evaluate(
    fixture,
    quality.validateObservations(candidateObservations, fixture),
  );
  candidate.subject.adapter = quality.SPEAKER_TURN_ADAPTER;
  candidate.subject.commit = '1'.repeat(40);

  const receipt = quality.compareScorecards(
    fixture,
    quality.validateScorecard(control, 'controlScorecard'),
    quality.validateScorecard(candidate, 'candidateScorecard'),
  );

  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.gates.runIdentityMatches, false);
  assert.equal(receipt.gates.aggregateRetrievalParity, false);
  assert.equal(receipt.gates.relationshipRetrievalParity, false);
});

test('compare command publishes owner-only receipt', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const control = buildScorecard(fixtureDocument, fixture, quality.SEGMENT_ADAPTER);
  const candidate = structuredClone(control);
  candidate.subject.adapter = quality.SPEAKER_TURN_ADAPTER;

  withTempDir(dir => {
    const fixturePath = join(dir, 'fixture.json');
    const controlPath = join(dir, 'control.json');
    const candidatePath = join(dir, 'candidate.json');
    const output = join(dir, 'comparison.json');
    writeFileSync(fixturePath, JSON.stringify(fixtureDocument));
    writeFileSync(controlPath, JSON.stringify(control));
    writeFileSync(candidatePath, JSON.stringify(candidate));

    const result = quality.mainFromArgs([
      'compare',
      '--fixture', fixturePath,
      '--control', controlPath,
      '--candidate', candidatePath,
      '--output', output,
    ]);

    assert.equal(result, 0);
    assert.equal(JSON.parse(readFileSync(output, 'utf8')).outcome, 'candidate-parity');
    assert.equal(statSync(output).mode & 0o777, 0o600);
  });
});

test('paired receipt blocks hard-negative chunk regression', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const control = buildScorecard(fixtureDocument, fixture, quality.SEGMENT_ADAPTER);
  const candidateObservations = perfectObservations(fixtureDocument);
  const hardNegative = fixtureDocument.queries[0].hardNegativeSegmentIDs[0];
  const segment = fixtureDocument.segments.find(item => item.id === hardNegative);
  candidateObservations.queries[0].hits.push(makeHit(segment));
  const candidate = quality.evaluate(
    fixture,
    quality.validateObservations(candidateObservations, fixture),
  );
  candidate.subject.adapter = quality.SPEAKER_TURN_ADAPTER;

  const receipt = quality.compareScorecards(
    fixture,
    quality.validateScorecard(control, 'controlScorecard'),
    quality.validateScorecard(candidate, 'candidateScorecard'),
  );

  assert.equal(receipt.outcome, 'blocked');
  assert.equal(receipt.gates.hardNegativesDoNotRegress, false);
});

test('scorecard validator rejects tampered outcome', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const scorecard = buildScorecard(fixtureDocument, fixture, quality.SEGMENT_ADAPTER);
  scorecard.outcome = 'blocked';

  assert.throws(
    () => quality.validateScorecard(scorecard),
    error => error instanceof quality.AskQualityError && /outcome does not match its gates/.test(error.message),
  );
});

test('exact fact missing rank one blocks', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  observations.queries[0].hits = [];

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.gates.exactFactsRankFirst, false);
});

test('paraphrase failures block the retrieval quality floor', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  const queryById = Object.fromEntries(fixtureDocument.queries.map(query => [query.id, query]));
  for (const observation of observations.queries) {
    if (queryById[observation.queryID].intent === 'paraphrase') {
      observation.hits = [];
    }
  }

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.gates.exactFactsRankFirst, true);
  assert.equal(scorecard.gates.retrievalQualityFloor, false);
  assert.equal(scorecard.gates.relationshipQualityFloor, false);
});

test('low factuality blocks the answer quality floor', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  for (const observation of observations.queries) {
    if (observation.answer.outcome === 'answered') {
      observation.answer.factuality = 0.5;
    }
  }

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.gates.answerQualityFloor, false);
  assert.equal(scorecard.gates.relationshipQualityFloor, false);
});

test('unknown and stale citations block separately', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  observations.queries[0].hits[0].sourceSegmentIDs = ['unknown-segment'];
  observations.queries[1].hits[0].transcriptRevision = 2;

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.overall.invalidCitationHits, 1);
  assert.equal(scorecard.overall.staleCitationHits, 1);
  assert.equal(scorecard.gates.citationsCanonical, false);
});

test('hard negative in top ten blocks', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  const hardNegative = fixtureDocument.queries[0].hardNegativeSegmentIDs[0];
  const segment = fixtureDocument.segments.find(item => item.id === hardNegative);
  observations.queries[0].hits.push(makeHit(segment));

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.overall.hardNegativeHits, 1);
  assert.equal(scorecard.gates.hardNegativesExcluded, false);
});

test('hard negative inside relevant chunk blocks', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  const hardNegative = 'segment-002';
  fixture.queries['query-001'].hardNegatives = new Set([hardNegative]);
  observations.queries[0].hits[0].sourceSegmentIDs.push(hardNegative);

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.overall.hardNegativeHits, 1);
  assert.equal(scorecard.gates.hardNegativesExcluded, false);
});

test('unordered chunk sources are stale evidence', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  const first = fixtureDocument.segments[0];
  const second = fixtureDocument.segments[1];
  const hit = observations.queries[0].hits[0];
  hit.sourceSegmentIDs = [second.id, first.id];
  hit.timestampMilliseconds = second.timestampMilliseconds;

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.overall.staleCitationHits, 1);
  assert.equal(scorecard.gates.citationsCanonical, false);
});

test('cross-meeting chunk sources are stale evidence', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  const otherMeetingSource = fixtureDocument.segments[4];
  observations.queries[0].hits[0].sourceSegmentIDs.push(otherMeetingSource.id);

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.overall.staleCitationHits, 1);
  assert.equal(scorecard.gates.citationsCanonical, false);
});

test('wrong abstention and unsupported claims block', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  const abstention = observations.queries.find(item => item.answer.outcome === 'abstained');
  abstention.answer.outcome = 'answered';
  observations.queries[0].answer.unsupportedClaims = 1;

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.gates.answerPolicyHonored, false);
  assert.equal(scorecard.gates.noUnsupportedClaims, false);
});

test('observations must cover every query exactly once', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  observations.queries.pop();

  assert.throws(
    () => quality.validateObservations(observations, fixture),
    error => error instanceof quality.AskQualityError && /observations are incomplete/.test(error.message),
  );
});

test('observations reject duplicate hits and payload fields', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const duplicate = perfectObservations(fixtureDocument);
  duplicate.queries[0].hits.push(structuredClone(duplicate.queries[0].hits[0]));
  assert.throws(
    () => quality.validateObservations(duplicate, fixture),
    error => error instanceof quality.AskQualityError && /hits repeat unit/.test(error.message),
  );

  const repeatedSource = perfectObservations(fixtureDocument);
  const secondUnit = structuredClone(repeatedSource.queries[0].hits[0]);
  secondUnit.unitID = 'different-unit';
  repeatedSource.queries[0].hits.push(secondUnit);
  assert.throws(
    () => quality.validateObservations(repeatedSource, fixture),
    error => error instanceof quality.AskQualityError && /hits repeat source segment/.test(error.message),
  );

  const payload = perfectObservations(fixtureDocument);
  payload.queries[0].answer.generatedText = 'private';
  assert.throws(
    () => quality.validateObservations(payload, fixture),
    error => error instanceof quality.AskQualityError && /forbidden keys: generatedText/.test(error.message),
  );
});

test('retrieval-only observations remain explicitly blocked', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  for (const observation of observations.queries) {
    observation.answer = {
      outcome: 'notEvaluated',
      factuality: null,
      citationCoverage: null,
      unsupportedClaims: 0,
    };
  }

  const scorecard = quality.evaluate(fixture, quality.validateObservations(observations, fixture));

  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.gates.retrievalQualityFloor, true);
  assert.equal(scorecard.gates.answerQualityFloor, false);
  assert.equal(scorecard.gates.answerPolicyHonored, false);
});

test('legacy segment observations normalize to one-source units', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  observations.schemaVersion = 1;
  for (const observation of observations.queries) {
    observation.hits = observation.hits.map(hit => ({
      segmentID: hit.sourceSegmentIDs[0],
      meetingID: hit.meetingID,
      timestampMilliseconds: hit.timestampMilliseconds,
      transcriptRevision: hit.transcriptRevision,
    }));
  }

  const validated = quality.validateObservations(observations, fixture);
  const scorecard = quality.evaluate(fixture, validated);

  assert.equal(validated.subject.observationSchemaVersion, 1);
  assert.equal(scorecard.outcome, 'pass');
});

test('unevaluated answers reject fabricated scores', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = perfectObservations(fixtureDocument);
  observations.queries[0].answer = {
    outcome: 'notEvaluated',
    factuality: 1,
    citationCoverage: null,
    unsupportedClaims: 0,
  };

  assert.throws(
    () => quality.validateObservations(observations, fixture),
    error => error instanceof quality.AskQualityError && /unevaluated scores must be null/.test(error.message),
  );
});

test('scorecard is owner-only and never overwritten', () => {
  const fixtureDocument = quality.publicFixture();
  const observationDocument = perfectObservations(fixtureDocument);
  withTempDir(dir => {
    const fixturePath = join(dir, 'fixture.json');
    const observationsPath = join(dir, 'observations.json');
    const output = join(dir, 'private', 'scorecard.json');
    writeFileSync(fixturePath, JSON.stringify(fixtureDocument));
    writeFileSync(observationsPath, JSON.stringify(observationDocument));

    const result = quality.mainFromArgs([
      'evaluate',
      '--fixture', fixturePath,
      '--observations', observationsPath,
      '--output', output,
    ]);

    assert.equal(result, 0);
    assert.equal(statSync(output).mode & 0o777, 0o600);
    assert.throws(
      () => quality.mainFromArgs([
        'evaluate',
        '--fixture', fixturePath,
        '--observations', observationsPath,
        '--output', output,
      ]),
      error => error instanceof quality.AskQualityError && /scorecard already exists/.test(error.message),
    );
  });
});

test('blocked scorecard returns a failing exit status', () => {
  const fixtureDocument = quality.publicFixture();
  const observationDocument = perfectObservations(fixtureDocument);
  observationDocument.queries[0].hits = [];
  withTempDir(dir => {
    const fixturePath = join(dir, 'fixture.json');
    const observationsPath = join(dir, 'observations.json');
    const output = join(dir, 'scorecard.json');
    writeFileSync(fixturePath, JSON.stringify(fixtureDocument));
    writeFileSync(observationsPath, JSON.stringify(observationDocument));

    const result = quality.mainFromArgs([
      'evaluate',
      '--fixture', fixturePath,
      '--observations', observationsPath,
      '--output', output,
    ]);

    assert.equal(result, 1);
    assert.equal(JSON.parse(readFileSync(output, 'utf8')).outcome, 'blocked');
  });
});

test('scorecard does not change existing parent permissions', () => {
  const fixtureDocument = quality.publicFixture();
  const fixture = quality.validateFixture(fixtureDocument);
  const observations = quality.validateObservations(perfectObservations(fixtureDocument), fixture);
  withTempDir(dir => {
    const sharedDirectory = join(dir, 'shared');
    mkdirSync(sharedDirectory, {mode: 0o755});
    chmodSync(sharedDirectory, 0o755);
    const output = join(sharedDirectory, 'scorecard.json');

    quality.writeOwnerOnly(output, quality.evaluate(fixture, observations));

    assert.equal(statSync(sharedDirectory).mode & 0o777, 0o755);
    assert.equal(statSync(output).mode & 0o777, 0o600);
  });
});
