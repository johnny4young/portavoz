import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {generateKeyPairSync, sign} from 'node:crypto';
import {mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  AppcastValidationError,
  BUNDLE_IDENTIFIER,
  MAXIMUM_APPCAST_BYTES,
  MINIMUM_SYSTEM_VERSION,
  SPARKLE_NAMESPACE,
  parseXml,
  validateAppcast,
  validateCaskAppcast,
} from './verify_release_appcast.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'verify_release_appcast.mjs');
const SIGN_WARNING =
  '<!-- sparkle-sign-warning:\n'
  + 'IMPORTANT: This file was signed by Sparkle. Any modifications to this file requires re-signing this file with generate_appcast or sign_update! The signed signature will be embedded at the end of this file.\n'
  + '-->';

function createEd25519KeyPair() {
  const {privateKey, publicKey} = generateKeyPairSync('ed25519');
  const rawPublicKey = publicKey.export({format: 'der', type: 'spki'}).subarray(-32);
  return {privateKey, publicKey, publicKeyBase64: rawPublicKey.toString('base64')};
}

function appendSignatureBlock(payloadBytes, privateKey, {lengthOverride, signatureOverride, trailing = '\n'} = {}) {
  const sig = signatureOverride ?? sign(null, payloadBytes, privateKey).toString('base64');
  const len = lengthOverride ?? payloadBytes.length;
  const block = Buffer.from(
    `<!-- sparkle-signatures:\nedSignature: ${sig}\nlength: ${len}\n-->${trailing}`,
    'utf8',
  );
  return Buffer.concat([payloadBytes, block]);
}

function validate(fx) {
  return validateAppcast(fx.appcastPath, fx.version, fx.build, fx.dmgPath, fx.notesPath, fx.publicKeyPath);
}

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
  const minSys = overrides.minimumSystem ?? MINIMUM_SYSTEM_VERSION;
  const prefix = overrides.prefix ?? 'sparkle';
  const description =
    overrides.description ?? `<description><![CDATA[${notesText}]]></description>`;
  const keyPair = overrides.keyPair ?? createEd25519KeyPair();
  const signature = overrides.signature === undefined
    ? sign(null, dmgBytes, keyPair.privateKey).toString('base64')
    : overrides.signature;

  const dmgPath = join(dir, dmgName);
  const notesPath = join(dir, `Portavoz-${version}.html`);
  const appcastPath = join(dir, 'appcast.xml');
  const publicKeyPath = join(dir, 'sparkle-public-key');

  if (overrides.symlinkDmg) {
    const target = join(dir, 'outside.dmg');
    writeFileSync(target, dmgBytes);
    symlinkSync(target, dmgPath);
  } else {
    writeFileSync(dmgPath, dmgBytes);
  }
  writeFileSync(notesPath, overrides.rawNotes ?? Buffer.from(notesText, 'utf8'));
  if (overrides.symlinkPublicKey) {
    const target = join(dir, 'outside-key');
    writeFileSync(target, `${keyPair.publicKeyBase64}\n`, 'utf8');
    symlinkSync(target, publicKeyPath);
  } else {
    writeFileSync(
      publicKeyPath,
      overrides.rawPublicKey !== undefined ? overrides.rawPublicKey : `${keyPair.publicKeyBase64}\n`,
    );
  }

  let bundleIdXml;
  if (overrides.bundleIdentifierXml !== undefined) {
    bundleIdXml = overrides.bundleIdentifierXml;
  } else if (overrides.bundleIdentifier === null) {
    bundleIdXml = '';
  } else {
    const value = overrides.bundleIdentifier ?? BUNDLE_IDENTIFIER;
    bundleIdXml = `    <${prefix}:bundleIdentifier>${value}</${prefix}:bundleIdentifier>\n`;
  }

  const sigAttr = signature === null ? '' : ` ${prefix}:edSignature="${signature}"`;
  const xml =
    overrides.xml ??
    `<?xml version="1.0" standalone="yes"?>${SIGN_WARNING}<rss xmlns:${prefix}="${SPARKLE_NAMESPACE}" version="2.0">
  <channel>
${bundleIdXml}    <item>
      <${prefix}:version>${overrides.xmlBuild ?? build}</${prefix}:version>
      <${prefix}:shortVersionString>${overrides.xmlVersion ?? version}</${prefix}:shortVersionString>
      <${prefix}:minimumSystemVersion>${minSys}</${prefix}:minimumSystemVersion>
      ${description}
      <enclosure url="${url}" length="${length}" type="application/octet-stream"${sigAttr}/>
    </item>
  </channel>
</rss>`;

  const payloadBytes = Buffer.from(xml, 'utf8');
  const signingKey = overrides.signingPrivateKey ?? keyPair.privateKey;
  let finalBytes;
  if (overrides.unsigned) {
    finalBytes = payloadBytes;
  } else {
    finalBytes = appendSignatureBlock(payloadBytes, signingKey, {
      lengthOverride: overrides.feedLength,
      signatureOverride: overrides.feedSignature,
      trailing: overrides.trailingAfterSignature ?? '\n',
    });
  }

  if (overrides.symlinkAppcast) {
    const target = join(dir, 'outside.xml');
    writeFileSync(target, finalBytes);
    symlinkSync(target, appcastPath);
  } else {
    writeFileSync(appcastPath, finalBytes);
  }

  const signBytes = bytes => appendSignatureBlock(bytes, signingKey);
  return {
    dir,
    appcastPath,
    version,
    build,
    dmgPath,
    notesPath,
    publicKeyPath,
    keyPair,
    signBytes,
  };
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
          '--public-key',
          fx.publicKeyPath,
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

test('CLI requires --public-key', () => {
  const fx = buildFixture();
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
    assert.equal(result.status, 64);
    assert.match(result.stderr, /missing required option --public-key/);
  } finally {
    rmSync(fx.dir, {recursive: true, force: true});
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
        () => validate(fx),
        error => error instanceof AppcastValidationError && pattern.test(error.message),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }
});

test('rejects missing, malformed, or tampered feed signatures, public keys, and bundle identifiers', () => {
  const otherKey = createEd25519KeyPair();
  const cases = [
    [{rawPublicKey: ''}, /Sparkle public key/],
    [{rawPublicKey: 'not-base64!!!'}, /Sparkle public key/],
    [{rawPublicKey: Buffer.alloc(16, 0x11).toString('base64')}, /Sparkle public key/],
    [{symlinkPublicKey: true}, /must not be a symbolic link/],
    [{bundleIdentifier: null}, /bundleIdentifier/],
    [{bundleIdentifier: 'com.other.app'}, /bundleIdentifier/],
    [
      {
        bundleIdentifierXml:
          `    <sparkle:bundleIdentifier>${BUNDLE_IDENTIFIER}</sparkle:bundleIdentifier>\n`
          + `    <sparkle:bundleIdentifier>${BUNDLE_IDENTIFIER}</sparkle:bundleIdentifier>\n`,
      },
      /bundleIdentifier/,
    ],
    [{unsigned: true}, /sparkle-signatures/],
    [{feedSignature: 'not-base64!!!'}, /edSignature/],
    [{feedSignature: Buffer.alloc(32, 0x73).toString('base64')}, /edSignature/],
    [{feedLength: 1}, /length/],
    [{feedLength: 'not-a-number'}, /exactly one sparkle-signatures/],
    [{trailingAfterSignature: '\nextra'}, /exactly one sparkle-signatures/],
    [{signingPrivateKey: otherKey.privateKey}, /signature verification failed/],
  ];

  for (const [overrides, pattern] of cases) {
    const fx = buildFixture(overrides);
    try {
      assert.throws(
        () => validate(fx),
        error => error instanceof AppcastValidationError && pattern.test(error.message),
        String(pattern),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }

  // Tampered XML after signing (preserving exact byte length) fails signature verification.
  {
    const fx = buildFixture();
    try {
      const signed = readFileSync(fx.appcastPath);
      const tampered = Buffer.from(signed);
      const pos = tampered.indexOf('Fixes');
      tampered[pos] = 'X'.charCodeAt(0);
      writeFileSync(fx.appcastPath, tampered);
      assert.throws(
        () => validate(fx),
        error => error instanceof AppcastValidationError && /signature verification failed/.test(error.message),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }

  // Unsigned bytes appended between a validly signed prefix and the signature block fail on length mismatch.
  {
    const fx = buildFixture();
    try {
      const signed = readFileSync(fx.appcastPath);
      const sigIdx = signed.indexOf('<!-- sparkle-signatures:');
      const withUnsignedGap = Buffer.concat([
        signed.subarray(0, sigIdx),
        Buffer.from('<!-- unsigned -->', 'utf8'),
        signed.subarray(sigIdx),
      ]);
      writeFileSync(fx.appcastPath, withUnsignedGap);
      assert.throws(
        () => validate(fx),
        error => error instanceof AppcastValidationError && /length does not match signed byte count/.test(error.message),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }

  // Duplicate sparkle-signatures block fails closed even when the outer block is validly signed.
  {
    const fx = buildFixture();
    try {
      const firstSigned = readFileSync(fx.appcastPath);
      writeFileSync(fx.appcastPath, fx.signBytes(firstSigned));
      assert.throws(
        () => validate(fx),
        error => error instanceof AppcastValidationError && /exactly one sparkle-signatures/.test(error.message),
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
  const rewrite = (fx, transform) => {
    const raw = readFileSync(fx.appcastPath, 'latin1');
    const sigIdx = raw.indexOf('<!-- sparkle-signatures:');
    const unsigned = raw.slice(0, sigIdx);
    writeFileSync(fx.appcastPath, fx.signBytes(Buffer.from(transform(unsigned), 'latin1')));
  };
  const cases = [
    [fx => rewrite(fx, xml => xml.replace(/<item>[\s\S]*<\/item>/, match => match + match)), /exactly one item/],
    [fx => rewrite(fx, xml => xml.replace(/<enclosure[^>]*\/>/, match => match + match)), /exactly one enclosure/],
    [fx => rewrite(fx, xml => xml.replace('<item>', '<group><item>').replace('</item>', '</item></group>')), /exactly one item/],
    [fx => rewrite(fx, xml => xml.replace(SPARKLE_NAMESPACE, 'http://example.com/not-sparkle')), /bundleIdentifier/],
    [fx => rewrite(fx, xml => xml.replace('<rss ', '<feed ').replace('</rss>', '</feed>')), /root element must be rss/],
    [fx => rewrite(fx, xml => xml.replace('</channel>', '</channel><channel/>')), /exactly one channel/],
    // A signed 0xff byte inside a comment: only the fatal UTF-8 decoding rejects it.
    [fx => rewrite(fx, xml => xml.replace('<channel>', '<!-- \xff --><channel>')), /not valid XML/],
    [fx => writeFileSync(fx.dmgPath, 'dmh'), /does not match the release DMG/],
    [fx => writeFileSync(fx.appcastPath, ''), /invalid byte size/],
    [fx => writeFileSync(fx.appcastPath, Buffer.alloc(MAXIMUM_APPCAST_BYTES + 1, 0x20)), /invalid byte size/],
  ];
  for (const [mutate, pattern] of cases) {
    const fx = buildFixture();
    try {
      mutate(fx);
      assert.throws(
        () => validate(fx),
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
        () => validate(fx),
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

test('validateCaskAppcast accepts a valid signed DMG and appcast without release notes or exact build', () => {
  for (const overrides of [
    {description: ''},
    {description: '<description>arbitrary release notes</description>', xmlBuild: '999999999999'},
  ]) {
    const fx = buildFixture(overrides);
    try {
      assert.doesNotThrow(() =>
        validateCaskAppcast(fx.appcastPath, fx.version, fx.dmgPath, fx.publicKeyPath),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }
});

test('validateCaskAppcast rejects invalid versions, metadata, signatures, URLs, lengths, and symlinks', () => {
  const otherKey = createEd25519KeyPair();
  const cases = [
    [{version: 'v1.0.0'}, /release version must match/],
    [{version: '01.0.0'}, /release version must match/],
    [{version: '1.00.0'}, /release version must match/],
    [{version: '1.0.01'}, /release version must match/],
    [{xmlVersion: '9.9.9'}, /version\/build does not match/],
    [{xmlBuild: ''}, /missing sparkle:version/],
    [{xmlBuild: '   '}, /missing sparkle:version/],
    [{bundleIdentifier: null}, /sparkle:bundleIdentifier/],
    [{bundleIdentifier: 'com.other.app'}, /sparkle:bundleIdentifier/],
    [{unsigned: true}, /sparkle-signatures/],
    [{signingPrivateKey: otherKey.privateKey}, /signature verification failed/],
    [{feedLength: 1}, /length does not match signed byte count/],
    [{minimumSystem: '14.4'}, /must require macOS 15\.0 or newer/],
    [{url: 'https://github.com/other/portavoz/releases/latest/download/Portavoz-1.0.0.dmg'}, /enclosure URL does not match/],
    [{url: 'https://github.com/johnny4young/portavoz/releases/download/v1.0.0/Portavoz-1.0.0.dmg'}, /enclosure URL does not match/],
    [{url: 'https://example.com/Portavoz-1.0.0.dmg'}, /enclosure URL does not match/],
    [
      {
        dmgName: 'portavoz.dmg',
        url: 'https://github.com/johnny4young/portavoz/releases/latest/download/Portavoz-1.0.0.dmg',
      },
      /enclosure URL does not match/,
    ],
    [{length: '999'}, /enclosure length does not match/],
    [{symlinkDmg: true}, /must not be a symbolic link/],
    [{symlinkAppcast: true}, /must not be a symbolic link/],
    [{symlinkPublicKey: true}, /must not be a symbolic link/],
  ];

  for (const [overrides, pattern] of cases) {
    const versionArg = overrides.version ?? '1.0.0';
    const fx = buildFixture({...overrides, version: '1.0.0'});
    try {
      assert.throws(
        () => validateCaskAppcast(fx.appcastPath, versionArg, fx.dmgPath, fx.publicKeyPath),
        error => error instanceof AppcastValidationError && pattern.test(error.message),
        `${JSON.stringify(overrides)} -> ${pattern}`,
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }

  // Tampered DMG byte preserving exact byte length fails Ed25519 signature verification.
  {
    const fx = buildFixture({dmgBytes: Buffer.from('dmg-bytes')});
    try {
      writeFileSync(fx.dmgPath, Buffer.from('dmh-bytes'));
      assert.throws(
        () => validateCaskAppcast(fx.appcastPath, fx.version, fx.dmgPath, fx.publicKeyPath),
        error => error instanceof AppcastValidationError && /signature does not match the release DMG/.test(error.message),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }

  // Duplicate sparkle-signatures block fails closed even when the outer block is validly signed.
  {
    const fx = buildFixture();
    try {
      writeFileSync(fx.appcastPath, fx.signBytes(readFileSync(fx.appcastPath)));
      assert.throws(
        () => validateCaskAppcast(fx.appcastPath, fx.version, fx.dmgPath, fx.publicKeyPath),
        error => error instanceof AppcastValidationError && /exactly one sparkle-signatures/.test(error.message),
      );
    } finally {
      rmSync(fx.dir, {recursive: true, force: true});
    }
  }
});

test('CLI supports explicit fail-closed --cask mode without weakening release mode', () => {
  const fx = buildFixture({dmgBytes: Buffer.from('dmg-bytes')});
  try {
    const baseArgs = [
      SCRIPT,
      '--cask',
      '--appcast',
      fx.appcastPath,
      '--version',
      fx.version,
      '--dmg',
      fx.dmgPath,
      '--public-key',
      fx.publicKeyPath,
    ];
    const ok = spawnSync(process.execPath, baseArgs, {encoding: 'utf8'});
    assert.equal(ok.status, 0, ok.stderr);
    assert.match(ok.stdout, /Verified signed release DMG for 1\.0\.0 against appcast\./);

    const badCases = [
      [
        [...baseArgs, '--build', fx.build],
        /cannot be used with --cask/,
      ],
      [
        [...baseArgs, '--notes', fx.notesPath],
        /cannot be used with --cask/,
      ],
      [
        [SCRIPT, '--cask=true', '--appcast', fx.appcastPath, '--version', fx.version, '--dmg', fx.dmgPath, '--public-key', fx.publicKeyPath],
        /unexpected argument: --cask=true/,
      ],
      [
        [SCRIPT, '--cask', '--appcast', fx.appcastPath, '--version', fx.version, '--dmg', fx.dmgPath],
        /missing required option --public-key/,
      ],
      [
        [SCRIPT, '--cask', '--version', fx.version, '--dmg', fx.dmgPath, '--public-key', fx.publicKeyPath],
        /missing required option --appcast/,
      ],
      [
        [SCRIPT, '--cask', '--appcast', fx.appcastPath, '--dmg', fx.dmgPath, '--public-key', fx.publicKeyPath],
        /missing required option --version/,
      ],
      [
        [SCRIPT, '--cask', '--appcast', fx.appcastPath, '--version', fx.version, '--public-key', fx.publicKeyPath],
        /missing required option --dmg/,
      ],
      [
        [SCRIPT, '--appcast', fx.appcastPath, '--version', fx.version, '--dmg', fx.dmgPath, '--notes', fx.notesPath, '--public-key', fx.publicKeyPath],
        /missing required option --build/,
      ],
      [
        [...baseArgs, '--cask'],
        /duplicate option --cask/,
      ],
      [
        [...baseArgs, '--version', '9.9.9'],
        /duplicate option --version/,
      ],
      [
        [...baseArgs, '--version=9.9.9'],
        /duplicate option --version/,
      ],
      [
        [SCRIPT, '--appcast', fx.appcastPath, `--appcast=${fx.appcastPath}`, '--version', fx.version, '--build', fx.build, '--dmg', fx.dmgPath, '--notes', fx.notesPath, '--public-key', fx.publicKeyPath],
        /duplicate option --appcast/,
      ],
      [
        [SCRIPT, '--appcast', fx.appcastPath, '--version', fx.version, '--build', fx.build, '--dmg', fx.dmgPath, '--public-key', fx.publicKeyPath],
        /missing required option --notes/,
      ],
    ];
    for (const [args, pattern] of badCases) {
      const res = spawnSync(process.execPath, args, {encoding: 'utf8'});
      assert.equal(res.status, 64, `${args.join(' ')} exited ${res.status}: ${res.stderr}`);
      assert.match(res.stderr, pattern);
    }

    writeFileSync(fx.dmgPath, Buffer.from('dmh-bytes'));
    const tampered = spawnSync(process.execPath, baseArgs, {encoding: 'utf8'});
    assert.equal(tampered.status, 64);
    assert.match(tampered.stderr, /signature does not match the release DMG/);
  } finally {
    rmSync(fx.dir, {recursive: true, force: true});
  }
});

test('update-cask workflow verifies the signed DMG before hashing or accessing the tap', () => {
  const workflow = readFileSync(join(ROOT, '.github', 'workflows', 'update-cask.yml'), 'utf8');

  assert.match(workflow, /^\s*if:\s*github\.ref == 'refs\/heads\/main'$/m);
  assert.match(workflow, /actions\/setup-node@[0-9a-f]{40}\b/);
  assert.match(workflow, /^\s*node-version-file:\s*\.nvmrc$/m);
  assert.match(workflow, /^\s*check-latest:\s*true$/m);
  assert.match(workflow, /^\s*package-manager-cache:\s*false$/m);
  assert.match(workflow, /^\s*set -euo pipefail$/m);
  assert.doesNotMatch(workflow, /continue-on-error/);
  assert.doesNotMatch(workflow, /verify_release_appcast\.mjs[^\n]*\|\|\s*true/);
  assert.match(workflow, /LC_ALL=C\b/);
  assert.match(workflow, /\^v\(0\|\[1-9\]\[0-9\]\*\)\\\.\(0\|\[1-9\]\[0-9\]\*\)\\\.\(0\|\[1-9\]\[0-9\]\*\)\$/);
  assert.match(workflow, /\^\[0-9a-f\]\{64\}\$/);

  const portavozCheckoutStart = workflow.indexOf('- name: Check out portavoz');
  const setupNodeStart = workflow.indexOf('actions/setup-node@');
  assert.notEqual(portavozCheckoutStart, -1);
  assert.notEqual(setupNodeStart, -1);
  const portavozCheckoutBlock = workflow.slice(portavozCheckoutStart, setupNodeStart);
  assert.match(portavozCheckoutBlock, /^\s*ref:\s*\$\{\{\s*github\.sha\s*\}\}$/m);
  assert.match(portavozCheckoutBlock, /^\s*fetch-depth:\s*1$/m);
  assert.match(portavozCheckoutBlock, /^\s*persist-credentials:\s*false$/m);

  const tapCheckoutStart = workflow.indexOf('- name: Check out the tap');
  const renderStepStart = workflow.indexOf('- name: Render and push the cask');
  assert.notEqual(tapCheckoutStart, -1);
  assert.notEqual(renderStepStart, -1);
  const tapCheckoutBlock = workflow.slice(tapCheckoutStart, renderStepStart);
  assert.doesNotMatch(tapCheckoutBlock, /persist-credentials:\s*false/);

  const appcastCurl = workflow.indexOf('"${BASE_URL}/appcast.xml" -o "$APPCAST"');
  const dmgCurl = workflow.indexOf('"${BASE_URL}/Portavoz-${VERSION}.dmg" -o "$DMG"');
  const appcastCurlStart = workflow.lastIndexOf('curl ', appcastCurl);
  const dmgCurlStart = workflow.lastIndexOf('curl ', dmgCurl);
  assert.notEqual(appcastCurlStart, -1);
  assert.notEqual(dmgCurlStart, -1);
  assert.ok(appcastCurlStart < appcastCurl && appcastCurl < dmgCurlStart, 'appcast curl block must precede DMG curl block');
  const appcastCurlBlock = workflow.slice(appcastCurlStart, dmgCurlStart);
  const verifyCall = workflow.indexOf('node scripts/verify_release_appcast.mjs');
  const dmgCurlBlock = workflow.slice(dmgCurlStart, verifyCall);
  for (const [label, block] of [['appcast curl', appcastCurlBlock], ['DMG curl', dmgCurlBlock]]) {
    assert.match(block, /--proto '=https'/, `${label} must pin --proto '=https'`);
    assert.match(block, /--proto-redir '=https'/, `${label} must pin --proto-redir '=https'`);
    assert.match(block, /--tlsv1\.2/, `${label} must require --tlsv1.2`);
    assert.match(block, /-fsSL/, `${label} must pass -fsSL`);
  }
  assert.match(
    appcastCurlBlock,
    new RegExp(`--max-filesize\\s+${MAXIMUM_APPCAST_BYTES}\\b`),
    'appcast curl must cap transfer at MAXIMUM_APPCAST_BYTES',
  );
  const caskFlag = workflow.indexOf('--cask', verifyCall);
  const publicKeyFlag = workflow.indexOf('--public-key assets/sparkle-public-key', verifyCall);
  const shaCall = workflow.indexOf('shasum -a 256 "$DMG"');
  const tapRepo = workflow.indexOf('repository: johnny4young/homebrew-tap');
  const tapKey = workflow.indexOf('ssh-key: ${{ secrets.TAP_DEPLOY_KEY }}');

  for (const [label, index] of [
    ['appcastCurl', appcastCurl],
    ['dmgCurl', dmgCurl],
    ['verifyCall', verifyCall],
    ['caskFlag', caskFlag],
    ['publicKeyFlag', publicKeyFlag],
    ['shaCall', shaCall],
    ['tapRepo', tapRepo],
    ['tapKey', tapKey],
  ]) {
    assert.notEqual(index, -1, `missing anchor: ${label}`);
  }
  assert.ok(appcastCurl < verifyCall, 'appcast download must precede verification');
  assert.ok(dmgCurl < verifyCall, 'DMG download must precede verification');
  assert.ok(verifyCall < caskFlag && caskFlag < shaCall, '--cask must be passed to verifier before hashing');
  assert.ok(verifyCall < publicKeyFlag && publicKeyFlag < shaCall, '--public-key must be passed to verifier before hashing');
  assert.ok(verifyCall < shaCall, 'verification must precede SHA-256 computation');
  assert.ok(shaCall < tapRepo, 'SHA-256 computation must precede tap checkout');
  assert.ok(tapRepo < tapKey, 'tap repository must precede deploy key reference');
});
