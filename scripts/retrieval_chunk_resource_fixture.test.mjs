import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  MAXIMUM_BYTES,
  RetrievalChunkResourceFixtureError,
  loadJson,
  mainFromArgs,
  publicFixture,
  validateFixture,
  verifyPublicFixture,
  writePublicFixture,
} from './retrieval_chunk_resource_fixture.mjs';
import {parseStrictJson, sortedJson} from './strict_json.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const FIXTURE = join(
  ROOT,
  'Fixtures',
  'RetrievalChunkResource',
  'public-bilingual-homogeneous-v1.json',
);

test('tracked fixture is canonical and bilingually homogeneous', () => {
  const document = loadJson(FIXTURE);
  const coverage = validateFixture(document);
  const digest = verifyPublicFixture(FIXTURE);

  assert.deepEqual(document, publicFixture());
  assert.deepEqual(coverage, {
    meetingCount: 60,
    sourceSegmentCount: 480,
    homogeneousEnglishTurnCount: 120,
    homogeneousSpanishTurnCount: 120,
  });
  assert.equal(digest, createHash('sha256').update(readFileSync(FIXTURE)).digest('hex'));
});

test('verifier CLI prints digest of the validated snapshot', () => {
  const printed = [];
  const status = mainFromArgs(['verify-public', '--fixture', FIXTURE, '--print-sha256'], {
    writeOut: text => printed.push(text),
  });
  assert.equal(status, 0);
  assert.deepEqual(printed, [
    createHash('sha256').update(readFileSync(FIXTURE)).digest('hex'),
  ]);
});

test('rejects mixed-language complete turn and unexpected fields', () => {
  const mixed = structuredClone(publicFixture());
  mixed.segments[1].language = 'es';
  assert.throws(
    () => validateFixture(mixed),
    error =>
      error instanceof RetrievalChunkResourceFixtureError &&
      /mixed-language complete turn/.test(error.message),
  );

  const unexpected = structuredClone(publicFixture());
  unexpected.queries = [];
  assert.throws(
    () => validateFixture(unexpected),
    error =>
      error instanceof RetrievalChunkResourceFixtureError && /invalid shape/.test(error.message),
  );
});

test('loader rejects duplicate keys', () => {
  const dir = mkdtempSync(join(tmpdir(), 'retrieval-chunk-dup-'));
  try {
    const file = join(dir, 'duplicate.json');
    writeFileSync(file, '{"schemaVersion":1,"schemaVersion":1}\n', 'utf8');
    assert.throws(
      () => loadJson(file),
      error =>
        error instanceof RetrievalChunkResourceFixtureError &&
        /duplicate key: schemaVersion/.test(error.message),
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('loader reads at most one byte past the size limit', () => {
  const dir = mkdtempSync(join(tmpdir(), 'retrieval-chunk-big-'));
  try {
    const file = join(dir, 'oversized.json');
    writeFileSync(file, Buffer.alloc(MAXIMUM_BYTES + 1, 0x20));
    assert.throws(
      () => loadJson(file),
      error =>
        error instanceof RetrievalChunkResourceFixtureError &&
        /exceeds 8 MiB/.test(error.message),
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('public generation is non-overwriting', () => {
  const dir = mkdtempSync(join(tmpdir(), 'retrieval-chunk-gen-'));
  try {
    const file = join(dir, 'fixture.json');
    writePublicFixture(file);
    const original = readFileSync(file);
    assert.throws(
      () => writePublicFixture(file),
      error =>
        error instanceof RetrievalChunkResourceFixtureError &&
        /already exists/.test(error.message),
    );
    assert.deepEqual(readFileSync(file), original);
    assert.deepEqual(JSON.parse(original.toString('utf8')), publicFixture());
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('canonical JSON keeps a __proto__ key as data', () => {
  const canonical = JSON.stringify(sortedJson(parseStrictJson('{"b":1,"__proto__":{"a":2}}')));
  assert.equal(canonical, '{"__proto__":{"a":2},"b":1}');
});
