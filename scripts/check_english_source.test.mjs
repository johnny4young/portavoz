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
  missingInputs,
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
  for (const name of ['README.md', 'CLAUDE.md', 'Makefile', 'Package.swift', 'project.yml', '.swiftlint.yml']) {
    writeFileSync(join(dir, name), 'Public English\n');
  }
  for (const name of ['scripts/tool.mjs', '.github/workflows/ci.yml', 'packaging/cask.rb']) {
    mkdirSync(join(dir, name, '..'), {recursive: true});
    writeFileSync(join(dir, name), '// English\n');
  }
  writeFileSync(join(dir, 'Sources/App/Good.swift'), '// English comment\nlet x = 1\n');
  writeFileSync(join(dir, 'docs/specs/01.md'), 'The button displays "Grabar reunión" and `Ajustes`.\n```swift\n// grabación\n```\n');
  writeFileSync(join(dir, 'docs/plans/local.md'), 'Nota en español ignorada en plans.\n');
  writeFileSync(join(dir, 'docs/ROADMAP.md'), 'Fase pendiente para la versión actual.\n');
  assert.deepEqual(missingInputs(dir), []);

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

test('missing or empty inputs fail closed instead of passing with nothing scanned', () => withRepo(dir => {
  let err = '';
  assert.equal(main([], {root: dir, stderr: {write(chunk) { err += chunk; }}}), 1);
  assert.match(err, /failed closed/);
  for (const expected of ['README.md', 'Package.swift', 'Sources/ (no scanned files)', 'docs/ (no Markdown files)']) {
    assert.ok(missingInputs(dir).includes(expected), expected);
  }
  mkdirSync(join(dir, 'docs'), {recursive: true});
  writeFileSync(join(dir, 'docs/notes.txt'), 'not Markdown\n');
  assert.ok(missingInputs(dir).includes('docs/ (no Markdown files)'));
}));

function seedInputs(dir) {
  for (const name of ['README.md', 'CLAUDE.md', 'Makefile', 'Package.swift', 'project.yml', '.swiftlint.yml']) {
    writeFileSync(join(dir, name), 'Public English\n');
  }
  for (const name of ['scripts/tool.mjs', 'Sources/App/Good.swift', '.github/workflows/ci.yml', 'packaging/cask.rb', 'docs/GAPS.md']) {
    mkdirSync(join(dir, name, '..'), {recursive: true});
    writeFileSync(join(dir, name), '// English\n');
  }
}

test('invalid UTF-8 fails closed instead of decoding to replacement characters', () => withRepo(dir => {
  seedInputs(dir);
  writeFileSync(join(dir, 'Sources/App/Latin.swift'), Buffer.from('// reuni\xF3n del equipo\n', 'latin1'));
  let err = '';
  assert.equal(main([], {root: dir, stderr: {write(chunk) { err += chunk; }}}), 1);
  assert.match(err, /failed closed/);
}));

test('the checker exempts only literals in its own source, not its comments', () => withRepo(dir => {
  seedInputs(dir);
  const self = join(dir, 'scripts/check_english_source.mjs');
  writeFileSync(self, "const NEEDLES = [' reunión', 'Pausar'];\nconst WORDS = /\\b(versión|fecha)\\b/gi;\n");
  assert.deepEqual(findSourceProseFailures(dir), []);
  writeFileSync(self, '// Error en la grabación\nconst NEEDLES = [];\n');
  assert.deepEqual(findSourceProseFailures(dir).map(failure => failure.split(': ')[0]), ['scripts/check_english_source.mjs:1']);
}));

test('documentationProse strips inline code, quotes, and markdown link targets', () => {
  assert.equal(
    documentationProse('Label "Ajustes" and `reunión` see [link](https://example.invalid/versión).'),
    'Label  and  see [link.',
  );
});
