import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdirSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {
  ROOT,
  documentationProse,
  findDocumentationProseFailures,
  findSourceProseFailures,
  main,
} from './check_english_source.mjs';

function withRepo(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'english-source-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('current repository passes English public source and docs checks', () => {
  assert.deepEqual(findSourceProseFailures(ROOT), []);
  assert.deepEqual(findDocumentationProseFailures(ROOT), []);
});

test('flags Spanish prose in public sources and README while allowing quoted doc literals', () => withRepo(dir => {
  mkdirSync(join(dir, 'Sources/App'), {recursive: true});
  mkdirSync(join(dir, 'docs/specs'), {recursive: true});
  mkdirSync(join(dir, 'docs/plans'), {recursive: true});
  writeFileSync(join(dir, 'README.md'), 'Public English README\n');
  writeFileSync(join(dir, 'Sources/App/Good.swift'), '// English comment\nlet x = 1\n');
  writeFileSync(join(dir, 'docs/specs/01.md'), 'The button displays "Grabar reunión" and `Ajustes`.\n```swift\n// grabación\n```\n');
  writeFileSync(join(dir, 'docs/plans/local.md'), 'Nota en español ignorada en plans.\n');
  writeFileSync(join(dir, 'docs/ROADMAP.md'), 'Fase pendiente para la versión actual.\n');

  assert.deepEqual(findSourceProseFailures(dir), []);
  assert.deepEqual(findDocumentationProseFailures(dir), []);

  writeFileSync(join(dir, 'README.md'), 'Descripción en español\n');
  writeFileSync(join(dir, 'Sources/App/Bad.swift'), '// Error en la grabación del audio\n');
  writeFileSync(join(dir, 'docs/specs/01.md'), 'El estado actual de la interfaz sigue pendiente.\n');

  const srcFailures = findSourceProseFailures(dir);
  assert.equal(srcFailures.length, 2);
  assert.ok(srcFailures[0].startsWith('README.md:1:'));
  assert.ok(srcFailures[1].startsWith('Sources/App/Bad.swift:1:'));

  const docFailures = findDocumentationProseFailures(dir);
  assert.equal(docFailures.length, 1);
  assert.ok(docFailures[0].startsWith('docs/specs/01.md:1:'));

  let err = '';
  const code = main([], {root: dir, stderr: {write(chunk) { err += chunk; }}});
  assert.equal(code, 1);
  assert.match(err, /Spanish prose outside approved/);
  assert.match(err, /Spanish explanatory prose under docs/);
}));

test('documentationProse strips inline code, quotes, and markdown link targets', () => {
  assert.equal(
    documentationProse('Label "Ajustes" and `reunión` see [link](https://example.invalid/versión).'),
    'Label  and  see [link.',
  );
});
