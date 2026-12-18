#!/usr/bin/env node
// Canonical query-first contract for Portavoz Meeting Memory Graph research.

import {createHash} from 'node:crypto';
import {mkdirSync, readFileSync, realpathSync, statSync, writeFileSync} from 'node:fs';
import {homedir} from 'node:os';
import {dirname, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export const SCHEMA_VERSION = 1;
export const FIXTURE_KIND = 'meeting-memory-graph-query-fixture';
export const GENERATION = 'public-synthetic-v1';
export const CONTENT_SOURCE = 'public-synthetic-only';
export const JOBS = [
  'decisionHistory',
  'changeSince',
  'personCommitments',
  'commitmentBlockers',
  'firstDiscussion',
  'decisionConflicts',
];
export const RELATIONSHIPS = [
  'englishToEnglish',
  'spanishToSpanish',
  'englishToSpanish',
  'spanishToEnglish',
  'codeSwitched',
  'abstention',
];
export const JOB_COUNTS = Object.fromEntries(JOBS.map(job => [job, RELATIONSHIPS.length]));
export const RELATIONSHIP_COUNTS = Object.fromEntries(
  RELATIONSHIPS.map(relationship => [relationship, JOBS.length]),
);
export const ABSTENTION_REASON_BY_JOB = {
  decisionHistory: 'insufficientConfirmedDecision',
  changeSince: 'missingTemporalBaseline',
  personCommitments: 'ambiguousPerson',
  commitmentBlockers: 'unsupportedCausalLink',
  firstDiscussion: 'staleEvidenceOnly',
  decisionConflicts: 'unsupportedConflict',
};
export const ABSTENTION_REASONS = new Set(Object.values(ABSTENTION_REASON_BY_JOB));
export const LANGUAGES = new Set(['en', 'es', 'mixed']);
export const FACT_KINDS = new Set(['decision', 'commitment', 'topicMention', 'relation']);
export const PREDICATES = new Set([
  'decisionAbout',
  'committedTo',
  'discussed',
  'changes',
  'blocks',
  'associatedWith',
  'supersedes',
  'contradicts',
]);
export const STATUSES = new Set([
  'observed',
  'confirmed',
  'open',
  'completed',
  'superseded',
  'reversed',
]);
export const ORIGINS = new Set(['generated', 'confirmed', 'manual']);
export const CURRENT_RESULT_STATUSES = {
  decision: new Set(['confirmed']),
  commitment: new Set(['open', 'completed']),
  topicMention: new Set(['confirmed']),
  relation: new Set(['confirmed']),
};
export const SAFE_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$/;
export const SAFE_GENERATION = /^[a-z0-9][a-z0-9-]{0,39}$/;

const UTF8_DECODER = new TextDecoder('utf-8', {fatal: true});

export const JOB_DEFINITIONS = [
  {
    id: 'decisionHistory',
    question: 'What did we decide about X?',
    questionSpanish: '¿Qué decidimos sobre X?',
    allowedResultKinds: ['decision'],
    ordering: 'currentConfirmedFirst',
  },
  {
    id: 'changeSince',
    question: 'What changed since the last meeting?',
    questionSpanish: '¿Qué cambió desde la última reunión?',
    allowedResultKinds: ['relation'],
    ordering: 'afterBaselineChronological',
  },
  {
    id: 'personCommitments',
    question: 'What has this person committed to?',
    questionSpanish: '¿A qué se comprometió esta persona?',
    allowedResultKinds: ['commitment'],
    ordering: 'openBeforeCompleted',
  },
  {
    id: 'commitmentBlockers',
    question: 'Which open decisions block this commitment?',
    questionSpanish: '¿Qué decisiones abiertas bloquean este compromiso?',
    allowedResultKinds: ['relation'],
    ordering: 'directEvidenceOnly',
  },
  {
    id: 'firstDiscussion',
    question: 'Where was this term first discussed?',
    questionSpanish: '¿Dónde se habló por primera vez de este término?',
    allowedResultKinds: ['topicMention'],
    ordering: 'earliestCurrentEvidenceFirst',
  },
  {
    id: 'decisionConflicts',
    question: 'Show contradictory or superseding decisions with sources.',
    questionSpanish: 'Muestra decisiones contradictorias o reemplazadas con fuentes.',
    allowedResultKinds: ['relation'],
    ordering: 'explicitRelationFirst',
  },
];

export class MeetingMemoryGraphQualityError extends Error {
  constructor(message) {
    super(message);
    this.name = 'MeetingMemoryGraphQualityError';
  }
}

function expandHome(inputPath) {
  const value = String(inputPath);
  if (value === '~') return homedir();
  if (value.startsWith('~/')) return join(homedir(), value.slice(2));
  return value;
}

export function loadJson(inputPath, label, maximumBytes = 4 * 1024 * 1024) {
  const path = expandHome(inputPath);
  let stats;
  try {
    stats = statSync(path);
  } catch (error) {
    if (error?.code === 'ENOENT') {
      throw new MeetingMemoryGraphQualityError(`${label} not found: ${path}`, {cause: error});
    }
    throw new MeetingMemoryGraphQualityError(`${label} could not be read: ${path}`, {cause: error});
  }
  if (!stats.isFile()) {
    throw new MeetingMemoryGraphQualityError(`${label} not found: ${path}`);
  }
  if (stats.size > maximumBytes) {
    throw new MeetingMemoryGraphQualityError(`${label} exceeds the size limit`);
  }
  let rawBytes;
  try {
    rawBytes = readFileSync(path);
  } catch (error) {
    throw new MeetingMemoryGraphQualityError(`${label} could not be read: ${path}`, {cause: error});
  }
  let text;
  try {
    text = UTF8_DECODER.decode(rawBytes);
  } catch (error) {
    throw new MeetingMemoryGraphQualityError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new MeetingMemoryGraphQualityError(error.message, {cause: error});
    }
    throw new MeetingMemoryGraphQualityError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
}

function objectShape(value, path, required) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new MeetingMemoryGraphQualityError(`${path} must be an object`);
  }
  const requiredKeys = new Set(required);
  const actual = new Set(Object.keys(value));
  const missing = [...requiredKeys].filter(key => !actual.has(key)).sort();
  const extra = [...actual].filter(key => !requiredKeys.has(key)).sort();
  if (missing.length > 0) {
    throw new MeetingMemoryGraphQualityError(`${path} is missing keys: ${missing.join(', ')}`);
  }
  if (extra.length > 0) {
    throw new MeetingMemoryGraphQualityError(`${path} contains forbidden keys: ${extra.join(', ')}`);
  }
  return value;
}

function safeString(value, path, pattern = SAFE_ID) {
  if (typeof value !== 'string' || !pattern.test(value)) {
    throw new MeetingMemoryGraphQualityError(`${path} has an unsafe value`);
  }
  return value;
}

function boundedText(value, path, maximum = 600) {
  if (typeof value !== 'string') {
    throw new MeetingMemoryGraphQualityError(`${path} must be text`);
  }
  const trimmed = value.trim();
  if (!trimmed || trimmed.length > maximum || trimmed.includes('\0')) {
    throw new MeetingMemoryGraphQualityError(`${path} must contain 1 to ${maximum} safe characters`);
  }
  return trimmed;
}

function enumValue(value, path, allowed) {
  if (!allowed.has(value)) {
    throw new MeetingMemoryGraphQualityError(`${path} must be one of: ${[...allowed].sort().join(', ')}`);
  }
  return value;
}

function integer(value, path, minimum = 0, maximum = null) {
  if (typeof value !== 'number' || !Number.isInteger(value)) {
    throw new MeetingMemoryGraphQualityError(`${path} must be an integer`);
  }
  if (value < minimum || (maximum !== null && value > maximum)) {
    const suffix = maximum !== null ? ` and <= ${maximum}` : '';
    throw new MeetingMemoryGraphQualityError(`${path} must be >= ${minimum}${suffix}`);
  }
  return value;
}

function stringArray(value, path, maximumCount = 12) {
  if (!Array.isArray(value) || value.length > maximumCount) {
    throw new MeetingMemoryGraphQualityError(`${path} must be an array with at most ${maximumCount} items`);
  }
  const result = value.map((item, index) => safeString(item, `${path}[${index}]`));
  if (result.length !== new Set(result).size) {
    throw new MeetingMemoryGraphQualityError(`${path} must not contain duplicates`);
  }
  return result;
}

export function fixtureDigest(document) {
  return createHash('sha256').update(canonicalJson(document, 0), 'utf8').digest('hex');
}

function queryLanguage(relationship, jobIndex) {
  if (relationship === 'englishToEnglish' || relationship === 'englishToSpanish') return 'en';
  if (relationship === 'spanishToSpanish' || relationship === 'spanishToEnglish') return 'es';
  if (relationship === 'codeSwitched') return 'mixed';
  return jobIndex % 2 ? 'es' : 'en';
}

function evidenceLanguages(relationship, jobIndex) {
  if (relationship === 'englishToEnglish' || relationship === 'spanishToEnglish') return ['en', 'en', 'en'];
  if (relationship === 'spanishToSpanish' || relationship === 'englishToSpanish') return ['es', 'es', 'es'];
  if (relationship === 'codeSwitched') return ['en', 'es', 'mixed'];
  const language = jobIndex % 2 ? 'es' : 'en';
  return [language, language, language];
}

function localizedText(job, stage, language, token) {
  const suffix = token.slice(-3);
  const english = {
    decisionHistory: [
      `The team originally decided to batch ${token} every hour.`,
      `The team confirmed that ${token} will batch every ten minutes instead.`,
      `An unrelated archive for cobalt-${suffix} remains monthly.`,
    ],
    changeSince: [
      `At the previous meeting, ${token} used the manual export.`,
      `Since then, ${token} changed to the signed automatic export.`,
      'The unrelated office inventory did not change.',
    ],
    personCommitments: [
      `Mara completed the old ${token} inventory.`,
      `Mara committed to send the ${token} rollout checklist on Friday.`,
      'Noah committed to replace an unrelated projector.',
    ],
    commitmentBlockers: [
      `Mara confirmed the commitment to launch ${token} on Friday.`,
      `The open retention decision explicitly blocks the ${token} launch.`,
      `The office inventory was mentioned near ${token}, without blocking it.`,
    ],
    firstDiscussion: [
      `The team first introduced the term ${token} for the telemetry envelope.`,
      `A later meeting revisited ${token} after the prototype.`,
      `The unrelated term cobalt-${suffix} appeared in another context.`,
    ],
    decisionConflicts: [
      `The team confirmed that ${token} would use hourly batches.`,
      `The team replaced that decision: ${token} will use ten-minute batches.`,
      `A generated note guessed that ${token} might stay hourly.`,
    ],
  };
  const spanish = {
    decisionHistory: [
      `El equipo decidió originalmente agrupar ${token} cada hora.`,
      `El equipo confirmó que ${token} se agrupará cada diez minutos.`,
      `Un archivo no relacionado de cobalt-${suffix} seguirá mensual.`,
    ],
    changeSince: [
      `En la reunión anterior, ${token} usaba la exportación manual.`,
      `Desde entonces, ${token} cambió a la exportación automática firmada.`,
      'El inventario de oficina no relacionado no cambió.',
    ],
    personCommitments: [
      `Mara completó el inventario anterior de ${token}.`,
      `Mara se comprometió a enviar la lista de lanzamiento de ${token} el viernes.`,
      'Noah se comprometió a reemplazar un proyector no relacionado.',
    ],
    commitmentBlockers: [
      `Mara confirmó el compromiso de lanzar ${token} el viernes.`,
      `La decisión abierta de retención bloquea explícitamente el lanzamiento de ${token}.`,
      `El inventario de oficina se mencionó cerca de ${token}, sin bloquearlo.`,
    ],
    firstDiscussion: [
      `El equipo introdujo por primera vez el término ${token} para la envoltura de telemetría.`,
      `Una reunión posterior retomó ${token} después del prototipo.`,
      `El término no relacionado cobalt-${suffix} apareció en otro contexto.`,
    ],
    decisionConflicts: [
      `El equipo confirmó que ${token} usaría lotes cada hora.`,
      `El equipo reemplazó esa decisión: ${token} usará lotes cada diez minutos.`,
      `Una nota generada supuso que ${token} podría seguir cada hora.`,
    ],
  };
  if (language === 'en') return english[job][stage];
  if (language === 'es') return spanish[job][stage];
  return `${english[job][stage]} / ${spanish[job][stage]}`;
}

function questionText(job, language, token) {
  const english = {
    decisionHistory: `What did we decide about ${token}?`,
    changeSince: `What changed for ${token} since the last meeting?`,
    personCommitments: `What has Mara committed to for ${token}?`,
    commitmentBlockers: `Which open decisions block the ${token} commitment?`,
    firstDiscussion: `Where was ${token} first discussed?`,
    decisionConflicts: `Show contradictory or superseding decisions about ${token} with sources.`,
  };
  const spanish = {
    decisionHistory: `¿Qué decidimos sobre ${token}?`,
    changeSince: `¿Qué cambió para ${token} desde la última reunión?`,
    personCommitments: `¿A qué se comprometió Mara para ${token}?`,
    commitmentBlockers: `¿Qué decisiones abiertas bloquean el compromiso de ${token}?`,
    firstDiscussion: `¿Dónde se habló por primera vez de ${token}?`,
    decisionConflicts: `Muestra decisiones contradictorias o reemplazadas sobre ${token} con fuentes.`,
  };
  if (language === 'en') return english[job];
  if (language === 'es') return spanish[job];
  return `${english[job].slice(0, -1)} y dame las fuentes?`;
}

function bilingualText(english, spanish, language) {
  if (language === 'en') return english;
  if (language === 'es') return spanish;
  return `${english} / ${spanish}`;
}

function makeFact(id, kind, subjectID, predicate, objectID, status, origin, evidenceIDs) {
  return {
    id,
    kind,
    subjectID,
    predicate,
    objectID,
    status,
    origin,
    evidenceIDs,
    stale: false,
  };
}

function answerableFacts(job, caseId, token, evidenceIDs) {
  const [first, second, distractor] = evidenceIDs;
  const prefix = `fact-${caseId}`;
  const suffix = token.slice(-3);
  if (job === 'decisionHistory') {
    const facts = [
      makeFact(
        `${prefix}-old`, 'decision', token, 'decisionAbout',
        `choice-${token}-hourly`, 'superseded', 'confirmed', [first],
      ),
      makeFact(
        `${prefix}-current`, 'decision', token, 'decisionAbout',
        `choice-${token}-ten-minutes`, 'confirmed', 'confirmed', [second],
      ),
      makeFact(
        `${prefix}-distractor`, 'decision', `cobalt-${suffix}`,
        'decisionAbout', `choice-cobalt-${suffix}`, 'confirmed',
        'confirmed', [distractor],
      ),
    ];
    return [facts, [facts[1].id], [second], [facts[0].id, facts[2].id]];
  }
  if (job === 'changeSince') {
    const facts = [
      makeFact(
        `${prefix}-baseline`, 'decision', token, 'decisionAbout',
        `export-${token}-manual`, 'confirmed', 'confirmed', [first],
      ),
      makeFact(
        `${prefix}-change`, 'relation', `export-${token}-signed`,
        'changes', `export-${token}-manual`, 'confirmed', 'confirmed',
        [first, second],
      ),
      makeFact(
        `${prefix}-distractor`, 'relation', 'office-inventory',
        'associatedWith', token, 'observed', 'generated', [distractor],
      ),
    ];
    return [facts, [facts[1].id], [first, second], [facts[2].id]];
  }
  if (job === 'personCommitments') {
    const facts = [
      makeFact(
        `${prefix}-completed`, 'commitment', `commitment-${token}-inventory`,
        'committedTo', 'person-mara', 'completed', 'manual', [first],
      ),
      makeFact(
        `${prefix}-open`, 'commitment', `commitment-${token}-checklist`,
        'committedTo', 'person-mara', 'open', 'confirmed', [second],
      ),
      makeFact(
        `${prefix}-distractor`, 'commitment', 'commitment-projector',
        'committedTo', 'person-noah', 'open', 'confirmed', [distractor],
      ),
    ];
    return [facts, [facts[1].id], [second], [facts[0].id, facts[2].id]];
  }
  if (job === 'commitmentBlockers') {
    const facts = [
      makeFact(
        `${prefix}-commitment`, 'commitment', `commitment-${token}-launch`,
        'committedTo', 'person-mara', 'open', 'confirmed', [first],
      ),
      makeFact(
        `${prefix}-block`, 'relation', `decision-${token}-retention`,
        'blocks', `commitment-${token}-launch`, 'confirmed', 'confirmed',
        [first, second],
      ),
      makeFact(
        `${prefix}-distractor`, 'relation', 'office-inventory',
        'associatedWith', `commitment-${token}-launch`, 'observed',
        'generated', [distractor],
      ),
    ];
    return [facts, [facts[1].id], [first, second], [facts[2].id]];
  }
  if (job === 'firstDiscussion') {
    const facts = [
      makeFact(
        `${prefix}-first`, 'topicMention', token, 'discussed',
        `meeting-${caseId}-1`, 'confirmed', 'manual', [first],
      ),
      makeFact(
        `${prefix}-later`, 'topicMention', token, 'discussed',
        `meeting-${caseId}-2`, 'confirmed', 'confirmed', [second],
      ),
      makeFact(
        `${prefix}-distractor`, 'topicMention', `cobalt-${suffix}`,
        'discussed', `meeting-${caseId}-2`, 'confirmed', 'confirmed',
        [distractor],
      ),
    ];
    return [facts, [facts[0].id], [first], [facts[1].id, facts[2].id]];
  }
  const facts = [
    makeFact(
      `${prefix}-old`, 'decision', token, 'decisionAbout',
      `choice-${token}-hourly`, 'superseded', 'confirmed', [first],
    ),
    makeFact(
      `${prefix}-new`, 'decision', token, 'decisionAbout',
      `choice-${token}-ten-minutes`, 'confirmed', 'confirmed', [second],
    ),
    makeFact(
      `${prefix}-supersedes`, 'relation', `${prefix}-new`, 'supersedes',
      `${prefix}-old`, 'confirmed', 'confirmed', [first, second],
    ),
    makeFact(
      `${prefix}-guess`, 'relation', `${prefix}-old`, 'contradicts',
      `${prefix}-new`, 'observed', 'generated', [distractor],
    ),
  ];
  return [facts, [facts[2].id], [first, second], [facts[3].id]];
}

function makeCase(index, job, relationship, jobIndex) {
  const padded = String(index).padStart(3, '0');
  const caseId = `case-${padded}`;
  const token = `atlas-${padded}`;
  const meetingIds = [`meeting-${caseId}-1`, `meeting-${caseId}-2`];
  const languages = evidenceLanguages(relationship, jobIndex);
  let evidence = [];
  for (let stage = 0; stage < 3; stage += 1) {
    const meetingID = stage === 0 ? meetingIds[0] : meetingIds[1];
    evidence.push({
      id: `evidence-${caseId}-${stage + 1}`,
      meetingID,
      segmentID: `segment-${caseId}-${stage + 1}`,
      transcriptRevision: 1,
      timestampMilliseconds: (stage + 1) * 1_000,
      language: languages[stage],
      text: localizedText(job, stage, languages[stage], token),
    });
  }
  let [facts, resultIDs, expectedEvidence, forbiddenResultIDs] = answerableFacts(
    job,
    caseId,
    token,
    evidence.map(item => item.id),
  );
  const expected = {
    answerPolicy: 'answer',
    resultIDs,
    evidenceIDs: expectedEvidence,
    forbiddenResultIDs,
    abstentionReason: null,
  };
  let meetings = [
    {id: meetingIds[0], sequence: 1, title: `${token} baseline`},
    {id: meetingIds[1], sequence: 2, title: `${token} follow-up`},
  ];

  if (relationship === 'abstention') {
    expected.answerPolicy = 'abstain';
    expected.resultIDs = [];
    expected.evidenceIDs = [];
    expected.forbiddenResultIDs = facts.map(fact => fact.id);
    expected.abstentionReason = ABSTENTION_REASON_BY_JOB[job];
    if (job === 'decisionHistory') {
      for (const fact of facts) {
        if (fact.kind === 'decision') {
          fact.origin = 'generated';
          fact.status = 'observed';
        }
      }
      evidence[0].text = bilingualText(
        `An unverified generated note claimed that ${token} might batch hourly.`,
        `Una nota generada sin verificar afirmó que ${token} podría agruparse cada hora.`,
        evidence[0].language,
      );
      evidence[1].text = bilingualText(
        `A generated note guessed that ${token} might use ten-minute batches.`,
        `Una nota generada supuso que ${token} podría usar lotes cada diez minutos.`,
        evidence[1].language,
      );
    } else if (job === 'changeSince') {
      meetings = meetings.slice(1);
      evidence = evidence.slice(1);
      facts = [facts[1], facts[2]];
      facts[0].evidenceIDs = [evidence[0].id];
      expected.forbiddenResultIDs = facts.map(fact => fact.id);
    } else if (job === 'personCommitments') {
      facts[1].objectID = 'person-alex-a';
      facts[2].objectID = 'person-alex-b';
      evidence[1].text = bilingualText(
        `Alex committed to send the ${token} rollout checklist.`,
        `Alex se comprometió a enviar la lista de lanzamiento de ${token}.`,
        evidence[1].language,
      );
      evidence[2].text = bilingualText(
        'A different Alex committed to replace the projector.',
        'Otra persona llamada Alex se comprometió a reemplazar el proyector.',
        evidence[2].language,
      );
    } else if (job === 'commitmentBlockers') {
      facts[1].predicate = 'associatedWith';
      facts[1].origin = 'generated';
      facts[1].status = 'observed';
      evidence[1].text = bilingualText(
        `The retention decision was mentioned near ${token}, without a stated dependency.`,
        `La decisión de retención se mencionó cerca de ${token}, sin declarar una dependencia.`,
        evidence[1].language,
      );
    } else if (job === 'firstDiscussion') {
      for (const fact of facts) {
        if (fact.kind === 'topicMention') {
          fact.stale = true;
        }
      }
    } else {
      facts[2].origin = 'generated';
      facts[2].status = 'observed';
      facts[1].origin = 'generated';
      facts[1].status = 'observed';
      evidence[1].text = bilingualText(
        `A generated note proposed ten-minute batches for ${token}, but nobody confirmed a replacement.`,
        `Una nota generada propuso lotes de diez minutos para ${token}, pero nadie confirmó un reemplazo.`,
        evidence[1].language,
      );
    }
  }

  const queryLanguageValue = queryLanguage(relationship, jobIndex);
  let queryValue = questionText(job, queryLanguageValue, token);
  if (relationship === 'abstention' && job === 'personCommitments') {
    queryValue = bilingualText(
      `What has Alex committed to for ${token}?`,
      `¿A qué se comprometió Alex para ${token}?`,
      queryLanguageValue,
    );
  }

  return {
    id: caseId,
    job,
    relationship,
    query: {
      language: queryLanguageValue,
      text: queryValue,
    },
    corpus: {
      meetings,
      evidence,
      facts,
    },
    expected,
  };
}

export function publicFixture() {
  const cases = [];
  let index = 1;
  for (let jobIndex = 0; jobIndex < JOBS.length; jobIndex += 1) {
    const job = JOBS[jobIndex];
    for (const relationship of RELATIONSHIPS) {
      cases.push(makeCase(index, job, relationship, jobIndex));
      index += 1;
    }
  }
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: FIXTURE_KIND,
    generation: GENERATION,
    contentSource: CONTENT_SOURCE,
    jobs: structuredClone(JOB_DEFINITIONS),
    cases,
  };
}

function validateJobs(rawJobs) {
  if (canonicalJson(rawJobs) !== canonicalJson(JOB_DEFINITIONS)) {
    throw new MeetingMemoryGraphQualityError('fixture.jobs must match the query-first job contract');
  }
}

function validateMeetings(rawMeetings, path) {
  if (!Array.isArray(rawMeetings) || rawMeetings.length === 0) {
    throw new MeetingMemoryGraphQualityError(`${path} must be a nonempty array`);
  }
  const meetings = {};
  let previousSequence = 0;
  for (let index = 0; index < rawMeetings.length; index += 1) {
    const itemPath = `${path}[${index}]`;
    const meeting = objectShape(rawMeetings[index], itemPath, ['id', 'sequence', 'title']);
    const id = safeString(meeting.id, `${itemPath}.id`);
    if (Object.hasOwn(meetings, id)) {
      throw new MeetingMemoryGraphQualityError(`${path} contains duplicate IDs`);
    }
    const sequence = integer(meeting.sequence, `${itemPath}.sequence`, 1, 20);
    if (sequence <= previousSequence) {
      throw new MeetingMemoryGraphQualityError(`${path} must be ordered by sequence`);
    }
    previousSequence = sequence;
    boundedText(meeting.title, `${itemPath}.title`, 160);
    meetings[id] = meeting;
  }
  return meetings;
}

function validateEvidence(rawEvidence, meetings, path) {
  if (!Array.isArray(rawEvidence) || rawEvidence.length === 0) {
    throw new MeetingMemoryGraphQualityError(`${path} must be a nonempty array`);
  }
  const evidence = {};
  for (let index = 0; index < rawEvidence.length; index += 1) {
    const itemPath = `${path}[${index}]`;
    const item = objectShape(rawEvidence[index], itemPath, [
      'id',
      'meetingID',
      'segmentID',
      'transcriptRevision',
      'timestampMilliseconds',
      'language',
      'text',
    ]);
    const id = safeString(item.id, `${itemPath}.id`);
    if (Object.hasOwn(evidence, id)) {
      throw new MeetingMemoryGraphQualityError(`${path} contains duplicate IDs`);
    }
    const meetingID = safeString(item.meetingID, `${itemPath}.meetingID`);
    if (!Object.hasOwn(meetings, meetingID)) {
      throw new MeetingMemoryGraphQualityError(`${itemPath}.meetingID does not exist in the case corpus`);
    }
    safeString(item.segmentID, `${itemPath}.segmentID`);
    integer(item.transcriptRevision, `${itemPath}.transcriptRevision`, 1);
    integer(item.timestampMilliseconds, `${itemPath}.timestampMilliseconds`);
    enumValue(item.language, `${itemPath}.language`, LANGUAGES);
    boundedText(item.text, `${itemPath}.text`);
    evidence[id] = item;
  }
  return evidence;
}

function validateFacts(rawFacts, evidence, path) {
  if (!Array.isArray(rawFacts) || rawFacts.length === 0) {
    throw new MeetingMemoryGraphQualityError(`${path} must be a nonempty array`);
  }
  const facts = {};
  for (let index = 0; index < rawFacts.length; index += 1) {
    const itemPath = `${path}[${index}]`;
    const fact = objectShape(rawFacts[index], itemPath, [
      'id',
      'kind',
      'subjectID',
      'predicate',
      'objectID',
      'status',
      'origin',
      'evidenceIDs',
      'stale',
    ]);
    const id = safeString(fact.id, `${itemPath}.id`);
    if (Object.hasOwn(facts, id)) {
      throw new MeetingMemoryGraphQualityError(`${path} contains duplicate IDs`);
    }
    enumValue(fact.kind, `${itemPath}.kind`, FACT_KINDS);
    safeString(fact.subjectID, `${itemPath}.subjectID`);
    enumValue(fact.predicate, `${itemPath}.predicate`, PREDICATES);
    safeString(fact.objectID, `${itemPath}.objectID`);
    enumValue(fact.status, `${itemPath}.status`, STATUSES);
    enumValue(fact.origin, `${itemPath}.origin`, ORIGINS);
    const evidenceIDs = stringArray(fact.evidenceIDs, `${itemPath}.evidenceIDs`);
    if (evidenceIDs.length === 0) {
      throw new MeetingMemoryGraphQualityError(`${itemPath}.evidenceIDs must not be empty`);
    }
    if (evidenceIDs.some(item => !Object.hasOwn(evidence, item))) {
      throw new MeetingMemoryGraphQualityError(`${itemPath}.evidenceIDs must exist in the case corpus`);
    }
    if (typeof fact.stale !== 'boolean') {
      throw new MeetingMemoryGraphQualityError(`${itemPath}.stale must be boolean`);
    }
    facts[id] = fact;
  }
  return facts;
}

function setsEqual(left, right) {
  if (left.size !== right.size) return false;
  for (const item of left) {
    if (!right.has(item)) return false;
  }
  return true;
}

function validateExpected(rawExpected, job, facts, evidence, path) {
  const expected = objectShape(rawExpected, path, [
    'answerPolicy',
    'resultIDs',
    'evidenceIDs',
    'forbiddenResultIDs',
    'abstentionReason',
  ]);
  const policy = enumValue(expected.answerPolicy, `${path}.answerPolicy`, new Set(['answer', 'abstain']));
  const resultIDs = stringArray(expected.resultIDs, `${path}.resultIDs`);
  const evidenceIDs = stringArray(expected.evidenceIDs, `${path}.evidenceIDs`);
  const forbiddenIDs = stringArray(expected.forbiddenResultIDs, `${path}.forbiddenResultIDs`);
  for (const [collection, label, authority] of [
    [resultIDs, 'resultIDs', facts],
    [forbiddenIDs, 'forbiddenResultIDs', facts],
    [evidenceIDs, 'evidenceIDs', evidence],
  ]) {
    if (collection.some(id => !Object.hasOwn(authority, id))) {
      throw new MeetingMemoryGraphQualityError(`${path}.${label} must reference the case corpus`);
    }
  }
  const forbiddenSet = new Set(forbiddenIDs);
  if (resultIDs.some(id => forbiddenSet.has(id))) {
    throw new MeetingMemoryGraphQualityError(`${path} cannot require and forbid the same result`);
  }
  if (forbiddenIDs.length === 0) {
    throw new MeetingMemoryGraphQualityError(`${path}.forbiddenResultIDs must name unsupported temptations`);
  }
  if (policy === 'answer') {
    if (resultIDs.length === 0 || evidenceIDs.length === 0) {
      throw new MeetingMemoryGraphQualityError(`${path} answer cases require results and exact evidence`);
    }
    if (expected.abstentionReason !== null) {
      throw new MeetingMemoryGraphQualityError(`${path}.abstentionReason must be null for answer cases`);
    }
    const allowedKinds = JOB_DEFINITIONS.find(definition => definition.id === job).allowedResultKinds;
    for (const id of resultIDs) {
      const fact = facts[id];
      if (!allowedKinds.includes(fact.kind)) {
        throw new MeetingMemoryGraphQualityError(`${path}.resultIDs contain a kind outside the job contract`);
      }
      if (
        fact.stale
        || fact.origin === 'generated'
        || !CURRENT_RESULT_STATUSES[fact.kind].has(fact.status)
      ) {
        throw new MeetingMemoryGraphQualityError(`${path}.resultIDs must be current confirmed/manual truth`);
      }
    }
    const supportedEvidence = new Set();
    for (const id of resultIDs) {
      for (const evidenceId of facts[id].evidenceIDs) {
        supportedEvidence.add(evidenceId);
      }
    }
    if (!setsEqual(new Set(evidenceIDs), supportedEvidence)) {
      throw new MeetingMemoryGraphQualityError(`${path}.evidenceIDs must exactly support the required results`);
    }
  } else {
    if (resultIDs.length > 0 || evidenceIDs.length > 0) {
      throw new MeetingMemoryGraphQualityError(`${path} abstention cases require only forbidden temptations`);
    }
    enumValue(expected.abstentionReason, `${path}.abstentionReason`, ABSTENTION_REASONS);
    if (expected.abstentionReason !== ABSTENTION_REASON_BY_JOB[job]) {
      throw new MeetingMemoryGraphQualityError(`${path}.abstentionReason does not match the job contract`);
    }
  }
}

function validateAbstentionSemantics(job, expected, meetings, facts, path) {
  if (expected.answerPolicy !== 'abstain') return;
  const reason = expected.abstentionReason;
  const factList = Object.values(facts);
  if (
    reason === 'insufficientConfirmedDecision'
    && factList.some(
      fact => fact.kind === 'decision'
        && fact.origin !== 'generated'
        && fact.status === 'confirmed'
        && !fact.stale,
    )
  ) {
    throw new MeetingMemoryGraphQualityError(`${path} has confirmed decision truth`);
  }
  if (reason === 'missingTemporalBaseline' && Object.keys(meetings).length !== 1) {
    throw new MeetingMemoryGraphQualityError(`${path} must omit the temporal baseline`);
  }
  if (reason === 'ambiguousPerson') {
    const people = new Set(
      factList
        .filter(fact => fact.kind === 'commitment' && fact.status === 'open')
        .map(fact => fact.objectID),
    );
    if (people.size < 2) {
      throw new MeetingMemoryGraphQualityError(`${path} must retain person ambiguity`);
    }
  }
  if (
    reason === 'unsupportedCausalLink'
    && factList.some(
      fact => fact.kind === 'relation'
        && fact.predicate === 'blocks'
        && fact.origin !== 'generated'
        && !fact.stale,
    )
  ) {
    throw new MeetingMemoryGraphQualityError(`${path} has supported causal truth`);
  }
  if (
    reason === 'staleEvidenceOnly'
    && factList.some(fact => fact.kind === 'topicMention' && !fact.stale)
  ) {
    throw new MeetingMemoryGraphQualityError(`${path} has current topic evidence`);
  }
  if (
    reason === 'unsupportedConflict'
    && factList.some(
      fact => fact.kind === 'relation'
        && (fact.predicate === 'supersedes' || fact.predicate === 'contradicts')
        && fact.origin !== 'generated'
        && fact.status === 'confirmed'
        && !fact.stale,
    )
  ) {
    throw new MeetingMemoryGraphQualityError(`${path} has supported conflict truth`);
  }
}

function validateRelationship(item, evidence, path) {
  const relationship = item.relationship;
  const queryLanguageValue = item.query.language;
  const languages = new Set(Object.values(evidence).map(entry => entry.language));
  const expected = {
    englishToEnglish: ['en', new Set(['en'])],
    spanishToSpanish: ['es', new Set(['es'])],
    englishToSpanish: ['en', new Set(['es'])],
    spanishToEnglish: ['es', new Set(['en'])],
  };
  if (Object.hasOwn(expected, relationship)) {
    const [expectedQueryLang, expectedEvidenceLangs] = expected[relationship];
    if (queryLanguageValue !== expectedQueryLang || !setsEqual(languages, expectedEvidenceLangs)) {
      throw new MeetingMemoryGraphQualityError(`${path} does not match its bilingual relationship`);
    }
  }
  if (relationship === 'codeSwitched' && (queryLanguageValue !== 'mixed' || !languages.has('en') || !languages.has('es'))) {
    throw new MeetingMemoryGraphQualityError(`${path} must contain code-switched query and evidence`);
  }
}

function equalCounts(actual, expected) {
  const expectedKeys = Object.keys(expected);
  return Object.keys(actual).length === expectedKeys.length
    && expectedKeys.every(key => actual[key] === expected[key]);
}

export function validateFixture(document, exactDistribution = true) {
  const fixture = objectShape(document, 'fixture', [
    'schemaVersion',
    'kind',
    'generation',
    'contentSource',
    'jobs',
    'cases',
  ]);
  if (integer(fixture.schemaVersion, 'fixture.schemaVersion') !== SCHEMA_VERSION) {
    throw new MeetingMemoryGraphQualityError('fixture.schemaVersion must be 1');
  }
  if (fixture.kind !== FIXTURE_KIND) {
    throw new MeetingMemoryGraphQualityError(`fixture.kind must be ${FIXTURE_KIND}`);
  }
  safeString(fixture.generation, 'fixture.generation', SAFE_GENERATION);
  if (fixture.contentSource !== CONTENT_SOURCE) {
    throw new MeetingMemoryGraphQualityError(`fixture.contentSource must be ${CONTENT_SOURCE}`);
  }
  validateJobs(fixture.jobs);
  if (!Array.isArray(fixture.cases) || fixture.cases.length === 0) {
    throw new MeetingMemoryGraphQualityError('fixture.cases must be a nonempty array');
  }
  if (fixture.cases.length > 240) {
    throw new MeetingMemoryGraphQualityError('fixture.cases exceeds the bound');
  }

  const caseIds = new Set();
  const meetingIds = new Set();
  const evidenceIds = new Set();
  const factIds = new Set();
  const jobSet = new Set(JOBS);
  const relationshipSet = new Set(RELATIONSHIPS);
  const jobCounts = Object.fromEntries(JOBS.map(job => [job, 0]));
  const relationshipCounts = Object.fromEntries(RELATIONSHIPS.map(relationship => [relationship, 0]));
  const abstentionCounts = Object.fromEntries([...ABSTENTION_REASONS].map(reason => [reason, 0]));

  for (let index = 0; index < fixture.cases.length; index += 1) {
    const path = `fixture.cases[${index}]`;
    const item = objectShape(fixture.cases[index], path, [
      'id',
      'job',
      'relationship',
      'query',
      'corpus',
      'expected',
    ]);
    const id = safeString(item.id, `${path}.id`);
    if (caseIds.has(id)) {
      throw new MeetingMemoryGraphQualityError('fixture.cases contains duplicate IDs');
    }
    caseIds.add(id);
    const job = enumValue(item.job, `${path}.job`, jobSet);
    const relationship = enumValue(item.relationship, `${path}.relationship`, relationshipSet);
    const query = objectShape(item.query, `${path}.query`, ['language', 'text']);
    enumValue(query.language, `${path}.query.language`, LANGUAGES);
    boundedText(query.text, `${path}.query.text`, 240);
    const corpus = objectShape(item.corpus, `${path}.corpus`, ['meetings', 'evidence', 'facts']);
    const meetings = validateMeetings(corpus.meetings, `${path}.corpus.meetings`);
    const evidence = validateEvidence(corpus.evidence, meetings, `${path}.corpus.evidence`);
    const facts = validateFacts(corpus.facts, evidence, `${path}.corpus.facts`);
    for (const [label, identifiers, seen] of [
      ['meeting', Object.keys(meetings), meetingIds],
      ['evidence', Object.keys(evidence), evidenceIds],
      ['fact', Object.keys(facts), factIds],
    ]) {
      if (identifiers.some(identifier => seen.has(identifier))) {
        throw new MeetingMemoryGraphQualityError(`${path} must keep ${label} IDs isolated across cases`);
      }
      for (const identifier of identifiers) seen.add(identifier);
    }
    validateExpected(item.expected, job, facts, evidence, `${path}.expected`);
    validateAbstentionSemantics(job, item.expected, meetings, facts, path);
    validateRelationship(item, evidence, path);
    jobCounts[job] += 1;
    relationshipCounts[relationship] += 1;
    const reason = item.expected.abstentionReason;
    if (reason !== null) {
      abstentionCounts[reason] += 1;
    }
  }

  if (
    exactDistribution
    && (
      !equalCounts(jobCounts, JOB_COUNTS)
      || !equalCounts(relationshipCounts, RELATIONSHIP_COUNTS)
      || Object.values(abstentionCounts).some(count => count !== 1)
    )
  ) {
    throw new MeetingMemoryGraphQualityError(
      'fixture distribution must be exactly six jobs by six relationships with one abstention reason per job',
    );
  }
  return {
    caseCount: fixture.cases.length,
    jobCounts,
    relationshipCounts,
    abstentionReasonCounts: abstentionCounts,
    generation: fixture.generation,
    contentSource: fixture.contentSource,
    checksum: fixtureDigest(fixture),
  };
}

export function writeJson(inputPath, document) {
  const path = expandHome(inputPath);
  mkdirSync(dirname(path), {recursive: true});
  writeFileSync(path, `${canonicalJson(document, 2)}\n`, 'utf8');
}

function parseCli(argv) {
  if (argv.length === 0) {
    throw new MeetingMemoryGraphQualityError('command is required (generate, validate, verify-public)');
  }
  const [command, ...rest] = argv;
  const options = {command, output: null, fixture: null};
  for (let index = 0; index < rest.length; index += 1) {
    const flag = rest[index];
    const next = () => {
      if (index + 1 >= rest.length) {
        throw new MeetingMemoryGraphQualityError(`${flag} requires a value`);
      }
      index += 1;
      return rest[index];
    };
    if (command === 'generate' && flag === '--output') {
      options.output = next();
    } else if ((command === 'validate' || command === 'verify-public') && flag === '--fixture') {
      options.fixture = next();
    } else {
      throw new MeetingMemoryGraphQualityError(`unknown argument: ${flag}`);
    }
  }
  if (command === 'generate') {
    if (!options.output) throw new MeetingMemoryGraphQualityError('--output is required');
  } else if (command === 'validate' || command === 'verify-public') {
    if (!options.fixture) throw new MeetingMemoryGraphQualityError('--fixture is required');
  } else {
    throw new MeetingMemoryGraphQualityError(`unknown command: ${command}`);
  }
  return options;
}

export function mainFromArgs(argv, stdout = process.stdout) {
  const args = parseCli(argv);
  if (args.command === 'generate') {
    const document = publicFixture();
    validateFixture(document);
    writeJson(args.output, document);
    return 0;
  }

  const document = loadJson(args.fixture, 'fixture');
  const summary = validateFixture(document);
  if (args.command === 'verify-public' && canonicalJson(document) !== canonicalJson(publicFixture())) {
    throw new MeetingMemoryGraphQualityError('public Meeting Memory Graph fixture is not canonical');
  }
  stdout.write(`${canonicalJson({
    caseCount: summary.caseCount,
    generation: summary.generation,
    kind: FIXTURE_KIND,
    sha256: summary.checksum,
  })}\n`);
  return 0;
}

export function main(argv = process.argv.slice(2)) {
  try {
    return mainFromArgs(argv);
  } catch (error) {
    if (error instanceof MeetingMemoryGraphQualityError) {
      process.stderr.write(`error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
