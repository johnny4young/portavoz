import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  AppcastValidationError,
  MAXIMUM_APPCAST_BYTES,
  MINIMUM_SYSTEM_VERSION,
  SPARKLE_NAMESPACE,
  parseXml,
  validateAppcast,
} from './verify_release_appcast.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'verify_release_appcast.mjs');
const VALID_SIG = Buffer.alloc(64, 0x73).toString('base64');

function buildFixture(overrides = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'verify-appcast-'));
  const version = overrides.version ?? '1.0.0';
  const build = overrides.build ?? '202605021200';
  const dmgName = overrides.dmgName ?? `Portavoz-${version}.dmg`;
  const dmgBytes = overrides.dmgBytes ?? Buffer.from('dmg');
  const notesText = overrides.notesText ?? '<ul>\n<li>Fixes</li>\n</ul>\n';
  const url =
    overrides.url ??
    `https://github.com/johnny4young/portavoz/releases/latest/download/${dmgName}`;
  const length = overrides.length ?? String(dmgBytes.length);
  const signature = overrides.signature === undefined ? VALID_SIG : overrides.signature;
  const minSys = overrides.minimumSystem ?? MINIMUM_SYSTEM_VERSION;
  const prefix = overrides.prefix ?? 'sparkle';
  const description =
    overrides.description ?? `<description><![CDATA[${notesText}]]></description>`;

  const dmgPath = join(dir, dmgName);
  const notesPath = join(dir, `Portavoz-${version}.html`);
  const appcastPath = join(dir, 'appcast.xml');

  writeFileSync(dmgPath, dmgBytes);
  writeFileSync(notesPath, overrides.rawNotes ?? Buffer.from(notesText, 'utf8'));

  const sigAttr = signature === null ? '' : ` ${prefix}:edSignature="${signature}"`;
  const xml =
    overrides.xml ??
    `<?xml version="1.0" standalone="yes"?>
<rss xmlns:${prefix}="${SPARKLE_NAMESPACE}" version="2.0">
  <channel>
    <item>
      <${prefix}:version>${overrides.xmlBuild ?? build}</${prefix}:version>
      <${prefix}:shortVersionString>${overrides.xmlVersion ?? version}</${prefix}:shortVersionString>
      <${prefix}:minimumSystemVersion>${minSys}</${prefix}:minimumSystemVersion>
      ${description}
      <enclosure url="${url}" length="${length}" type="application/octet-stream"${sigAttr}/>
    </item>
  </channel>
</rss>
`;

  if (overrides.symlinkAppcast) {
    const target = join(dir, 'outside.xml');
    writeFileSync(target, xml, 'utf8');
    symlinkSync(target, appcastPath);
  } else {
    writeFileSync(appcastPath, xml, 'utf8');
  }

  return {dir, appcastPath, version, build, dmgPath, notesPath};
}

test('accepts a valid signed appcast with CDATA or entity-escaped notes and custom namespace prefix', () => {
  for (const overrides of [
    {},
    {prefix: 'sp', description: '<description>&lt;ul&gt;\n&lt;li&gt;Fixes&lt;/li&gt;\n&lt;/ul&gt;</description>'},
  ]) {
    const fx = buildFixture(overrides);
    try {
      const result = spawnSync(
        process.execPath,
        [
          SCRIPT,
          '--appcast',
          fx.appcastPath,
          '--version',
          fx.version,
          '--build',
          fx.build,
          '--dmg',
          fx.dmgPath,
          '--notes',
          fx.notesPath,
        ],
        {encoding: 'utf8'},
      );
      assert.equal(result.status, 0, result.stderr);
      assert.match(result.stdout, /Verified signed release appcast for 1\.0\.0 \(202605021200\)\./);
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }
});

test('rejects mismatched version, minimum system version, URL, length, signature, notes, symlinks, and bad XML', () => {
  const cases = [
    [{xmlVersion: '9.9.9'}, /version\/build does not match/],
    [{minimumSystem: '14.4'}, /must require macOS 15\.0 or newer/],
    [{url: 'https://example.com/Portavoz-1.0.0.dmg'}, /enclosure URL does not match/],
    [{length: '999'}, /enclosure length does not match/],
    [{signature: null}, /enclosure is not signed/],
    [{signature: 'not-base64!!!'}, /malformed EdDSA signature/],
    [{signature: Buffer.alloc(32, 0x73).toString('base64')}, /malformed EdDSA signature/],
    [{description: '<description>different</description>'}, /does not embed the release notes/],
    [{rawNotes: Buffer.from([0xff])}, /release notes cannot be read/],
    [{symlinkAppcast: true}, /must not be a symbolic link/],
    [{xml: '<rss><channel><item></rss>'}, /not valid XML/],
    [{dmgBytes: Buffer.alloc(0)}, /release DMG is empty/],
  ];

  for (const [overrides, pattern] of cases) {
    const fx = buildFixture(overrides);
    try {
      assert.throws(
        () => validateAppcast(fx.appcastPath, fx.version, fx.build, fx.dmgPath, fx.notesPath),
        error => error instanceof AppcastValidationError && pattern.test(error.message),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }
});

test('parseXml rejects undeclared prefixes and unclosed tags', () => {
  assert.throws(() => parseXml('<rss><sparkle:version>1</sparkle:version></rss>'), /Undeclared/);
  assert.throws(() => parseXml('<rss><channel></rss>'), /Mismatched/);
  assert.throws(() => parseXml('<rss><channel>'), /Unclosed/);
});

test('parseXml rejects what an XML parser would, and accepts an empty comment', () => {
  for (const [xml, pattern] of [
    ['<rss><t>R&D</t></rss>', /Bare '&'/],
    ['<rss><t>&nbsp;</t></rss>', /undefined entity/],
    ['<rss><t>&#0;</t></rss>', /Invalid numeric entity/],
    ['\n<?xml version="1.0"?><rss/>', /declaration must start/],
    [`<rss xmlns:a="${SPARKLE_NAMESPACE}" xmlns:b="${SPARKLE_NAMESPACE}"><e a:s="1" b:s="2"/></rss>`, /Duplicate expanded/],
    ['<rss><e x="1"y="2"/></rss>', /Missing whitespace/],
    ['<rss><e x="a<b"/></rss>', /Unescaped '<'/],
    ['<rss><!-- a -- b --></rss>', /'--' is not allowed/],
  ]) {
    assert.throws(() => parseXml(xml), pattern, xml);
  }
  assert.equal(parseXml('<?xml version="1.0"?><rss><!----></rss>').localName, 'rss');
});

test('rejects an appcast whose structure or size the release must not ship', () => {
  const rewrite = (fx, transform) => writeFileSync(fx.appcastPath, transform(readFileSync(fx.appcastPath, 'utf8')));
  const cases = [
    [fx => rewrite(fx, xml => xml.replace(/<item>[\s\S]*<\/item>/, match => match + match)), /exactly one item/],
    [fx => rewrite(fx, xml => xml.replace(/<enclosure[^>]*\/>/, match => match + match)), /exactly one enclosure/],
    [fx => rewrite(fx, xml => xml.replace('<item>', '<group><item>').replace('</item>', '</item></group>')), /exactly one item/],
    [fx => rewrite(fx, xml => xml.replace(SPARKLE_NAMESPACE, 'http://example.com/not-sparkle')), /version\/build does not match/],
    [fx => writeFileSync(fx.appcastPath, ''), /invalid byte size/],
    [fx => writeFileSync(fx.appcastPath, Buffer.alloc(MAXIMUM_APPCAST_BYTES + 1, 0x20)), /invalid byte size/],
  ];
  for (const [mutate, pattern] of cases) {
    const fx = buildFixture();
    try {
      mutate(fx);
      assert.throws(
        () => validateAppcast(fx.appcastPath, fx.version, fx.build, fx.dmgPath, fx.notesPath),
        error => error instanceof AppcastValidationError && pattern.test(error.message),
        String(pattern),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }
  for (const [overrides, pattern] of [
    [{notesText: '', description: '<description></description>'}, /does not embed the release notes/],
    [{signature: Buffer.alloc(65, 0x73).toString('base64')}, /malformed EdDSA signature/],
  ]) {
    const fx = buildFixture(overrides);
    try {
      assert.throws(
        () => validateAppcast(fx.appcastPath, fx.version, fx.build, fx.dmgPath, fx.notesPath),
        error => error instanceof AppcastValidationError && pattern.test(error.message),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }
});

test('release scripts run their main when started through a symlinked path', () => {
  const dir = mkdtempSync(join(tmpdir(), 'release-entry-'));
  try {
    const link = join(dir, 'scripts');
    symlinkSync(join(ROOT, 'scripts'), link);
    for (const script of [
      'verify_release_appcast.mjs',
      'release_notes.mjs',
      'export-localizations.mjs',
      'materialize-cloudkit-entitlements.mjs',
      'verify_drift.mjs',
    ]) {
      // With no arguments and no catalogs in cwd, every script must fail, never exit 0 silently.
      const result = spawnSync(process.execPath, [join(link, script)], {cwd: dir, encoding: 'utf8'});
      assert.notEqual(result.status, 0, `${script} exited 0 without running`);
    }
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
