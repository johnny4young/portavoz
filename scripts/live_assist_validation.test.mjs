import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';

import * as validation from './live_assist_validation.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const FIXTURE_PATH = join(ROOT, 'Fixtures', 'LiveAssistValidation', 'public-bilingual-v1.json');
const BUDGET_PATH = join(ROOT, 'docs', 'evidence', 'live-assist-validation-budget.json');

function rawFixture() {
  return JSON.parse(readFileSync(FIXTURE_PATH, 'utf8'));
}

function rawBudget() {
  return JSON.parse(readFileSync(BUDGET_PATH, 'utf8'));
}

function makeHarness() {
  const fixtureDocument = rawFixture();
  const fixture = validation.validateFixture(fixtureDocument);
  const checksum = validation.fileSha256(FIXTURE_PATH);
  const budget = validation.validateBudget(rawBudget(), checksum);
  const score = (document) => {
    const observations = validation.validateObservations(document, fixture, checksum);
    return validation.evaluate(fixture, checksum, observations, budget);
  };
  const expectedDecisionFor = (questionId) => {
    for (const session of Object.values(fixture.sessions)) {
      if (Object.prototype.hasOwnProperty.call(session.events, questionId)) {
        return session.events[questionId].expectedDecision;
      }
    }
    throw new Error(`unknown question id ${questionId}`);
  };
  return {fixtureDocument, fixture, checksum, budget, score, expectedDecisionFor};
}

function perfectObservations(fixture, checksum) {
  const decisionMap = {
    question: 'prompt',
    nonQuestion: 'ignore',
    abstain: 'abstain',
  };
  const question = [];
  for (const session of Object.values(fixture.sessions)) {
    for (const [eventId, event] of Object.entries(session.events)) {
      question.push({eventID: eventId, decision: decisionMap[event.expectedDecision]});
    }
  }
  const timings = {};
  for (const domain of validation.DOMAINS) {
    timings[domain] = {
      firstResultMilliseconds: 1.0,
      steadyStateMilliseconds: Array.from({length: 8}, () => 0.1),
    };
  }
  return {
    schemaVersion: 1,
    kind: validation.OBSERVATION_KIND,
    fixtureGeneration: validation.GENERATION,
    fixtureChecksum: checksum,
    adapter: {
      id: 'oracle-control',
      version: '1.0.0',
      class: 'released-prefilter',
      installedModel: false,
    },
    run: {
      commit: 'a'.repeat(40),
      build: 'debug-tests',
      platform: 'macos',
      osVersion: '26.5.2',
      architecture: 'arm64',
      sourceState: 'clean',
    },
    questionEvents: question,
    interviewScenarios: Object.entries(fixture.interviews).map(([scenarioId, expected]) => ({
      scenarioID: scenarioId,
      questionID: expected.questionID,
      evidenceIDs: expected.evidenceIDs,
    })),
    rollingSummaryScenarios: Object.entries(fixture.summaries).map(([scenarioId, expected]) => ({
      scenarioID: scenarioId,
      selectedIDs: expected.selectedIDs,
      hasBacklog: expected.backlog,
      checkpointIDs: expected.selectedIDs,
      checkpointLanguage: expected.language,
      checkpointCharacterCount: 1,
    })),
    translationScenarios: Object.entries(fixture.translations).map(([scenarioId, expected]) => ({
      scenarioID: scenarioId,
      pair: expected.pair,
      pendingIDs: expected.pendingIDs,
      installedAssetAction: 'translate',
      downloadableAssetAction: 'requestDownloadConsent',
      retryDelaysMilliseconds: [1000, 2000, 4000, 8000, 8000],
      invalidPublicationCount: 0,
    })),
    faultScenarios: Object.entries(fixture.faults).map(([scenarioId, expected]) => ({
      scenarioID: scenarioId,
      outcome: expected.outcome,
      latePublicationCount: 0,
    })),
    timings,
    resources: {
      iterations: 8,
      wallDurationMilliseconds: 20.0,
      cpuTimeMilliseconds: 10.0,
      initialPhysicalFootprintBytes: 100_000_000,
      finalPhysicalFootprintBytes: 100_100_000,
      peakPhysicalFootprintBytes: 101_000_000,
      energyNanojoules: 1_000_000,
      maximumThermalState: 'nominal',
      powerSource: 'ac',
      lowPowerModeEnabled: false,
    },
  };
}

test('bundled model identity is accepted but cannot claim model-free', () => {
  const {fixture, checksum} = makeHarness();
  const observations = perfectObservations(fixture, checksum);
  observations.adapter = {
    id: 'portavoz-live-question-maxent-en-es-v1',
    version: '1.0.0',
    class: 'bundled-model',
    installedModel: true,
  };
  const validated = validation.validateObservations(observations, fixture, checksum);
  assert.equal(validated.adapter.class, 'bundled-model');

  observations.adapter.installedModel = false;
  assert.throws(
    () => validation.validateObservations(observations, fixture, checksum),
    /adapter model identity differs/,
  );
});

test('fixture freezes every live assistance surface', () => {
  const {fixture} = makeHarness();
  assert.equal(Object.keys(fixture.sessions).length, 4);
  assert.equal(
    Object.values(fixture.sessions).reduce(
      (sum, item) => sum + Object.keys(item.events).length,
      0,
    ),
    32,
  );
  assert.equal(fixture.exposureSeconds, 7_200);
  assert.equal(Object.keys(fixture.interviews).length, 7);
  assert.equal(Object.keys(fixture.summaries).length, 5);
  assert.equal(Object.keys(fixture.translations).length, 6);
  assert.equal(Object.keys(fixture.faults).length, 8);
  const profiles = new Set(Object.values(fixture.sessions).map((item) => item.profile));
  assert.deepEqual(profiles, validation.PROFILES);
});

test('question ground truth is balanced per profile', () => {
  const {fixture} = makeHarness();
  for (const session of Object.values(fixture.sessions)) {
    assert.deepEqual(
      Object.values(session.events)
        .map((event) => event.expectedDecision)
        .sort(),
      [
        'abstain',
        'abstain',
        'nonQuestion',
        'nonQuestion',
        'nonQuestion',
        'question',
        'question',
        'question',
      ],
    );
  }
});

test('fixture rejects duplicate identity and scope drift', () => {
  const {fixtureDocument} = makeHarness();
  const duplicate = structuredClone(fixtureDocument);
  duplicate.questionSessions[0].events[1].id = duplicate.questionSessions[0].events[0].id;
  assert.throws(() => validation.validateFixture(duplicate), /duplicate fixture identity/);

  const drift = structuredClone(fixtureDocument);
  drift.translationScenarios[0].expectedPendingIDs = [drift.interviewScenarios[0].segments[0].id];
  assert.throws(() => validation.validateFixture(drift), /unknown identity/);
});

test('perfect content-free measurement passes targets', () => {
  const {fixture, checksum, score} = makeHarness();
  const scorecard = score(perfectObservations(fixture, checksum));
  const encoded = JSON.stringify(scorecard);
  assert.equal(scorecard.measurementStatus, 'complete');
  assert.equal(scorecard.servingCandidateStatus, 'pass');
  assert.equal(Object.values(scorecard.gates).every(Boolean), true);
  assert.equal(scorecard.metrics.falsePromptsPerHour, 0);
  assert.equal(scorecard.authority, 'controlled-local');
  for (const forbidden of [
    'questionSessions',
    'Could you explain',
    'El presupuesto',
    'referenceSummary',
    'answerText',
  ]) {
    assert.equal(encoded.includes(forbidden), false);
  }
});

test('false prompts, missed questions, and no abstention are below target', () => {
  const {fixture, checksum, score, expectedDecisionFor} = makeHarness();
  const observations = perfectObservations(fixture, checksum);
  const questionIds = observations.questionEvents
    .filter((row) => expectedDecisionFor(row.eventID) === 'question')
    .slice(0, 2)
    .map((row) => row.eventID);
  const nonQuestionIds = observations.questionEvents
    .filter((row) => expectedDecisionFor(row.eventID) === 'nonQuestion')
    .slice(0, 2)
    .map((row) => row.eventID);
  const abstainIds = observations.questionEvents
    .filter((row) => expectedDecisionFor(row.eventID) === 'abstain')
    .slice(0, 2)
    .map((row) => row.eventID);
  const byId = Object.fromEntries(observations.questionEvents.map((row) => [row.eventID, row]));
  for (const id of questionIds) {
    byId[id].decision = 'ignore';
  }
  for (const id of nonQuestionIds) {
    byId[id].decision = 'prompt';
  }
  for (const id of abstainIds) {
    byId[id].decision = 'ignore';
  }

  const scorecard = score(observations);
  assert.equal(scorecard.measurementStatus, 'complete');
  assert.equal(scorecard.servingCandidateStatus, 'belowTarget');
  assert.equal(scorecard.gates.falsePromptsPerHour, false);
  assert.equal(scorecard.gates.abstentionAccuracy, false);
});

test('scenario inventory must be exact and unique', () => {
  const {fixture, checksum} = makeHarness();
  const missingInterview = perfectObservations(fixture, checksum);
  missingInterview.interviewScenarios.pop();
  assert.throws(
    () => validation.validateObservations(missingInterview, fixture, checksum),
    /must contain/,
  );

  const duplicateEvent = perfectObservations(fixture, checksum);
  duplicateEvent.questionEvents[1].eventID = duplicateEvent.questionEvents[0].eventID;
  assert.throws(
    () => validation.validateObservations(duplicateEvent, fixture, checksum),
    /duplicate or unknown/,
  );
});

test('late publication and fault outcome remain blocking targets', () => {
  const {fixture, checksum, score} = makeHarness();
  const observations = perfectObservations(fixture, checksum);
  observations.faultScenarios[0].latePublicationCount = 1;
  observations.faultScenarios[1].outcome = 'cancelled';
  const scorecard = score(observations);
  assert.equal(scorecard.servingCandidateStatus, 'belowTarget');
  assert.equal(scorecard.gates.noLatePublication, false);
  assert.equal(scorecard.gates.faultOutcomeAccuracy, false);
});

test('checkpoint and translation reliability are blocking targets', () => {
  const {fixture, checksum, score} = makeHarness();
  const observations = perfectObservations(fixture, checksum);
  observations.rollingSummaryScenarios[0].checkpointIDs = [];
  observations.translationScenarios[0].invalidPublicationCount = 1;
  observations.translationScenarios[1].retryDelaysMilliseconds = [1, 1, 1, 1, 1];

  const scorecard = score(observations);
  assert.equal(scorecard.servingCandidateStatus, 'belowTarget');
  assert.equal(scorecard.gates.summaryPolicyExactAccuracy, false);
  assert.equal(scorecard.gates.translationPolicyExactAccuracy, false);
});

test('runtime evidence rejects NaN, bool, and impossible peak', () => {
  const {fixture, checksum} = makeHarness();
  for (const value of [true, Number.NaN, -1]) {
    const observations = perfectObservations(fixture, checksum);
    observations.timings.interview.firstResultMilliseconds = value;
    assert.throws(
      () => validation.validateObservations(observations, fixture, checksum),
      validation.LiveAssistValidationError,
    );
  }
  const badPeak = perfectObservations(fixture, checksum);
  badPeak.resources.peakPhysicalFootprintBytes = 1;
  assert.throws(
    () => validation.validateObservations(badPeak, fixture, checksum),
    /peak is inconsistent/,
  );

  const shortSamples = perfectObservations(fixture, checksum);
  shortSamples.timings.questionDetection.steadyStateMilliseconds.pop();
  assert.throws(
    () => validation.validateObservations(shortSamples, fixture, checksum),
    /sample count differs/,
  );
});

test('dirty or thermally loaded run is informational', () => {
  const {fixture, checksum, score} = makeHarness();
  const dirty = perfectObservations(fixture, checksum);
  dirty.run.sourceState = 'dirty';
  dirty.resources.maximumThermalState = 'fair';
  assert.equal(score(dirty).authority, 'informational');

  const battery = perfectObservations(fixture, checksum);
  battery.resources.powerSource = 'battery';
  assert.equal(score(battery).authority, 'informational');
});

test('canonical checksums and duplicate-key loader are fail-closed', () => {
  const {checksum} = makeHarness();
  assert.equal(checksum, validation.CANONICAL_FIXTURE_SHA256);
  assert.equal(validation.fileSha256(BUDGET_PATH), validation.CANONICAL_BUDGET_SHA256);

  const stale = rawBudget();
  stale.fixtureChecksum = '0'.repeat(64);
  assert.throws(() => validation.validateBudget(stale, checksum), /stale/);

  const dir = mkdtempSync(join(tmpdir(), 'live-assist-dup-'));
  try {
    const filePath = join(dir, 'duplicate.json');
    writeFileSync(filePath, '{"schemaVersion":1,"schemaVersion":1}', 'utf8');
    assert.throws(() => validation.loadJson(filePath, 'fixture'), /duplicate key/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI scores complete baseline and can require targets', () => {
  const {fixture, checksum, expectedDecisionFor} = makeHarness();
  const dir = mkdtempSync(join(tmpdir(), 'live-assist-cli-'));
  try {
    const observationsPath = join(dir, 'observations.json');
    const scorecardPath = join(dir, 'scorecard.json');
    const observations = perfectObservations(fixture, checksum);
    const falsePrompts = observations.questionEvents
      .filter((row) => expectedDecisionFor(row.eventID) === 'nonQuestion')
      .slice(0, 2);
    for (const row of falsePrompts) {
      row.decision = 'prompt';
    }
    writeFileSync(observationsPath, JSON.stringify(observations), 'utf8');
    const script = join(ROOT, 'scripts', 'live_assist_validation.mjs');
    const baseArgs = [
      script,
      'score',
      '--fixture',
      FIXTURE_PATH,
      '--budget',
      BUDGET_PATH,
      '--observations',
      observationsPath,
      '--output',
      scorecardPath,
    ];
    const baseline = spawnSync(process.execPath, baseArgs, {encoding: 'utf8'});
    assert.equal(baseline.status, 0, baseline.stderr);
    assert.equal(
      JSON.parse(readFileSync(scorecardPath, 'utf8')).servingCandidateStatus,
      'belowTarget',
    );

    const requiredOutput = join(dir, 'required-scorecard.json');
    const requiredArgs = [...baseArgs.slice(0, -1), requiredOutput, '--require-targets'];
    const required = spawnSync(process.execPath, requiredArgs, {encoding: 'utf8'});
    assert.equal(required.status, 1);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('scorecard writer never replaces existing evidence', () => {
  const dir = mkdtempSync(join(tmpdir(), 'live-assist-write-'));
  try {
    const output = join(dir, 'scorecard.json');
    validation.writeJson(output, {state: 'first'});
    const first = readFileSync(output);
    assert.throws(() => validation.writeJson(output, {state: 'second'}), /already exists/);
    assert.deepEqual(readFileSync(output), first);
    assert.equal(statSync(output).mode & 0o777, 0o600);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
