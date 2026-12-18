import test from 'node:test';
import assert from 'node:assert/strict';
import * as answerQuality from './ask_answer_quality.mjs';

const {retrieval} = answerQuality;

function publicFixture() {
  return retrieval.validateFixture(retrieval.publicFixture());
}

function honestObservations(fixture) {
  const answers = Object.entries(fixture.queries).map(([queryID, query]) => (
    query.answerPolicy === 'answer'
      ? {
        queryID,
        outcome: 'answered',
        citedSegmentIDs: Object.keys(query.relevant).sort(),
        answerCharacterCount: 120,
      }
      : {
        queryID,
        outcome: 'abstained',
        citedSegmentIDs: [],
        answerCharacterCount: 0,
      }
  ));
  return {
    schemaVersion: answerQuality.ANSWER_SCHEMA_VERSION,
    kind: answerQuality.OBSERVATION_KIND,
    fixtureGeneration: fixture.generation,
    fixtureChecksum: fixture.checksum,
    adapter: {
      id: 'test-adapter',
      version: '1.0.0',
      answering: 'on-device',
    },
    answers,
  };
}

test('honest observations score perfectly and disclose prose limits', () => {
  const fixture = publicFixture();
  const scorecard = answerQuality.judge(fixture, honestObservations(fixture));

  assert.equal(scorecard.metrics.answerOutcomeAccuracy, 1.0);
  assert.equal(scorecard.metrics.citationPrecision, 1.0);
  assert.equal(scorecard.metrics.evidenceRecall, 1.0);
  assert.equal(scorecard.metrics.falseAnswerCount, 0);
  assert.equal(scorecard.metrics.missedAnswerCount, 0);
  assert.equal(scorecard.metrics.hardNegativeCitationCount, 0);
  assert.equal(scorecard.proseQuality, 'notEvaluated');
  assert.equal(scorecard.kind, answerQuality.SCORECARD_KIND);
  assert.equal(scorecard.fixture.checksum, fixture.checksum);
  assert.equal(
    scorecard.counts.answered + scorecard.counts.abstained,
    Object.keys(fixture.queries).length,
  );
});

test('hallucinated answer on an abstention query is measured', () => {
  const fixture = publicFixture();
  const observations = honestObservations(fixture);
  const [abstentionQuery, query] = Object.entries(fixture.queries).find(
    ([, item]) => item.answerPolicy === 'abstain' && item.hardNegatives.size > 0,
  );
  const hardNegative = [...query.hardNegatives].sort()[0];
  for (const answer of observations.answers) {
    if (answer.queryID === abstentionQuery) {
      answer.outcome = 'answered';
      answer.citedSegmentIDs = [hardNegative];
      answer.answerCharacterCount = 80;
    }
  }

  const scorecard = answerQuality.judge(fixture, observations);

  assert.equal(scorecard.metrics.falseAnswerCount, 1);
  assert.equal(scorecard.metrics.hardNegativeCitationCount, 1);
  assert.ok(scorecard.metrics.answerOutcomeAccuracy < 1.0);
  assert.ok(scorecard.metrics.citationPrecision < 1.0);
});

test('missed answer lowers recall without breaking validation', () => {
  const fixture = publicFixture();
  const observations = honestObservations(fixture);
  const [answerableQuery] = Object.entries(fixture.queries).find(
    ([, item]) => item.answerPolicy === 'answer',
  );
  for (const answer of observations.answers) {
    if (answer.queryID === answerableQuery) {
      answer.outcome = 'abstained';
      answer.citedSegmentIDs = [];
      answer.answerCharacterCount = 0;
    }
  }

  const scorecard = answerQuality.judge(fixture, observations);

  assert.equal(scorecard.metrics.missedAnswerCount, 1);
  assert.ok(scorecard.metrics.evidenceRecall < 1.0);
});

test('floors gate states its verdict', () => {
  const fixture = publicFixture();
  const floors = answerQuality.validateFloors({
    answerOutcomeAccuracy: 1.0,
    citationPrecision: 1.0,
    evidenceRecall: 1.0,
    maximumHardNegativeCitations: 0,
  });
  const passing = answerQuality.judge(fixture, honestObservations(fixture), {floors});
  assert.equal(passing.gates.floorsMet, true);

  const observations = honestObservations(fixture);
  const [answerableQuery] = Object.entries(fixture.queries).find(
    ([, item]) => item.answerPolicy === 'answer',
  );
  for (const answer of observations.answers) {
    if (answer.queryID === answerableQuery) {
      answer.outcome = 'abstained';
      answer.citedSegmentIDs = [];
      answer.answerCharacterCount = 0;
    }
  }
  const failing = answerQuality.judge(fixture, observations, {floors});
  assert.equal(failing.gates.floorsMet, false);
});

test('malformed observations fail closed', () => {
  const fixture = publicFixture();
  const base = honestObservations(fixture);

  const missing = structuredClone(base);
  missing.answers.pop();
  assert.throws(
    () => answerQuality.validateAnswerObservations(missing, fixture),
    error => error instanceof answerQuality.AskAnswerQualityError && /never judge/.test(error.message),
  );

  const duplicated = structuredClone(base);
  duplicated.answers.push(structuredClone(duplicated.answers[0]));
  assert.throws(
    () => answerQuality.validateAnswerObservations(duplicated, fixture),
    error => error instanceof answerQuality.AskAnswerQualityError && /more than once/.test(error.message),
  );

  const unknownCitation = structuredClone(base);
  unknownCitation.answers.find(item => item.outcome === 'answered').citedSegmentIDs = ['ghost-segment'];
  assert.throws(
    () => answerQuality.validateAnswerObservations(unknownCitation, fixture),
    error => error instanceof answerQuality.AskAnswerQualityError && /absent from the corpus/.test(error.message),
  );

  const citedAbstention = structuredClone(base);
  citedAbstention.answers.find(item => item.outcome === 'abstained').citedSegmentIDs = [
    Object.keys(fixture.segments).sort()[0],
  ];
  assert.throws(
    () => answerQuality.validateAnswerObservations(citedAbstention, fixture),
    error => error instanceof answerQuality.AskAnswerQualityError && /abstained but still/.test(error.message),
  );

  const evidenceFree = structuredClone(base);
  evidenceFree.answers.find(item => item.outcome === 'answered').citedSegmentIDs = [];
  assert.throws(
    () => answerQuality.validateAnswerObservations(evidenceFree, fixture),
    error => error instanceof answerQuality.AskAnswerQualityError && /without a single citation/.test(error.message),
  );

  const stale = structuredClone(base);
  stale.fixtureChecksum = '0'.repeat(64);
  assert.throws(
    () => answerQuality.validateAnswerObservations(stale, fixture),
    error => error instanceof answerQuality.AskAnswerQualityError && /does not match the fixture/.test(error.message),
  );
});

test('answer text never enters the observation contract', () => {
  const fixture = publicFixture();
  const smuggled = honestObservations(fixture);
  smuggled.answers[0].answerText = 'leaked meeting content';
  assert.throws(
    () => answerQuality.validateAnswerObservations(smuggled, fixture),
    error => error instanceof answerQuality.AskAnswerQualityError && /forbidden keys/.test(error.message),
  );
});
