#!/usr/bin/env node
// Generate and verify Portavoz's public retrieval-chunk resource fixture.

import {createHash} from 'node:crypto';
import {closeSync, constants, mkdirSync, openSync, readSync, realpathSync, statSync, writeSync} from 'node:fs';
import {homedir} from 'node:os';
import {dirname, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {isDeepStrictEqual} from 'node:util';
import {DuplicateJsonKeyError, canonicalJson, parseStrictJson} from './strict_json.mjs';

export const SCHEMA_VERSION = 1;
export const FIXTURE_KIND = 'retrieval-chunk-resource-fixture';
export const PUBLIC_GENERATION = 'public-bilingual-homogeneous-v1';
export const PUBLIC_SOURCE = 'public-synthetic-only';
export const MEETING_COUNT = 60;
export const SEGMENTS_PER_MEETING = 8;
export const TURNS_PER_MEETING = 4;
export const SEGMENTS_PER_TURN = 2;
export const ENGLISH_TURN_COUNT = 120;
export const SPANISH_TURN_COUNT = 120;
export const SAFE_ID = /^[a-z0-9][a-z0-9._-]{0,79}$/;
export const MAXIMUM_BYTES = 8 * 1024 * 1024;

export class RetrievalChunkResourceFixtureError extends Error {}

function expandHome(filePath) {
  const raw = String(filePath);
  if (raw === '~') return homedir();
  if (raw.startsWith('~/')) return join(homedir(), raw.slice(2));
  return raw;
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

export function loadJsonSnapshot(filePath, label = 'retrieval chunk resource fixture') {
  const resolved = expandHome(filePath);
  let fd;
  let data;
  try {
    const stat = statSync(resolved);
    if (!stat.isFile()) {
      throw new RetrievalChunkResourceFixtureError(`${label} not found: ${resolved}`);
    }
    fd = openSync(resolved, 'r');
    const buffer = Buffer.allocUnsafe(MAXIMUM_BYTES + 1);
    let offset = 0;
    while (offset < buffer.length) {
      const read = readSync(fd, buffer, offset, buffer.length - offset, null);
      if (read === 0) break;
      offset += read;
    }
    data = buffer.subarray(0, offset);
  } catch (error) {
    if (error instanceof RetrievalChunkResourceFixtureError) throw error;
    if (error && error.code === 'ENOENT') {
      throw new RetrievalChunkResourceFixtureError(`${label} not found: ${resolved}`);
    }
    throw new RetrievalChunkResourceFixtureError(`${label} could not be read: ${resolved}`);
  } finally {
    if (fd !== undefined) {
      closeSync(fd);
    }
  }

  if (data.length > MAXIMUM_BYTES) {
    throw new RetrievalChunkResourceFixtureError(`${label} exceeds 8 MiB`);
  }

  try {
    const text = new TextDecoder('utf-8', {fatal: true}).decode(data);
    const document = parseStrictJson(text, {integersOnly: true});
    return [document, data];
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new RetrievalChunkResourceFixtureError(`duplicate key: ${error.key}`);
    }
    throw new RetrievalChunkResourceFixtureError(`${label} is not valid UTF-8 JSON`);
  }
}

export function loadJson(filePath, label = 'retrieval chunk resource fixture') {
  return loadJsonSnapshot(filePath, label)[0];
}

function requireShape(value, keys, label) {
  if (!isPlainObject(value)) {
    throw new RetrievalChunkResourceFixtureError(`${label} has an invalid shape`);
  }
  const actual = Object.keys(value);
  if (actual.length !== keys.length || keys.some(k => !Object.prototype.hasOwnProperty.call(value, k))) {
    throw new RetrievalChunkResourceFixtureError(`${label} has an invalid shape`);
  }
  return value;
}

function requireSafeId(value, label) {
  if (typeof value !== 'string' || !SAFE_ID.test(value)) {
    throw new RetrievalChunkResourceFixtureError(`${label} is not a safe identifier`);
  }
  return value;
}

function requireText(value, label, maximum) {
  if (typeof value !== 'string' || !value.trim() || value.length > maximum || value.includes('\x00')) {
    throw new RetrievalChunkResourceFixtureError(
      `${label} must contain 1 to ${maximum} safe characters`,
    );
  }
  return value;
}

function requireInteger(value, label, minimum = 0) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < minimum) {
    throw new RetrievalChunkResourceFixtureError(`${label} must be an integer >= ${minimum}`);
  }
  return value;
}

export function publicFixture() {
  const owners = ['Avery', 'Blake', 'Carmen', 'Diego'];
  const segments = [];
  for (let meetingIndex = 1; meetingIndex <= MEETING_COUNT; meetingIndex += 1) {
    const paddedMeeting = String(meetingIndex).padStart(3, '0');
    const meetingId = `resource-meeting-${paddedMeeting}`;
    const marker = `resource-${paddedMeeting}`;
    const texts = [
      [
        `Avery reviewed the public synthetic plan for ${marker}.`,
        `Avery confirmed the public schedule for ${marker}.`,
      ],
      [
        `Blake documented the public synthetic risks for ${marker}.`,
        `Blake confirmed the public mitigation for ${marker}.`,
      ],
      [
        `Carmen revisó el plan público sintético para ${marker}.`,
        `Carmen confirmó el calendario público para ${marker}.`,
      ],
      [
        `Diego documentó los riesgos públicos sintéticos de ${marker}.`,
        `Diego confirmó la mitigación pública de ${marker}.`,
      ],
    ];
    for (let turnIndex = 0; turnIndex < owners.length; turnIndex += 1) {
      const owner = owners[turnIndex];
      const language = turnIndex < 2 ? 'en' : 'es';
      for (let sourceIndex = 0; sourceIndex < SEGMENTS_PER_TURN; sourceIndex += 1) {
        const ordinal = turnIndex * SEGMENTS_PER_TURN + sourceIndex + 1;
        segments.push({
          id: `resource-segment-${paddedMeeting}-${String(ordinal).padStart(2, '0')}`,
          meetingID: meetingId,
          meetingTitle: `Public retrieval resource meeting ${paddedMeeting}`,
          timestampMilliseconds: ordinal * 1_000,
          transcriptRevision: 1,
          language,
          owner,
          text: texts[turnIndex][sourceIndex],
        });
      }
    }
  }
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: FIXTURE_KIND,
    generation: PUBLIC_GENERATION,
    contentSource: PUBLIC_SOURCE,
    segments,
  };
}

export function validateFixture(document) {
  const fixture = requireShape(
    document,
    ['schemaVersion', 'kind', 'generation', 'contentSource', 'segments'],
    'fixture',
  );
  if (fixture.schemaVersion !== SCHEMA_VERSION) {
    throw new RetrievalChunkResourceFixtureError('fixture schema is unsupported');
  }
  if (fixture.kind !== FIXTURE_KIND) {
    throw new RetrievalChunkResourceFixtureError('fixture kind is unsupported');
  }
  if (fixture.generation !== PUBLIC_GENERATION) {
    throw new RetrievalChunkResourceFixtureError('fixture generation is unsupported');
  }
  if (fixture.contentSource !== PUBLIC_SOURCE) {
    throw new RetrievalChunkResourceFixtureError('fixture source must be public synthetic');
  }
  const rawSegments = fixture.segments;
  if (!Array.isArray(rawSegments) || rawSegments.length !== MEETING_COUNT * SEGMENTS_PER_MEETING) {
    throw new RetrievalChunkResourceFixtureError('fixture segment coverage changed');
  }

  const segmentsByMeeting = new Map();
  const identities = new Set();
  const segmentKeys = [
    'id',
    'meetingID',
    'meetingTitle',
    'timestampMilliseconds',
    'transcriptRevision',
    'language',
    'owner',
    'text',
  ];
  for (let index = 0; index < rawSegments.length; index += 1) {
    const label = `fixture.segments[${index}]`;
    const segment = requireShape(rawSegments[index], segmentKeys, label);
    const identifier = requireSafeId(segment.id, `${label}.id`);
    if (identities.has(identifier)) {
      throw new RetrievalChunkResourceFixtureError(
        `fixture repeats segment identity: ${identifier}`,
      );
    }
    identities.add(identifier);
    const meetingId = requireSafeId(segment.meetingID, `${label}.meetingID`);
    requireText(segment.meetingTitle, `${label}.meetingTitle`, 200);
    requireInteger(segment.timestampMilliseconds, `${label}.timestampMilliseconds`);
    requireInteger(segment.transcriptRevision, `${label}.transcriptRevision`, 1);
    if (segment.language !== 'en' && segment.language !== 'es') {
      throw new RetrievalChunkResourceFixtureError(`${label}.language must be en or es`);
    }
    requireText(segment.owner, `${label}.owner`, 120);
    requireText(segment.text, `${label}.text`, 2_000);
    if (!segmentsByMeeting.has(meetingId)) segmentsByMeeting.set(meetingId, []);
    segmentsByMeeting.get(meetingId).push(segment);
  }

  if (segmentsByMeeting.size !== MEETING_COUNT) {
    throw new RetrievalChunkResourceFixtureError('fixture meeting coverage changed');
  }

  const languageTurnCounts = {en: 0, es: 0};
  for (const meetingId of [...segmentsByMeeting.keys()].sort()) {
    const meeting = segmentsByMeeting.get(meetingId);
    if (meeting.length !== SEGMENTS_PER_MEETING) {
      throw new RetrievalChunkResourceFixtureError(
        `${meetingId} must contain ${SEGMENTS_PER_MEETING} segments`,
      );
    }
    const ordered = [...meeting].sort(
      (a, b) =>
        a.timestampMilliseconds - b.timestampMilliseconds ||
        (a.id < b.id ? -1 : a.id > b.id ? 1 : 0),
    );
    if (!isDeepStrictEqual(meeting, ordered)) {
      throw new RetrievalChunkResourceFixtureError(
        `${meetingId} segments are not in canonical order`,
      );
    }
    if (new Set(meeting.map(item => item.meetingTitle)).size !== 1) {
      throw new RetrievalChunkResourceFixtureError(`${meetingId} has inconsistent titles`);
    }
    if (new Set(meeting.map(item => item.transcriptRevision)).size !== 1) {
      throw new RetrievalChunkResourceFixtureError(
        `${meetingId} has inconsistent transcript revisions`,
      );
    }
    for (let i = 0; i + 1 < meeting.length; i += 1) {
      if (meeting[i].timestampMilliseconds >= meeting[i + 1].timestampMilliseconds) {
        throw new RetrievalChunkResourceFixtureError(
          `${meetingId} timestamps must increase strictly`,
        );
      }
    }

    const turns = [];
    for (const segment of meeting) {
      const last = turns.at(-1);
      if (last && last[0] === segment.owner) {
        if (last[1] !== segment.language) {
          throw new RetrievalChunkResourceFixtureError(
            `${meetingId} contains a mixed-language complete turn`,
          );
        }
        last[2].push(segment);
      } else {
        turns.push([segment.owner, segment.language, [segment]]);
      }
    }
    if (turns.length !== TURNS_PER_MEETING) {
      throw new RetrievalChunkResourceFixtureError(
        `${meetingId} must contain ${TURNS_PER_MEETING} complete turns`,
      );
    }
    if (new Set(turns.map(t => t[0])).size !== TURNS_PER_MEETING) {
      throw new RetrievalChunkResourceFixtureError(
        `${meetingId} must preserve four distinct actors`,
      );
    }
    for (const [, language, sources] of turns) {
      if (sources.length !== SEGMENTS_PER_TURN) {
        throw new RetrievalChunkResourceFixtureError(
          `${meetingId} turns must contain ${SEGMENTS_PER_TURN} segments`,
        );
      }
      languageTurnCounts[language] += 1;
    }
  }

  if (
    languageTurnCounts.en !== ENGLISH_TURN_COUNT ||
    languageTurnCounts.es !== SPANISH_TURN_COUNT
  ) {
    throw new RetrievalChunkResourceFixtureError(
      'fixture must contain 120 homogeneous English and 120 homogeneous Spanish turns',
    );
  }
  return {
    meetingCount: segmentsByMeeting.size,
    sourceSegmentCount: rawSegments.length,
    homogeneousEnglishTurnCount: languageTurnCounts.en,
    homogeneousSpanishTurnCount: languageTurnCounts.es,
  };
}

export function writePublicFixture(filePath) {
  const resolved = expandHome(filePath);
  let fd;
  try {
    mkdirSync(dirname(resolved), {recursive: true});
    fd = openSync(resolved, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o644);
    writeSync(fd, `${canonicalJson(publicFixture(), 2)}\n`, null, 'utf8');
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      throw new RetrievalChunkResourceFixtureError(`public fixture already exists: ${resolved}`);
    }
    throw new RetrievalChunkResourceFixtureError(`public fixture could not be written: ${resolved}`);
  } finally {
    if (fd !== undefined) {
      closeSync(fd);
    }
  }
}

export function verifyPublicFixture(filePath) {
  const [actual, data] = loadJsonSnapshot(filePath);
  validateFixture(actual);
  if (!isDeepStrictEqual(actual, publicFixture())) {
    throw new RetrievalChunkResourceFixtureError(
      'public retrieval chunk resource fixture is not canonical',
    );
  }
  return createHash('sha256').update(data).digest('hex');
}

function parseArgs(argv) {
  const command = argv[0];
  if (command === 'generate-public') {
    let output = null;
    for (let i = 1; i < argv.length; i += 1) {
      if (argv[i] === '--output' && i + 1 < argv.length) {
        output = argv[++i];
      } else if (argv[i].startsWith('--output=')) {
        output = argv[i].slice('--output='.length);
      } else {
        throw new RetrievalChunkResourceFixtureError(`unexpected argument: ${argv[i]}`);
      }
    }
    if (!output) throw new RetrievalChunkResourceFixtureError('missing --output');
    return {command, output};
  }
  if (command === 'verify-public') {
    let fixture = null;
    let printSha256 = false;
    for (let i = 1; i < argv.length; i += 1) {
      if (argv[i] === '--fixture' && i + 1 < argv.length) {
        fixture = argv[++i];
      } else if (argv[i].startsWith('--fixture=')) {
        fixture = argv[i].slice('--fixture='.length);
      } else if (argv[i] === '--print-sha256') {
        printSha256 = true;
      } else {
        throw new RetrievalChunkResourceFixtureError(`unexpected argument: ${argv[i]}`);
      }
    }
    if (!fixture) throw new RetrievalChunkResourceFixtureError('missing --fixture');
    return {command, fixture, printSha256};
  }
  throw new RetrievalChunkResourceFixtureError(
    'usage: retrieval_chunk_resource_fixture.mjs <generate-public|verify-public> ...',
  );
}

export function mainFromArgs(argv, {writeOut = text => process.stdout.write(`${text}\n`)} = {}) {
  const options = parseArgs(argv);
  if (options.command === 'generate-public') {
    writePublicFixture(options.output);
    return 0;
  }
  const digest = verifyPublicFixture(options.fixture);
  if (options.printSha256) {
    writeOut(digest);
  }
  return 0;
}

export function main(argv = process.argv.slice(2)) {
  try {
    return mainFromArgs(argv);
  } catch (error) {
    process.stderr.write(
      `retrieval-chunk-resource-fixture error: ${error instanceof Error ? error.message : String(error)}\n`,
    );
    return 64;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
