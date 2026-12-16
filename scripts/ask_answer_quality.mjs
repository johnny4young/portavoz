#!/usr/bin/env node
// Separately versioned Ask answer judge (D315).
// Content-free observations carry outcomes, citation identities, and a character
// count — never answer text. Prose quality stays explicitly notEvaluated.

import {realpathSync, writeFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import * as retrieval from './ask_quality.mjs';
import {canonicalJson} from './strict_json.mjs';

export const ANSWER_SCHEMA_VERSION = 1;
export const SAFE_CHECKSUM = /^[0-9a-f]{64}$/;
export const OBSERVATION_KIND = 'portavoz-ask-answer-observations';
export const SCORECARD_KIND = 'portavoz-ask-answer-scorecard';
export const OUTCOMES = new Set(['answered', 'abstained']);
export const ANSWERING_MODES = new Set(['on-device', 'unavailable']);
export const MAXIMUM_CITATIONS = 20;

export const AskAnswerQualityError = retrieval.AskQualityError;
export {retrieval};

export function validateAnswerObservations(document, fixture) {
  const root = retrieval.objectShape(document, 'observations', [
    'schemaVersion',
    'kind',
    'fixtureGeneration',
    'fixtureChecksum',
    'adapter',
    'answers',
  ]);
  if (retrieval.integer(root.schemaVersion, 'observations.schemaVersion') !== ANSWER_SCHEMA_VERSION) {
    throw new AskAnswerQualityError(`observations.schemaVersion must be ${ANSWER_SCHEMA_VERSION}`);
  }
  if (root.kind !== OBSERVATION_KIND) {
    throw new AskAnswerQualityError(`observations.kind must be ${OBSERVATION_KIND}`);
  }
  const generation = retrieval.safeString(
    root.fixtureGeneration,
    'observations.fixtureGeneration',
    retrieval.SAFE_GENERATION,
  );
  if (generation !== fixture.generation) {
    throw new AskAnswerQualityError('observations.fixtureGeneration does not match the fixture');
  }
  const checksum = retrieval.safeString(
    root.fixtureChecksum,
    'observations.fixtureChecksum',
    SAFE_CHECKSUM,
  );
  if (checksum !== fixture.checksum) {
    throw new AskAnswerQualityError('observations.fixtureChecksum does not match the fixture');
  }
  const adapter = retrieval.objectShape(root.adapter, 'observations.adapter', [
    'id',
    'version',
    'answering',
  ]);
  const subject = {
    adapterID: retrieval.safeString(adapter.id, 'observations.adapter.id'),
    adapterVersion: retrieval.safeString(adapter.version, 'observations.adapter.version'),
    answering: retrieval.enumValue(adapter.answering, 'observations.adapter.answering', ANSWERING_MODES),
  };

  if (!Array.isArray(root.answers) || root.answers.length === 0) {
    throw new AskAnswerQualityError('observations.answers must be a nonempty array');
  }
  const answers = {};
  for (let index = 0; index < root.answers.length; index += 1) {
    const path = `observations.answers[${index}]`;
    const answer = retrieval.objectShape(root.answers[index], path, [
      'queryID',
      'outcome',
      'citedSegmentIDs',
      'answerCharacterCount',
    ]);
    const queryId = retrieval.safeString(answer.queryID, `${path}.queryID`);
    if (!Object.hasOwn(fixture.queries, queryId)) {
      throw new AskAnswerQualityError(`${path}.queryID is absent from the fixture`);
    }
    if (Object.hasOwn(answers, queryId)) {
      throw new AskAnswerQualityError(`observations judge query ${queryId} more than once`);
    }
    const outcome = retrieval.enumValue(answer.outcome, `${path}.outcome`, OUTCOMES);
    const cited = retrieval.stringArray(answer.citedSegmentIDs, `${path}.citedSegmentIDs`, MAXIMUM_CITATIONS);
    if (new Set(cited).size !== cited.length) {
      throw new AskAnswerQualityError(`${path} repeats a citation`);
    }
    const unknown = cited.filter(segmentId => !Object.hasOwn(fixture.segments, segmentId));
    if (unknown.length > 0) {
      throw new AskAnswerQualityError(`${path} cites a segment absent from the corpus: ${unknown[0]}`);
    }
    if (outcome === 'abstained' && cited.length > 0) {
      throw new AskAnswerQualityError(`${path} abstained but still carries citations`);
    }
    if (outcome === 'answered' && cited.length === 0) {
      throw new AskAnswerQualityError(`${path} answered without a single citation`);
    }
    const characterCount = retrieval.integer(
      answer.answerCharacterCount,
      `${path}.answerCharacterCount`,
      0,
      100_000,
    );
    if (outcome === 'answered' && characterCount === 0) {
      throw new AskAnswerQualityError(`${path} answered with an empty answer artifact`);
    }
    answers[queryId] = {
      outcome,
      cited,
      answerCharacterCount: characterCount,
    };
  }

  const missing = Object.keys(fixture.queries)
    .filter(queryId => !Object.hasOwn(answers, queryId))
    .sort();
  if (missing.length > 0) {
    throw new AskAnswerQualityError(`observations never judge query ${missing[0]}`);
  }
  return {subject, answers};
}

export function validateFloors(document) {
  const floors = retrieval.objectShape(document, 'floors', [
    'answerOutcomeAccuracy',
    'citationPrecision',
    'evidenceRecall',
    'maximumHardNegativeCitations',
  ]);
  return {
    answerOutcomeAccuracy: retrieval.number(floors.answerOutcomeAccuracy, 'floors.answerOutcomeAccuracy', 0, 1),
    citationPrecision: retrieval.number(floors.citationPrecision, 'floors.citationPrecision', 0, 1),
    evidenceRecall: retrieval.number(floors.evidenceRecall, 'floors.evidenceRecall', 0, 1),
    maximumHardNegativeCitations: retrieval.integer(
      floors.maximumHardNegativeCitations,
      'floors.maximumHardNegativeCitations',
      0,
    ),
  };
}

export function judge(fixture, observationDocument, {floors = null} = {}) {
  const validated = validateAnswerObservations(observationDocument, fixture);
  const answers = validated.answers;

  const outcomeMatches = [];
  const precisions = [];
  const recalls = [];
  let falseAnswers = 0;
  let missedAnswers = 0;
  let hardNegativeCitations = 0;
  let answeredCount = 0;

  for (const [queryId, query] of Object.entries(fixture.queries)) {
    const answer = answers[queryId];
    const shouldAnswer = query.answerPolicy === 'answer';
    const answered = answer.outcome === 'answered';
    outcomeMatches.push(answered === shouldAnswer ? 1.0 : 0.0);
    if (answered) {
      answeredCount += 1;
      const cited = answer.cited;
      const grounded = cited.filter(segmentId => Object.hasOwn(query.relevant, segmentId));
      precisions.push(grounded.length / cited.length);
      for (const segmentId of cited) {
        if (query.hardNegatives.has(segmentId)) hardNegativeCitations += 1;
      }
      if (!shouldAnswer) falseAnswers += 1;
    } else if (shouldAnswer) {
      missedAnswers += 1;
    }
    if (shouldAnswer) {
      const matched = answer.cited.filter(segmentId => Object.hasOwn(query.relevant, segmentId)).length;
      recalls.push(matched / Object.keys(query.relevant).length);
    }
  }

  const metrics = {
    answerOutcomeAccuracy: retrieval.average(outcomeMatches),
    citationPrecision: retrieval.average(precisions),
    evidenceRecall: retrieval.average(recalls),
    falseAnswerCount: falseAnswers,
    missedAnswerCount: missedAnswers,
    hardNegativeCitationCount: hardNegativeCitations,
  };
  const scorecard = {
    schemaVersion: ANSWER_SCHEMA_VERSION,
    kind: SCORECARD_KIND,
    fixture: {
      generation: fixture.generation,
      contentSource: fixture.contentSource,
      checksum: fixture.checksum,
      queryCount: Object.keys(fixture.queries).length,
    },
    subject: validated.subject,
    counts: {
      answered: answeredCount,
      abstained: Object.keys(answers).length - answeredCount,
    },
    metrics,
    proseQuality: 'notEvaluated',
  };
  if (floors !== null) {
    scorecard.gates = {
      floors,
      floorsMet: metrics.answerOutcomeAccuracy >= floors.answerOutcomeAccuracy
        && metrics.citationPrecision >= floors.citationPrecision
        && metrics.evidenceRecall >= floors.evidenceRecall
        && metrics.hardNegativeCitationCount <= floors.maximumHardNegativeCitations,
    };
  }
  return scorecard;
}

export function loadFixture(path) {
  return retrieval.validateFixture(retrieval.loadJson(path, 'fixture'), {exactDistribution: false});
}

function parseCli(argv) {
  if (argv.length === 0) {
    throw new AskAnswerQualityError('command is required (validate, evaluate)');
  }
  const [command, ...rest] = argv;
  const options = {command, fixture: null, observations: null, floors: null, output: null};
  for (let index = 0; index < rest.length; index += 1) {
    const flag = rest[index];
    const next = () => {
      if (index + 1 >= rest.length) {
        throw new AskAnswerQualityError(`${flag} requires a value`);
      }
      index += 1;
      return rest[index];
    };
    if (flag === '--fixture') {
      options.fixture = next();
    } else if (flag === '--observations') {
      options.observations = next();
    } else if (command === 'evaluate' && flag === '--floors') {
      options.floors = next();
    } else if (command === 'evaluate' && flag === '--output') {
      options.output = next();
    } else {
      throw new AskAnswerQualityError(`unknown argument: ${flag}`);
    }
  }
  if (command !== 'validate' && command !== 'evaluate') {
    throw new AskAnswerQualityError(`unknown command: ${command}`);
  }
  if (!options.fixture || !options.observations) {
    throw new AskAnswerQualityError('--fixture and --observations are required');
  }
  return options;
}

export function mainFromArgs(argv, stdout = process.stdout) {
  const options = parseCli(argv);
  const fixture = loadFixture(options.fixture);
  const observations = retrieval.loadJson(options.observations, 'observations');
  if (options.command === 'validate') {
    validateAnswerObservations(observations, fixture);
    stdout.write('answer observations are valid\n');
    return 0;
  }
  const floors = options.floors
    ? validateFloors(retrieval.loadJson(options.floors, 'floors'))
    : null;
  const scorecard = judge(fixture, observations, {floors});
  const payload = canonicalJson(scorecard, 2);
  if (options.output) {
    writeFileSync(options.output, `${payload}\n`, 'utf8');
  } else {
    stdout.write(`${payload}\n`);
  }
  return 0;
}

export function main(argv = process.argv.slice(2)) {
  try {
    return mainFromArgs(argv);
  } catch (error) {
    if (error instanceof AskAnswerQualityError) {
      process.stderr.write(`error: ${error.message}\n`);
      return 1;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
