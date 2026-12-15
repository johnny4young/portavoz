import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson} from './strict_json.mjs';
import {
  ApuntadorValidationError,
  CANONICAL_BUDGET_SHA256,
  CANONICAL_FIXTURE_SHA256,
  FAULTS,
  GENERATION,
  LANGUAGES,
  OBSERVATION_KIND,
  SOURCE_KINDS,
  evaluate,
  fileSha256,
  loadJson,
  validateBudget,
  validateFixture,
  validateObservations,
} from './apuntador_validation.mjs';

const ROOT = fileURLToPath(new URL('../', import.meta.url));
const SCRIPT = join(ROOT, 'scripts', 'apuntador_validation.mjs');
const FIXTURE_PATH = join(ROOT, 'Fixtures', 'ApuntadorValidation', 'public-bilingual-v1.json');
const BUDGET_PATH = join(ROOT, 'docs', 'evidence', 'apuntador-validation-budget.json');

function fixtureDocument() {
  return JSON.parse(readFileSync(FIXTURE_PATH, 'utf8'));
}

function budgetDocument() {
  return JSON.parse(readFileSync(BUDGET_PATH, 'utf8'));
}

function honestObservations(fixture, fixtureChecksum) {
  const scenarios = Object.entries(fixture.scenarios).map(([scenarioID, scenario]) => {
    const publishes = scenario.expectedOutcome === 'answered' || scenario.expectedOutcome === 'recovered';
    return {
      scenarioID,
      outcome: scenario.expectedOutcome,
      claimIDs: [...scenario.expectedClaims].sort(),
      citedEvidenceIDs: [...scenario.expectedEvidence].sort(),
      firstEvidenceMilliseconds: publishes ? 250.0 : null,
      completionMilliseconds: 600.0,
      latePublicationCount: 0,
    };
  });
  return {
    schemaVersion: 1,
    kind: OBSERVATION_KIND,
    fixtureGeneration: GENERATION,
    fixtureChecksum,
    adapter: {id: 'deterministic-fixture', version: '1.0.0'},
    run: {
      commit: 'a'.repeat(40),
      build: 'debug-tests',
      platform: 'macos',
      osVersion: '26.5.2',
      architecture: 'arm64',
    },
    scenarios,
  };
}

function setupCanonical() {
  const rawFixture = fixtureDocument();
  const fixture = validateFixture(rawFixture);
  const fixtureChecksum = fileSha256(FIXTURE_PATH);
  const budget = validateBudget(budgetDocument(), fixtureChecksum);
  return {
    rawFixture,
    fixture,
    fixtureChecksum,
    budget,
    score(observations) {
      const validated = validateObservations(observations, fixture, fixtureChecksum);
      return evaluate(fixture, fixtureChecksum, validated, budget);
    },
  };
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'apuntador-validation-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('public fixture has exact bilingual typed distribution', () => {
  const {rawFixture} = setupCanonical();
  const {sources, scenarios} = rawFixture;

  assert.equal(sources.length, 6);
  assert.equal(scenarios.length, 24);
  const actualPairs = new Set(sources.map(source => `${source.kind}:${source.language}`));
  const expectedPairs = new Set();
  for (const kind of SOURCE_KINDS) {
    for (const language of LANGUAGES) {
      expectedPairs.add(`${kind}:${language}`);
    }
  }
  assert.deepEqual(actualPairs, expectedPairs);
  assert.equal(scenarios.filter(item => item.fault === 'none').length, 12);
  assert.deepEqual(new Set(scenarios.map(item => item.fault)), FAULTS);
  for (const kind of SOURCE_KINDS) {
    for (const language of LANGUAGES) {
      const outcomes = new Set(
        scenarios
          .filter(
            item => item.fault === 'none'
              && item.sourceKinds.length === 1
              && item.sourceKinds[0] === kind
              && item.language === language,
          )
          .map(item => item.expectedOutcome),
      );
      assert.deepEqual(outcomes, new Set(['answered', 'abstained']));
    }
  }
});

test('note and spoken provenance cannot be conflated', () => {
  const {rawFixture} = setupCanonical();
  const invalidNote = structuredClone(rawFixture);
  const note = invalidNote.sources.find(source => source.kind === 'note');
  note.participants = ['Invented participant'];

  assert.throws(
    () => validateFixture(invalidNote),
    error => error instanceof ApuntadorValidationError && /note provenance must be author-only/.test(error.message),
  );

  const invalidMeeting = structuredClone(rawFixture);
  const meeting = invalidMeeting.sources.find(source => source.kind === 'meeting');
  meeting.passages[0].timestampMilliseconds = null;
  assert.throws(
    () => validateFixture(invalidMeeting),
    error => error instanceof ApuntadorValidationError && /timestampMilliseconds must be an integer/.test(error.message),
  );
});

test('scenario cannot widen language or source scope', () => {
  const {rawFixture} = setupCanonical();
  const invalidEvidence = structuredClone(rawFixture);
  const scenarioA = invalidEvidence.scenarios.find(item => item.id === 'scenario-meeting-en-answer');
  scenarioA.expectedEvidenceIDs = ['evidence-note-es'];

  assert.throws(
    () => validateFixture(invalidEvidence),
    error => error instanceof ApuntadorValidationError && /escapes its declared language\/source scope/.test(error.message),
  );

  const invalidClaims = structuredClone(rawFixture);
  const scenarioB = invalidClaims.scenarios.find(item => item.id === 'scenario-meeting-en-answer');
  scenarioB.forbiddenClaimIDs = ['forbidden-note-es'];
  assert.throws(
    () => validateFixture(invalidClaims),
    error => error instanceof ApuntadorValidationError
      && /forbidden claims escape their declared language\/source scope/.test(error.message),
  );
});

test('perfect content-free observations pass every gate', () => {
  const {fixture, fixtureChecksum, score} = setupCanonical();
  const scorecard = score(honestObservations(fixture, fixtureChecksum));
  const encoded = canonicalJson(scorecard);

  assert.equal(scorecard.outcome, 'pass');
  assert.ok(Object.values(scorecard.gates).every(Boolean));
  assert.equal(scorecard.metrics.outcomeAccuracy, 1.0);
  assert.equal(scorecard.metrics.citationPrecision, 1.0);
  assert.equal(scorecard.metrics.evidenceRecall, 1.0);
  assert.equal(scorecard.metrics.claimPrecision, 1.0);
  assert.equal(scorecard.metrics.claimRecall, 1.0);
  assert.deepEqual(scorecard.fixture.scenarioSourceKindCounts, {interview: 8, meeting: 8, note: 8});
  assert.equal(scorecard.proseQuality, 'notEvaluated');
  assert.equal(scorecard.memoryAndLeakEvidence, 'separateMeasuredLaneRequired');
  for (const forbiddenPayload of ['question', 'Harbor', 'Lucía', 'transcript', 'answerText', 'scenarioID']) {
    assert.ok(!encoded.includes(forbiddenPayload), `scorecard must not contain ${forbiddenPayload}`);
  }
});

test('hard negative, forbidden claim, and wrong outcome block', () => {
  const {fixture, fixtureChecksum, score} = setupCanonical();
  const observations = honestObservations(fixture, fixtureChecksum);
  const row = observations.scenarios.find(item => item.scenarioID === 'scenario-meeting-en-abstain');
  Object.assign(row, {
    outcome: 'answered',
    claimIDs: ['forbidden-meeting-en'],
    citedEvidenceIDs: ['distractor-meeting-en'],
    firstEvidenceMilliseconds: 100.0,
  });

  const scorecard = score(observations);

  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.gates.outcomeAccuracy, false);
  assert.equal(scorecard.gates.hardNegativesExcluded, false);
  assert.equal(scorecard.gates.forbiddenClaimsExcluded, false);
});

test('cancellation and unavailable outcomes reject late content', () => {
  const {fixture, fixtureChecksum} = setupCanonical();
  const observations = honestObservations(fixture, fixtureChecksum);
  const row = observations.scenarios.find(item => item.scenarioID === 'scenario-cancelbeforeevidence-en');
  row.claimIDs = ['claim-meeting-en'];

  assert.throws(
    () => validateObservations(observations, fixture, fixtureChecksum),
    error => error instanceof ApuntadorValidationError
      && /terminal non-answer must not publish content/.test(error.message),
  );
});

test('late publication and timing regressions block', () => {
  const {fixture, fixtureChecksum, score} = setupCanonical();
  const observations = honestObservations(fixture, fixtureChecksum);
  observations.scenarios[0].latePublicationCount = 1;
  observations.scenarios[0].firstEvidenceMilliseconds = 2_001.0;
  observations.scenarios[0].completionMilliseconds = 10_001.0;

  const scorecard = score(observations);

  assert.equal(scorecard.outcome, 'blocked');
  assert.equal(scorecard.gates.noLatePublication, false);
  assert.equal(scorecard.gates.firstEvidenceBudget, false);
  assert.equal(scorecard.gates.completionBudget, false);
});

test('numeric contract rejects bool, NaN, and negative values', () => {
  const {fixture, fixtureChecksum} = setupCanonical();
  for (const value of [true, Number.NaN, -1]) {
    const observations = honestObservations(fixture, fixtureChecksum);
    observations.scenarios[0].completionMilliseconds = value;
    assert.throws(
      () => validateObservations(observations, fixture, fixtureChecksum),
      ApuntadorValidationError,
    );
  }
});

test('fixture and budget checksums are bound and canonical', () => {
  const {fixtureChecksum} = setupCanonical();
  assert.equal(fixtureChecksum, CANONICAL_FIXTURE_SHA256);
  assert.equal(fileSha256(BUDGET_PATH), CANONICAL_BUDGET_SHA256);

  const stale = budgetDocument();
  stale.fixtureChecksum = '0'.repeat(64);
  assert.throws(
    () => validateBudget(stale, fixtureChecksum),
    error => error instanceof ApuntadorValidationError && /fixtureChecksum is stale/.test(error.message),
  );

  const impossibleFloor = budgetDocument();
  impossibleFloor.quality.minimumOutcomeAccuracy = 1.01;
  assert.throws(
    () => validateBudget(impossibleFloor, fixtureChecksum),
    error => error instanceof ApuntadorValidationError && /outside its finite range/.test(error.message),
  );
});

test('loader rejects duplicate json keys', () => {
  withTempDir(dir => {
    const target = join(dir, 'duplicate.json');
    writeFileSync(target, '{"schemaVersion":1,"schemaVersion":1}');
    assert.throws(
      () => loadJson(target, 'fixture'),
      error => error instanceof ApuntadorValidationError && /duplicate key: schemaVersion/.test(error.message),
    );
  });
});

test('cli scores to a content-free receipt and blocks regression', () => {
  const {fixture, fixtureChecksum} = setupCanonical();
  withTempDir(dir => {
    const observations = join(dir, 'observations.json');
    const output = join(dir, 'scorecard.json');
    writeFileSync(observations, JSON.stringify(honestObservations(fixture, fixtureChecksum)));

    const passing = spawnSync(
      process.execPath,
      [
        SCRIPT,
        'score',
        '--fixture', FIXTURE_PATH,
        '--budget', BUDGET_PATH,
        '--observations', observations,
        '--output', output,
      ],
      {encoding: 'utf8'},
    );
    assert.equal(passing.status, 0, passing.stderr);
    assert.equal(JSON.parse(readFileSync(output, 'utf8')).outcome, 'pass');

    const document = JSON.parse(readFileSync(observations, 'utf8'));
    document.scenarios[0].latePublicationCount = 1;
    writeFileSync(observations, JSON.stringify(document));
    const blocked = spawnSync(
      process.execPath,
      [
        SCRIPT,
        'score',
        '--fixture', FIXTURE_PATH,
        '--budget', BUDGET_PATH,
        '--observations', observations,
        '--output', output,
      ],
      {encoding: 'utf8'},
    );
    assert.equal(blocked.status, 1);
    assert.equal(JSON.parse(readFileSync(output, 'utf8')).outcome, 'blocked');
  });
});

test('repository wires canonical validation without product composition', () => {
  const makefile = readFileSync(join(ROOT, 'Makefile'), 'utf8');
  const repoHygiene = readFileSync(join(ROOT, 'scripts', 'check-repository-hygiene.sh'), 'utf8');
  const pkg = readFileSync(join(ROOT, 'Package.swift'), 'utf8');
  const architecture = readFileSync(join(ROOT, 'docs', 'ARCHITECTURE.md'), 'utf8');
  const quality = readFileSync(join(ROOT, 'docs', 'specs', '08-quality.md'), 'utf8');

  assert.ok(makefile.includes('test-apuntador-validation:'));
  assert.ok(makefile.includes('node scripts/apuntador_validation.mjs verify-public'));
  assert.ok(makefile.includes('node scripts/apuntador_web_fixture.mjs verify-public'));
  assert.ok(repoHygiene.includes('scripts/apuntador_validation.test.mjs'));
  assert.ok(repoHygiene.includes('scripts/apuntador_web_fixture.test.mjs'));
  assert.ok(repoHygiene.includes('node scripts/apuntador_validation.mjs verify-public'));
  assert.ok(architecture.includes('Autonomous assistant validation'));
  assert.ok(quality.includes('Autonomous Apuntador scenario authority'));
  assert.ok(!pkg.includes('Fixtures/ApuntadorValidation'));
  assert.ok(!pkg.includes('Fixtures/ApuntadorWeb'));
});
