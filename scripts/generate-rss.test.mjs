import test from 'node:test';
import assert from 'node:assert/strict';
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';

import {buildRss, escapeXml, main, parseReleaseDateToRfc822, parseReleases} from './generate-rss.mjs';

const CHANGELOG = `# What's new in Portavoz

## 2.1.0 — November 22, 2026

**Faster & <safer> sync.**

- **🔐 Sync** — uses \`CloudKit\` & keeps keys local.

## 2.0.0 — 2026-11-01

- First release.

## November 21, 2026

- Ledger entries are not releases.
`;

function runMain(changelog) {
  const dir = mkdtempSync(join(tmpdir(), 'portavoz-rss-'));
  const input = join(dir, 'CHANGELOG.md');
  const output = join(dir, 'rss.xml');
  writeFileSync(input, changelog);
  const stderrWrite = process.stderr.write;
  process.stderr.write = () => true;
  try {
    const code = main(['--changelog', input, '--output', output]);
    return {code, xml: existsSync(output) ? readFileSync(output, 'utf8') : null};
  } finally {
    process.stderr.write = stderrWrite;
    rmSync(dir, {recursive: true, force: true});
  }
}

test('parseReleases reads only versioned headings, newest first, with bold subtitles', () => {
  const releases = parseReleases(CHANGELOG);
  assert.deepEqual(releases.map(release => release.version), ['2.1.0', '2.0.0']);
  assert.equal(releases[0].title, 'Portavoz 2.1.0 — Faster & <safer> sync.');
  assert.equal(releases[0].link, 'https://github.com/johnny4young/portavoz/releases/tag/v2.1.0');
  assert.equal(releases[0].pubDate, 'Sun, 22 Nov 2026 00:00:00 GMT');
  assert.equal(releases[1].title, 'Portavoz 2.0.0');
  assert.match(releases[0].descriptionHtml, /<li><strong>🔐 Sync<\/strong> — uses <code>CloudKit<\/code> &amp; keeps keys local\.<\/li>/);
});

test('buildRss escapes markup and advertises its own feed URL', () => {
  const xml = buildRss(CHANGELOG);
  assert.equal((xml.match(/<item>/g) || []).length, 2);
  assert.match(xml, /<atom:link href="https:\/\/portavoz\.app\/rss\.xml" rel="self" type="application\/rss\+xml"\/>/);
  assert.match(xml, /<title>Portavoz 2\.1\.0 — Faster &amp; &lt;safer&gt; sync\.<\/title>/);
  assert.match(xml, /<lastBuildDate>Sun, 22 Nov 2026 00:00:00 GMT<\/lastBuildDate>/);
  assert.doesNotMatch(xml.replace(/<\/?(?:\?xml|rss|channel|title|link|description|language|lastBuildDate|atom:link|item|guid|pubDate)\b[^>]*>/g, ''), /[<>]/);
  assert.equal(escapeXml(`a&b<c>"'`), 'a&amp;b&lt;c&gt;&quot;&apos;');
});

test('release headings and sections must parse', () => {
  assert.throws(() => parseReleaseDateToRfc822('February 30, 2026'), /Invalid calendar date/);
  assert.throws(() => parseReleaseDateToRfc822('Smarch 1, 2026'), /Unrecognized month/);
  assert.throws(() => parseReleases('## 1.0.0 — December 1, 2026\n\n'), /empty section/);
  assert.throws(() => parseReleases('## 1.0.0 — December 1, 2026\n\n- See [notes](https://x.test).\n'), /cannot show/);
});

test('main writes the feed, and fails without writing when no release parses', () => {
  const written = runMain(CHANGELOG);
  assert.equal(written.code, 0);
  assert.equal(written.xml, buildRss(CHANGELOG));
  for (const changelog of ['', '# What\'s new\n\n## November 21, 2026\n\n- Ledger only.\n']) {
    assert.deepEqual(runMain(changelog), {code: 1, xml: null});
  }
});

test('the repository CHANGELOG.md builds a feed whose links are all https', () => {
  const xml = buildRss(readFileSync(new URL('../CHANGELOG.md', import.meta.url), 'utf8'));
  const links = [...xml.matchAll(/<(?:link|guid)\b[^>]*>([^<]*)</g)].map(match => match[1]);
  assert.ok(links.length > 2);
  for (const link of links) assert.match(link, /^https:\/\//);
});
