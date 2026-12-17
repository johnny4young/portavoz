import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';

import {
  formatDmgSize,
  main,
  metadataFromAppcastAndDmg,
  metadataFromGitHubRelease,
  parseReleaseMetadata,
  SiteReleaseSyncError,
  syncHtmlDmgSize,
  verifySiteReleaseSync,
} from './sync_site_release.mjs';

function makeStream() {
  let buffer = '';
  return {
    write(chunk) { buffer += chunk; },
    text() { return buffer; },
  };
}

async function withTempDir(work) {
  const dir = mkdtempSync(join(tmpdir(), 'sync-site-release-'));
  try {
    return await work(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('formatDmgSize uses decimal megabytes and rejects invalid inputs', () => {
  assert.equal(formatDmgSize(32905404), '32.9 MB');
  assert.equal(formatDmgSize(26065509), '26.1 MB');
  assert.equal(formatDmgSize(36821571), '36.8 MB');
  for (const invalid of [0, -1, 1.5, NaN, null, '32905404']) {
    assert.throws(() => formatDmgSize(invalid), SiteReleaseSyncError);
  }
});

test('parseReleaseMetadata rejects empty, malformed, and drifted metadata', () => {
  assert.throws(() => parseReleaseMetadata(''), SiteReleaseSyncError);
  assert.throws(() => parseReleaseMetadata('   \n'), SiteReleaseSyncError);
  assert.throws(() => parseReleaseMetadata('{bad'), SiteReleaseSyncError);

  const valid = {
    version: '2.4.0',
    dmgName: 'Portavoz-2.4.0.dmg',
    dmgBytes: 32905404,
    dmgSizeLabel: '32.9 MB',
    dmgSha256: 'a'.repeat(64),
    downloadUrl: 'https://github.com/johnny4young/portavoz/releases/latest',
  };
  assert.equal(parseReleaseMetadata(JSON.stringify(valid)).dmgSizeLabel, '32.9 MB');

  assert.throws(
    () => parseReleaseMetadata(JSON.stringify({...valid, dmgSizeLabel: '31.4 MB'})),
    /does not match dmgBytes/,
  );
  assert.throws(
    () => parseReleaseMetadata(JSON.stringify({...valid, dmgName: 'Portavoz-2.3.0.dmg'})),
    /dmgName must be/,
  );
  assert.throws(
    () => parseReleaseMetadata(JSON.stringify({...valid, downloadUrl: 'http://example.com'})),
    /https:\/\//,
  );
});

test('syncHtmlDmgSize updates all tagged elements and fails when none exist', () => {
  const html = '<a class="download-primary">Download <span class="dmg-size" data-release-dmg-size>0.0 MB</span></a>'
    + '<div class="stat-pill"><b data-release-dmg-size>0.0 MB</b></div>';
  const result = syncHtmlDmgSize(html, '32.9 MB');
  assert.equal(result.count, 2);
  assert.match(result.html, /<span class="dmg-size" data-release-dmg-size>32\.9 MB<\/span>/);
  assert.match(result.html, /<b data-release-dmg-size>32\.9 MB<\/b>/);

  assert.throws(() => syncHtmlDmgSize('', '32.9 MB'), /site HTML is empty/);
  assert.throws(() => syncHtmlDmgSize('<html><body>plain</body></html>', '32.9 MB'), /no data-release-dmg-size/);
});

test('verifySiteReleaseSync fails closed on drift and passes when aligned', async () => {
  await withTempDir((dir) => {
    const jsonPath = join(dir, 'release.json');
    const htmlPath = join(dir, 'index.html');
    const meta = {
      version: '2.4.0',
      dmgName: 'Portavoz-2.4.0.dmg',
      dmgBytes: 32905404,
      dmgSizeLabel: '32.9 MB',
      dmgSha256: 'b'.repeat(64),
      downloadUrl: 'https://github.com/johnny4young/portavoz/releases/latest',
    };
    writeFileSync(jsonPath, JSON.stringify(meta));
    writeFileSync(htmlPath, '<span data-release-dmg-size>32.9 MB</span>');
    assert.equal(verifySiteReleaseSync(jsonPath, htmlPath).count, 1);

    writeFileSync(htmlPath, '<span data-release-dmg-size>29.2 MB</span>');
    assert.throws(() => verifySiteReleaseSync(jsonPath, htmlPath), /does not match 32\.9 MB/);
  });
});

test('metadataFromAppcastAndDmg extracts exact size and digest from local build outputs', async () => {
  await withTempDir((dir) => {
    const dmgBytes = Buffer.alloc(1_500_000, 0x41);
    const dmgPath = join(dir, 'Portavoz-2.5.0.dmg');
    const appcastPath = join(dir, 'appcast.xml');
    writeFileSync(dmgPath, dmgBytes);
    writeFileSync(
      appcastPath,
      `<?xml version="1.0"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel><item>
    <sparkle:shortVersionString>2.5.0</sparkle:shortVersionString>
    <enclosure url="https://github.com/johnny4young/portavoz/releases/latest/download/Portavoz-2.5.0.dmg" length="${dmgBytes.length}" />
  </item></channel>
</rss>`,
    );
    const meta = metadataFromAppcastAndDmg(appcastPath, dmgPath);
    assert.equal(meta.version, '2.5.0');
    assert.equal(meta.dmgBytes, 1_500_000);
    assert.equal(meta.dmgSizeLabel, '1.5 MB');
    assert.equal(meta.dmgSha256, createHash('sha256').update(dmgBytes).digest('hex'));

    const emptyDmg = join(dir, 'Portavoz-2.5.0-empty.dmg');
    writeFileSync(emptyDmg, '');
    assert.throws(() => metadataFromAppcastAndDmg(appcastPath, emptyDmg), /missing or empty/);
  });
});

test('metadataFromGitHubRelease parses release assets and fails on empty or missing DMG', () => {
  assert.throws(() => metadataFromGitHubRelease(''), /empty/);
  assert.throws(() => metadataFromGitHubRelease('   '), /empty/);
  assert.throws(() => metadataFromGitHubRelease(JSON.stringify({tag_name: 'v2.4.0', assets: []})), /no asset/);

  const payload = JSON.stringify({
    tag_name: 'v2.4.0',
    assets: [
      {
        name: 'Portavoz-2.4.0.dmg',
        size: 32905404,
        digest: 'sha256:' + 'c'.repeat(64),
      },
    ],
  });
  const parsed = metadataFromGitHubRelease(payload);
  assert.equal(parsed.version, '2.4.0');
  assert.equal(parsed.dmgSizeLabel, '32.9 MB');
  assert.equal(parsed.dmgSha256, 'c'.repeat(64));
});

test('CLI fails non-zero and leaves target files untouched on empty input', async () => {
  await withTempDir(async (dir) => {
    const emptyJson = join(dir, 'empty.json');
    const releaseJson = join(dir, 'release.json');
    const htmlPath = join(dir, 'index.html');
    const initialRelease = '{"version":"2.4.0","dmgName":"Portavoz-2.4.0.dmg","dmgBytes":32905404,"dmgSizeLabel":"32.9 MB","dmgSha256":"' + 'd'.repeat(64) + '","downloadUrl":"https://github.com/johnny4young/portavoz/releases/latest"}\n';
    const initialHtml = '<span data-release-dmg-size>32.9 MB</span>\n';
    writeFileSync(emptyJson, '');
    writeFileSync(releaseJson, initialRelease);
    writeFileSync(htmlPath, initialHtml);

    const stdout = makeStream();
    const stderr = makeStream();
    const code = await main(
      ['--from-github-json', emptyJson, '--release-json', releaseJson, '--html', htmlPath],
      {stdout, stderr, cwd: dir, env: {}},
    );
    assert.equal(code, 1);
    assert.match(stderr.text(), /empty/);
    assert.equal(readFileSync(releaseJson, 'utf8'), initialRelease);
    assert.equal(readFileSync(htmlPath, 'utf8'), initialHtml);
  });
});
