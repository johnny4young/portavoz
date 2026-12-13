import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {ReleaseNotesError, render} from './release_notes.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'release_notes.mjs');

const CHANGELOG = `# What's new

## 1.4.0 — November 9, 2026

**One dictation app at a time.**

- **🤝 Ownership** — only one app dictates, with \`Use Portavoz\` to come back
- Fixes <angle> & ampersands

## 1.3.0 — October 31, 2026

- Older entry

## November 4, 2026

- Ledger entry
`;

function runScript(changelog, output) {
  return spawnSync(
    process.execPath,
    [SCRIPT, '--changelog', changelog, '--version', '1.4.0', '--output', output],
    {encoding: 'utf8'},
  );
}

test('only the requested release is rendered', () => {
  assert.equal(render(CHANGELOG, '1.3.0'), '<ul>\n<li>Older entry</li>\n</ul>\n');
});

test('the section ends at a dated ledger heading', () => {
  const changelog = '## 1.0.0 — May 2, 2026\n\n- Mine\n\n## May 1, 2026\n\n- Ledger\n';
  assert.doesNotMatch(render(changelog, '1.0.0'), /Ledger/);
});

test('markup becomes html and text is escaped', () => {
  const rendered = render(CHANGELOG, '1.4.0');
  assert.ok(rendered.includes('<p><strong>One dictation app at a time.</strong></p>'));
  assert.ok(
    rendered.includes(
      '<li><strong>🤝 Ownership</strong> — only one app dictates, with <code>Use Portavoz</code>',
    ),
  );
  assert.ok(rendered.includes('Fixes &lt;angle&gt; &amp; ampersands'));
});

test('the fragment stays embeddable', () => {
  const rendered = render(CHANGELOG, '1.4.0');
  assert.equal(rendered.includes('<!DOCTYPE'), false);
  assert.equal(rendered.includes('<body'), false);
});

test('a missing release is refused', () => {
  assert.throws(() => render(CHANGELOG, '9.9.9'), {
    name: 'Error',
    message: /no section for 9\.9\.9/,
  });
  assert.throws(() => render(CHANGELOG, '9.9.9'), ReleaseNotesError);
});

test('an empty release is refused', () => {
  assert.throws(
    () => render('## 1.0.0 — May 2, 2026\n\n## 0.9.0 — May 1, 2026\n\n- x\n', '1.0.0'),
    /empty section for 1\.0\.0/,
  );
});

test('markdown the notes cannot show is refused', () => {
  for (const line of ['### Added', '  continues a bullet', '- See [the guide](https://example.com)']) {
    assert.throws(
      () => render(`## 1.0.0 — May 2, 2026\n\n- First\n${line}\n`, '1.0.0'),
      /cannot show/,
    );
  }
});

test('a unicode line separator stays inside its bullet', () => {
  const rendered = render('## 1.0.0 — May 2, 2026\n\n- One\u2028two\n', '1.0.0');
  assert.equal(rendered, '<ul>\n<li>One\u2028two</li>\n</ul>\n');
});

test('every published release section renders', () => {
  const changelog = readFileSync(join(ROOT, 'CHANGELOG.md'), 'utf8');
  for (const match of changelog.matchAll(/^## (\d+\.\d+\.\d+) — /gm)) {
    assert.ok(render(changelog, match[1]).includes('<li>'), `version ${match[1]}`);
  }
});

test('an undecodable changelog exits with an error line', () => {
  const dir = mkdtempSync(join(tmpdir(), 'release-notes-bad-utf8-'));
  try {
    const changelog = join(dir, 'CHANGELOG.md');
    writeFileSync(changelog, Buffer.from([0xff]));
    const result = runScript(changelog, join(dir, 'notes.html'));
    assert.equal(result.status, 64);
    assert.match(result.stderr, /error:/);
    assert.doesNotMatch(result.stderr, /Traceback/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('an unwritable output exits with an error line', () => {
  const dir = mkdtempSync(join(tmpdir(), 'release-notes-unwritable-'));
  try {
    const changelog = join(dir, 'CHANGELOG.md');
    writeFileSync(changelog, CHANGELOG, 'utf8');
    const result = runScript(changelog, join(dir, 'missing', 'notes.html'));
    assert.equal(result.status, 64);
    assert.match(result.stderr, /error:/);
    assert.doesNotMatch(result.stderr, /Traceback/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('a version never matches a longer one or a dot wildcard', () => {
  assert.throws(() => render('## 1x4x0 — May 2, 2026\n\n- x\n', '1.4.0'), ReleaseNotesError);
});

test('inline markup spans a line separator the way Python does', () => {
  const rendered = render('## 1.0.0 — May 2, 2026\n\n- **Bold split** and `co de`\n', '1.0.0');
  assert.equal(rendered, '<ul>\n<li><strong>Bold split</strong> and <code>co de</code></li>\n</ul>\n');
});
