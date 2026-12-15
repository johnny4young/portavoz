import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {mkdtempSync, readdirSync, readFileSync, rmSync, statSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, relative, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const GENERATOR = join(ROOT, 'scripts', 'generate-live-question-training.mjs');
const CORPUS = join(ROOT, 'Fixtures', 'LiveQuestionDetector', 'training-public-synthetic-v1.json');
const HOLDOUT = join(ROOT, 'Fixtures', 'LiveAssistValidation', 'public-bilingual-v1.json');
const COMPILED_MODEL = join(
  ROOT,
  'Sources',
  'IntelligenceKit',
  'Resources',
  'PortavozLiveQuestionClassifier.mlmodelc',
);

function walkFiles(dir) {
  const out = [];
  for (const entry of readdirSync(dir)) {
    const full = join(dir, entry);
    if (statSync(full).isDirectory()) {
      out.push(...walkFiles(full));
    } else {
      out.push(full);
    }
  }
  return out.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
}

test('generator reproduces the frozen corpus byte for byte', () => {
  const dir = mkdtempSync(join(tmpdir(), 'live-question-training-'));
  try {
    const output = join(dir, 'training.json');
    const result = spawnSync(process.execPath, [GENERATOR, output], {
      cwd: ROOT,
      encoding: 'utf8',
    });
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(readFileSync(output), readFileSync(CORPUS));
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('corpus is bilingual, balanced, and disjoint from holdout', () => {
  const corpus = JSON.parse(readFileSync(CORPUS, 'utf8'));
  assert.equal(corpus.schemaVersion, 1);
  assert.equal(corpus.contentSource, 'public-synthetic-only');
  assert.equal(corpus.license, 'CC0-1.0');
  assert.deepEqual(
    Object.fromEntries(Object.entries(corpus.labels).map(([k, v]) => [k, v.length])),
    {abstain: 44, nonQuestion: 260, question: 256},
  );
  const examples = Object.values(corpus.labels).flat();
  assert.equal(examples.length, new Set(examples).size);
  assert.ok(examples.some(item => item.includes('¿')));
  assert.ok(examples.some(item => ` ${item.toLowerCase()} `.includes(' the ')));

  const validation = JSON.parse(readFileSync(HOLDOUT, 'utf8'));
  const heldOut = new Set(
    validation.questionSessions.flatMap(session => session.events.map(event => event.text)),
  );
  for (const example of examples) {
    assert.equal(heldOut.has(example), false, `overlap: ${example}`);
  }
});

test('checked-in compiled model tree is pinned', () => {
  const files = walkFiles(COMPILED_MODEL);
  const rels = files.map(file => relative(COMPILED_MODEL, file).replaceAll('\\', '/'));
  assert.deepEqual(rels, ['analytics/coremldata.bin', 'coremldata.bin', 'metadata.json']);

  const digest = createHash('sha256');
  for (const file of files) {
    const rel = Buffer.from(relative(COMPILED_MODEL, file).replaceAll('\\', '/'), 'utf8');
    const content = readFileSync(file);
    const relLen = Buffer.alloc(4);
    relLen.writeUInt32BE(rel.length, 0);
    const contentLen = Buffer.alloc(8);
    contentLen.writeBigUInt64BE(BigInt(content.length), 0);
    digest.update(relLen);
    digest.update(rel);
    digest.update(contentLen);
    digest.update(content);
  }
  assert.equal(
    digest.digest('hex'),
    '24d803830a4993bafabc0545880552572a1bafff108e695ffc968418dbd7d34d',
  );
});
