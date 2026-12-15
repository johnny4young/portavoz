import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {
  ABSTENTION_REASONS,
  JOBS,
  JOB_COUNTS,
  MeetingMemoryGraphQualityError,
  RELATIONSHIPS,
  RELATIONSHIP_COUNTS,
  loadJson,
  mainFromArgs,
  publicFixture,
  validateFixture,
} from './meeting_memory_graph_quality.mjs';

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'graph-quality-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('public fixture is deterministic and balanced', () => {
  const first = publicFixture();
  const second = publicFixture();

  assert.deepEqual(first, second);
  const validated = validateFixture(first);
  assert.equal(validated.caseCount, 36);
  assert.deepEqual(validated.jobCounts, JOB_COUNTS);
  assert.deepEqual(validated.relationshipCounts, RELATIONSHIP_COUNTS);
  assert.deepEqual(new Set(Object.keys(validated.abstentionReasonCounts)), ABSTENTION_REASONS);
  assert.ok(Object.values(validated.abstentionReasonCounts).every(value => value === 1));
  assert.equal(
    validated.checksum,
    'a69dc05321600191c90b92c27975f5584b0cdde8ff5515f3411ed5fb122e42b4',
  );
});

test('every job covers bilingual, cross-lingual, and abstention queries', () => {
  const fixture = publicFixture();
  const byJob = new Map();
  for (const item of fixture.cases) {
    if (!byJob.has(item.job)) byJob.set(item.job, new Set());
    byJob.get(item.job).add(item.relationship);
  }

  assert.deepEqual(new Set(byJob.keys()), new Set(JOBS));
  for (const relationships of byJob.values()) {
    assert.deepEqual(relationships, new Set(RELATIONSHIPS));
  }
});

test('answerable expectations are current and exactly sourced', () => {
  for (const item of publicFixture().cases) {
    if (item.expected.answerPolicy !== 'answer') continue;
    const facts = Object.fromEntries(item.corpus.facts.map(fact => [fact.id, fact]));
    const evidence = Object.fromEntries(item.corpus.evidence.map(entry => [entry.id, entry]));
    const supported = new Set();
    for (const id of item.expected.resultIDs) {
      const fact = facts[id];
      assert.equal(fact.stale, false);
      assert.notEqual(fact.origin, 'generated');
      for (const evidenceId of fact.evidenceIDs) supported.add(evidenceId);
    }
    assert.ok(item.expected.evidenceIDs.every(id => supported.has(id)));
    assert.ok([...supported].every(id => Object.hasOwn(evidence, id)));
  }
});

test('abstention cases keep only explicit forbidden temptations', () => {
  const cases = publicFixture().cases.filter(item => item.expected.answerPolicy === 'abstain');

  assert.equal(cases.length, 6);
  assert.deepEqual(new Set(cases.map(item => item.expected.abstentionReason)), ABSTENTION_REASONS);
  for (const item of cases) {
    assert.deepEqual(item.expected.resultIDs, []);
    assert.deepEqual(item.expected.evidenceIDs, []);
    assert.ok(item.expected.forbiddenResultIDs.length > 0);
  }
});

test('code-switched cases require both source languages', () => {
  const cases = publicFixture().cases.filter(item => item.relationship === 'codeSwitched');

  assert.equal(cases.length, 6);
  for (const item of cases) {
    assert.equal(item.query.language, 'mixed');
    const languages = new Set(item.corpus.evidence.map(entry => entry.language));
    assert.ok(languages.has('en') && languages.has('es'));
  }
});

test('public verifier rejects drift', () => {
  const document = publicFixture();
  document.cases[0].query.text = 'A valid but noncanonical query';
  withTempDir(dir => {
    const fixture = join(dir, 'fixture.json');
    writeFileSync(fixture, JSON.stringify(document));

    assert.throws(
      () => mainFromArgs(['verify-public', '--fixture', fixture]),
      error => error instanceof MeetingMemoryGraphQualityError && /is not canonical/.test(error.message),
    );
  });
});

test('loader rejects duplicate json keys', () => {
  withTempDir(dir => {
    const fixture = join(dir, 'fixture.json');
    writeFileSync(fixture, '{"schemaVersion": 1, "schemaVersion": 1}');

    assert.throws(
      () => loadJson(fixture, 'fixture'),
      error => error instanceof MeetingMemoryGraphQualityError && /duplicate key: schemaVersion/.test(error.message),
    );
  });
});

test('fixture rejects unknown expected identity', () => {
  const document = publicFixture();
  document.cases[0].expected.resultIDs = ['fact-missing'];

  assert.throws(
    () => validateFixture(document),
    error => error instanceof MeetingMemoryGraphQualityError && /must reference the case corpus/.test(error.message),
  );
});

test('fixture rejects generated or stale required truth', () => {
  for (const mutation of ['generated', 'stale']) {
    const document = publicFixture();
    const item = document.cases[0];
    const resultId = item.expected.resultIDs[0];
    const fact = item.corpus.facts.find(entry => entry.id === resultId);
    if (mutation === 'generated') {
      fact.origin = 'generated';
    } else {
      fact.stale = true;
    }

    assert.throws(
      () => validateFixture(document),
      error => error instanceof MeetingMemoryGraphQualityError && /current confirmed\/manual truth/.test(error.message),
    );
  }
});

test('fixture rejects evidence not owned by required result', () => {
  const document = publicFixture();
  const item = document.cases[0];
  item.expected.evidenceIDs = [item.corpus.evidence[2].id];

  assert.throws(
    () => validateFixture(document),
    error => error instanceof MeetingMemoryGraphQualityError
      && /must exactly support the required results/.test(error.message),
  );
});

test('fixture rejects incomplete exact evidence', () => {
  const document = publicFixture();
  const item = document.cases.find(
    entry => entry.job === 'changeSince' && entry.relationship === 'englishToEnglish',
  );
  item.expected.evidenceIDs.pop();

  assert.throws(
    () => validateFixture(document),
    error => error instanceof MeetingMemoryGraphQualityError
      && /must exactly support the required results/.test(error.message),
  );
});

test('fixture rejects non-current required status', () => {
  const document = publicFixture();
  const item = document.cases[0];
  const resultId = item.expected.resultIDs[0];
  const fact = item.corpus.facts.find(entry => entry.id === resultId);
  fact.status = 'superseded';

  assert.throws(
    () => validateFixture(document),
    error => error instanceof MeetingMemoryGraphQualityError && /current confirmed\/manual truth/.test(error.message),
  );
});

test('fixture requires forbidden temptations', () => {
  const document = publicFixture();
  document.cases[0].expected.forbiddenResultIDs = [];

  assert.throws(
    () => validateFixture(document),
    error => error instanceof MeetingMemoryGraphQualityError && /must name unsupported temptations/.test(error.message),
  );
});

test('fixture rejects cross-case identity reuse', () => {
  const document = publicFixture();
  const firstMeetingId = document.cases[0].corpus.meetings[0].id;
  const second = document.cases[1].corpus;
  const replacedId = second.meetings[0].id;
  second.meetings[0].id = firstMeetingId;
  for (const evidence of second.evidence) {
    if (evidence.meetingID === replacedId) {
      evidence.meetingID = firstMeetingId;
    }
  }

  assert.throws(
    () => validateFixture(document),
    error => error instanceof MeetingMemoryGraphQualityError
      && /must keep meeting IDs isolated across cases/.test(error.message),
  );
});

test('fixture rejects unsupported abstention label', () => {
  const document = publicFixture();
  const abstention = document.cases.find(item => item.relationship === 'abstention');
  abstention.expected.abstentionReason = 'unsupportedConflict';

  assert.throws(
    () => validateFixture(document),
    error => error instanceof MeetingMemoryGraphQualityError && /does not match the job contract/.test(error.message),
  );
});

test('fixture rejects incomplete distribution', () => {
  const document = publicFixture();
  document.cases.pop();

  assert.throws(
    () => validateFixture(document),
    error => error instanceof MeetingMemoryGraphQualityError && /distribution must be exactly/.test(error.message),
  );
});

test('fixture rejects relationship language drift', () => {
  const document = publicFixture();
  const item = document.cases.find(entry => entry.relationship === 'englishToSpanish');
  item.corpus.evidence[0].language = 'en';

  assert.throws(
    () => validateFixture(document),
    error => error instanceof MeetingMemoryGraphQualityError
      && /does not match its bilingual relationship/.test(error.message),
  );
});
