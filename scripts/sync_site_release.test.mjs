import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';

import {
  checkHtmlDmgSize,
  dmgSizeFromRelease,
  formatDmgSize,
  main,
  SiteReleaseSyncError,
  syncHtmlDmgSize,
} from './sync_site_release.mjs';

const ROOT = new URL('..', import.meta.url);
const release = (tag, assets) => JSON.stringify({tag_name: tag, assets});

function stream() {
  let text = '';
  return {write: (chunk) => { text += chunk; }, text: () => text};
}

async function run(argv, files) {
  const dir = mkdtempSync(join(tmpdir(), 'portavoz-site-release-'));
  try {
    for (const [name, body] of Object.entries(files)) writeFileSync(join(dir, name), body);
    const stdout = stream();
    const stderr = stream();
    const code = await main(argv, {stdout, stderr, cwd: dir, env: {}});
    return {code, stdout: stdout.text(), stderr: stderr.text(), html: readFileSync(join(dir, 'index.html'), 'utf8')};
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('formatDmgSize uses decimal megabytes and rejects non-positive sizes', () => {
  assert.equal(formatDmgSize(33_680_921), '33.7 MB');
  for (const bad of [0, -1, 1.5, '1']) assert.throws(() => formatDmgSize(bad), SiteReleaseSyncError);
});

test('dmgSizeFromRelease reads only the versioned DMG asset', () => {
  const payload = release('v2.5.0', [
    {name: 'appcast.xml', size: 3528},
    {name: 'Portavoz-2.5.0.dmg', size: 33_680_921},
  ]);
  assert.deepEqual(dmgSizeFromRelease(payload), {name: 'Portavoz-2.5.0.dmg', label: '33.7 MB'});
  assert.throws(() => dmgSizeFromRelease(release('v2.5.0', [{name: 'Portavoz-2.4.0.dmg', size: 1}])), /no asset/);
  assert.throws(() => dmgSizeFromRelease(release('nightly', [])), /tag_name/);
  assert.throws(() => dmgSizeFromRelease('{'), /not valid JSON/);
});

test('checkHtmlDmgSize fails on missing, disagreeing or malformed labels', () => {
  assert.equal(checkHtmlDmgSize('<b data-release-dmg-size>1.0 MB</b><span data-release-dmg-size>1.0 MB</span>'), '1.0 MB');
  assert.throws(() => checkHtmlDmgSize('<p>none</p>'), /no data-release-dmg-size/);
  assert.throws(() => checkHtmlDmgSize('<b data-release-dmg-size>1.0 MB</b><b data-release-dmg-size>2.0 MB</b>'), /disagree/);
  assert.throws(() => checkHtmlDmgSize('<b data-release-dmg-size>about 1 MB</b>'), /malformed/);
  assert.equal(
    syncHtmlDmgSize('<b class="x" data-release-dmg-size>1.0 MB</b>', '33.7 MB'),
    '<b class="x" data-release-dmg-size>33.7 MB</b>',
  );
});

test('CLI rewrites every label from a release payload', async () => {
  const result = await run(['--from-github-json', 'release.json', '--html', 'index.html'], {
    'release.json': release('v2.5.0', [{name: 'Portavoz-2.5.0.dmg', size: 33_680_921}]),
    'index.html': '<a><span data-release-dmg-size>32.9 MB</span></a><span data-release-dmg-size>32.9 MB</span>\n',
  });
  assert.equal(result.code, 0, result.stderr);
  assert.equal(result.html, '<a><span data-release-dmg-size>33.7 MB</span></a><span data-release-dmg-size>33.7 MB</span>\n');
});

test('CLI fails non-zero and leaves the page untouched on an empty payload', async () => {
  const html = '<span data-release-dmg-size>32.9 MB</span>\n';
  const result = await run(['--from-github-json', 'release.json', '--html', 'index.html'], {
    'release.json': '',
    'index.html': html,
  });
  assert.equal(result.code, 1);
  assert.match(result.stderr, /empty/);
  assert.equal(result.html, html);
});

test('the shipped page shows one DMG size on both download CTAs and states what BYOK sends', () => {
  const html = readFileSync(new URL('site/index.html', ROOT), 'utf8');
  checkHtmlDmgSize(html);
  for (const cta of ['download-primary', 'btn-download']) {
    const anchor = html.match(new RegExp(`<a class="${cta}"[^>]*>[\\s\\S]*?</a>`))?.[0] ?? '';
    assert.match(anchor, /data-release-dmg-size/, cta);
  }
  const hero = html.match(/<section class="hero">[\s\S]*?<\/section>/)?.[0] ?? '';
  assert.match(hero, /BYOK/);
  const features = html.match(/<section id="features">[\s\S]*?<\/section>/)?.[0] ?? '';
  assert.match(features, /Apuntador answers with your own API key and sends only the question/);
});

test('release deploys publish main with the published release size and skip prereleases', () => {
  const workflow = readFileSync(new URL('.github/workflows/pages.yml', ROOT), 'utf8');
  assert.match(workflow, /ref: \$\{\{ github\.event_name == 'release' && github\.event\.repository\.default_branch \|\| '' \}\}/);
  assert.match(workflow, /if: \$\{\{ github\.event_name != 'release' \|\| !github\.event\.release\.prerelease \}\}/);
  assert.match(workflow, /RELEASE_TAG: \$\{\{ github\.event\.release\.tag_name \}\}/);
  assert.match(workflow, /--from-github-release "\$\{RELEASE_TAG:-latest\}"/);
});
