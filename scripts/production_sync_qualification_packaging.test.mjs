import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {basename, dirname, join, resolve} from 'node:path';
import {test} from 'node:test';
import {fileURLToPath} from 'node:url';
import {readInfoPlist} from './production_sync_qualification.mjs';
import {
  LEGACY_ISSUER_RDNS,
  formatFindIdentityOutput,
  makeProvisioningProfilePlist,
  makeSyntheticCertificate,
} from './signing_test_fixture.mjs';

const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const PACKAGER = join(REPOSITORY, 'scripts', 'make-production-sync-qualification-app.sh');
const DAY_MS = 86_400_000;

function daysFromNow(days) {
  return new Date(Date.now() + days * DAY_MS).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'prod-sync-packaging-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function makeExecutable(filePath, content) {
  writeFileSync(filePath, content, 'utf8');
  chmodSync(filePath, 0o755);
}

function makeFixture(root, {cert = null, profileCerts = null} = {}) {
  const repository = join(root, 'repository');
  const scripts = join(repository, 'scripts');
  const packaging = join(repository, 'packaging');
  const evidence = join(repository, 'docs', 'evidence');
  const tools = join(root, 'bin');
  mkdirSync(scripts, {recursive: true});
  mkdirSync(packaging, {recursive: true});
  mkdirSync(evidence, {recursive: true});
  mkdirSync(tools, {recursive: true});

  const copiedPackager = join(scripts, basename(PACKAGER));
  writeFileSync(copiedPackager, readFileSync(PACKAGER));
  chmodSync(copiedPackager, 0o755);
  for (const helper of ['entry_point.mjs', 'ui_host.mjs', 'verify_signing_identity.mjs']) {
    writeFileSync(join(scripts, helper), readFileSync(join(REPOSITORY, 'scripts', helper)));
  }
  writeFileSync(
    join(evidence, 'production-sync-qualification.json'),
    readFileSync(join(REPOSITORY, 'docs', 'evidence', 'production-sync-qualification.json')),
  );
  writeFileSync(join(packaging, 'portavoz.entitlements'), 'fixture\n', 'utf8');
  const profile = join(root, 'fixture.provisionprofile');
  writeFileSync(profile, Buffer.from('fixture'));
  writeFileSync(join(repository, '.gitignore'), 'dist/\nmake-app.log\ncodesign.log\nverify.log\n', 'utf8');

  const signingCert =
    cert ??
    makeSyntheticCertificate({
      notBefore: daysFromNow(-10),
      notAfter: daysFromNow(365),
    });
  const authorizedCerts = profileCerts ?? [signingCert];
  const findIdPath = join(root, 'find-identity.txt');
  const pemPath = join(root, 'certs.pem');
  const plistPath = join(root, 'profile.plist');
  writeFileSync(findIdPath, formatFindIdentityOutput([{sha1: signingCert.sha1, name: signingCert.name}]), 'utf8');
  writeFileSync(pemPath, signingCert.pem, 'utf8');
  writeFileSync(plistPath, makeProvisioningProfilePlist({developerCertificates: authorizedCerts}), 'utf8');
  makeExecutable(
    join(tools, 'security'),
    `#!/bin/sh
case "$1" in
  find-identity) cat "${findIdPath}" ;;
  find-certificate) cat "${pemPath}" ;;
  cms) cat "${plistPath}" ;;
  *) echo "unexpected security args: $*" >&2; exit 2 ;;
esac
`,
  );

  makeExecutable(
    join(scripts, 'make-app.sh'),
    `#!/bin/bash
set -euo pipefail
mkdir -p dist/Portavoz.app/Contents/Resources/en.lproj
mkdir -p dist/Portavoz.app/Contents/Resources/es.lproj
cat > dist/Portavoz.app/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.portavoz.mac</string>
  <key>CFBundleDisplayName</key><string>Portavoz</string>
  <key>CFBundleName</key><string>Portavoz</string>
  <key>CFBundleShortVersionString</key><string>$3</string>
  <key>CFBundleVersion</key><string>$5</string>
  <key>PortavozSourceCommit</key><string>$PORTAVOZ_RELEASE_COMMIT</string>
</dict></plist>
EOF
for locale in en es; do
  cat > "dist/Portavoz.app/Contents/Resources/$locale.lproj/InfoPlist.strings" <<'STRINGS'
"CFBundleDisplayName" = "Portavoz";
"CFBundleName" = "Portavoz";
STRINGS
done
cat > dist/.portavoz-production.entitlements <<'ENTITLEMENTS'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.application-identifier</key>
<string>TEAMID1234.app.portavoz.mac</string>
<key>com.apple.developer.team-identifier</key>
<string>TEAMID1234</string>
</dict></plist>
ENTITLEMENTS
printf '%s\\n' dist/.portavoz-production.entitlements > dist/.portavoz-sign-entitlements
printf '%s\\n' make-app > make-app.log
`,
  );

  makeExecutable(
    join(scripts, 'verify-cloudkit-capabilities.sh'),
    `#!/bin/sh\nprintf '%s\\n' "$1" >> verify.log\n`,
  );

  makeExecutable(
    join(tools, 'codesign'),
    `#!/bin/sh\nprintf '%s\\n' "$*" >> "$FIXTURE_REPOSITORY/codesign.log"\nexit "\${FIXTURE_CODESIGN_STATUS:-0}"\n`,
  );

  makeExecutable(
    join(tools, 'plutil'),
    `#!${process.execPath}
const fs = require('node:fs');
const path = require('node:path');
const args = process.argv.slice(2);
const log = path.join(process.env.FIXTURE_TOOL_LOG_ROOT, 'plutil.log');
fs.appendFileSync(log, JSON.stringify(args) + '\\n', 'utf8');

if (args[0] === '-replace') {
  if (args.length !== 5 || args[2] !== '-string') {
    process.stderr.write('unexpected plutil replacement arguments\\n');
    process.exit(1);
  }
  const key = args[1];
  const value = args[3];
  const filePath = args[4];
  let content = fs.readFileSync(filePath, 'utf8');
  const pattern = new RegExp('(<key>' + key + '</key>\\\\s*<string>)[^<]*(</string>)');
  if (!pattern.test(content)) {
    process.stderr.write('missing plist key: ' + key + '\\n');
    process.exit(1);
  }
  content = content.replace(pattern, '$1' + value + '$2');
  fs.writeFileSync(filePath, content, 'utf8');
} else if (args[0] === '-lint') {
  if (args.length !== 2) {
    process.stderr.write('unexpected plutil lint arguments\\n');
    process.exit(1);
  }
  const content = fs.readFileSync(args[1], 'utf8');
  for (const line of [
    '"CFBundleDisplayName" = "Portavoz Sync Qualification";',
    '"CFBundleName" = "Portavoz Sync Qualification";',
  ]) {
    if (!content.includes(line)) {
      process.stderr.write('localized display metadata was not rewritten\\n');
      process.exit(1);
    }
  }
} else {
  process.stderr.write('unexpected plutil operation\\n');
  process.exit(1);
}
`,
  );

  makeExecutable(
    join(tools, 'sed'),
    `#!${process.execPath}
const fs = require('node:fs');
const path = require('node:path');
const args = process.argv.slice(2);
const log = path.join(process.env.FIXTURE_TOOL_LOG_ROOT, 'sed.log');
fs.appendFileSync(log, JSON.stringify(args) + '\\n', 'utf8');

const expected = [
  '-i',
  '',
  '-e',
  's/^"CFBundleDisplayName" = ".*";$/"CFBundleDisplayName" = "Portavoz Sync Qualification";/',
  '-e',
  's/^"CFBundleName" = ".*";$/"CFBundleName" = "Portavoz Sync Qualification";/',
];
if (args.length !== 7 || expected.some((item, index) => args[index] !== item)) {
  process.stderr.write('unexpected sed arguments\\n');
  process.exit(1);
}
const filePath = args[6];
let content = fs.readFileSync(filePath, 'utf8');
const replacements = [
  ['"CFBundleDisplayName" = "Portavoz";', '"CFBundleDisplayName" = "Portavoz Sync Qualification";'],
  ['"CFBundleName" = "Portavoz";', '"CFBundleName" = "Portavoz Sync Qualification";'],
];
for (const [original, replacement] of replacements) {
  if (!content.includes(original)) {
    process.stderr.write('expected localized metadata was absent\\n');
    process.exit(1);
  }
  content = content.replaceAll(original, replacement);
}
fs.writeFileSync(filePath, content, 'utf8');
`,
  );

  const runGit = gitArgs => {
    const res = spawnSync('git', gitArgs, {cwd: repository, encoding: 'utf8'});
    assert.equal(res.status, 0, res.stderr);
    return res.stdout;
  };
  runGit(['init', '-q']);
  runGit(['config', 'user.name', 'Portavoz Fixture']);
  runGit(['config', 'user.email', 'fixture@example.invalid']);
  runGit(['add', '.']);
  runGit(['commit', '-qm', 'fixture']);
  const commit = runGit(['rev-parse', 'HEAD']).trim();

  const environment = {
    ...process.env,
    FIXTURE_REPOSITORY: repository,
    FIXTURE_TOOL_LOG_ROOT: root,
    PATH: `${tools}:${process.env.PATH}`,
    PORTAVOZ_RELEASE_VERSION: '1.0.0',
    PORTAVOZ_RELEASE_BUILD: '202608250001',
    PORTAVOZ_RELEASE_COMMIT: commit,
    PORTAVOZ_SIGN_IDENTITY: signingCert.sha1,
    PORTAVOZ_PROVISIONING_PROFILE: profile,
  };
  delete environment.PORTAVOZ_ALLOW_LEGACY_SUB_CA;
  return {repository, commit, environment};
}

test('builds exact identity bundle without installing or opening it', () => {
  withTempDir(root => {
    const {repository, commit, environment} = makeFixture(root);
    const result = spawnSync(join(repository, 'scripts', basename(PACKAGER)), [], {
      cwd: repository,
      encoding: 'utf8',
      env: environment,
    });

    assert.equal(result.status, 0, result.stderr);
    const output = join(repository, 'dist', 'Portavoz Sync Qualification.app');
    assert.equal(statSync(output).isDirectory(), true);
    const info = readInfoPlist(join(output, 'Contents', 'Info.plist'));
    assert.equal(info.CFBundleIdentifier, 'app.portavoz.mac');
    assert.equal(info.CFBundleDisplayName, 'Portavoz Sync Qualification');
    assert.equal(info.CFBundleShortVersionString, '1.0.0');
    assert.equal(info.CFBundleVersion, '202608250001');
    assert.equal(info.PortavozSourceCommit, commit);
    assert.deepEqual(
      readFileSync(join(output, 'Contents', 'Resources', 'production-sync-qualification.json')),
      readFileSync(join(repository, 'docs', 'evidence', 'production-sync-qualification.json')),
    );
    assert.ok(
      readFileSync(join(repository, 'codesign.log'), 'utf8').includes(
        '--entitlements dist/.portavoz-production.entitlements',
      ),
    );
    const verification = readFileSync(join(repository, 'verify.log'), 'utf8').trim().split('\n');
    assert.equal(verification.length, 1);
    assert.ok(verification[0].includes('.Portavoz-Sync-Qualification.'));

    const toolLogRoot = environment.FIXTURE_TOOL_LOG_ROOT;
    const plutilCalls = readFileSync(join(toolLogRoot, 'plutil.log'), 'utf8')
      .trim()
      .split('\n')
      .map(line => JSON.parse(line));
    assert.deepEqual(
      plutilCalls.slice(0, 2).map(call => call.slice(0, 4)),
      [
        ['-replace', 'CFBundleDisplayName', '-string', 'Portavoz Sync Qualification'],
        ['-replace', 'CFBundleName', '-string', 'Portavoz Sync Qualification'],
      ],
    );
    assert.deepEqual(plutilCalls.slice(2).map(call => call[0]), ['-lint', '-lint']);

    const sedCalls = readFileSync(join(toolLogRoot, 'sed.log'), 'utf8')
      .trim()
      .split('\n')
      .map(line => JSON.parse(line));
    assert.equal(sedCalls.length, 2);
    assert.deepEqual(sedCalls.map(call => call.slice(0, 3)), [['-i', '', '-e'], ['-i', '', '-e']]);
    for (const [index, locale] of ['en', 'es'].entries()) {
      assert.ok(sedCalls[index].at(-1).endsWith(`/${locale}.lproj/InfoPlist.strings`));
      const localized = readFileSync(
        join(output, 'Contents', 'Resources', `${locale}.lproj`, 'InfoPlist.strings'),
        'utf8',
      );
      assert.ok(localized.includes('"CFBundleDisplayName" = "Portavoz Sync Qualification";'));
      assert.ok(localized.includes('"CFBundleName" = "Portavoz Sync Qualification";'));
    }

    const source = readFileSync(PACKAGER, 'utf8');
    assert.ok(!source.includes('/Applications/'));
    assert.ok(!source.includes('lsregister'));
    assert.ok(!source.includes('open "$OUTPUT"'));
  });
});

test('rejects adjacent source commit before building', () => {
  withTempDir(root => {
    const {repository, environment} = makeFixture(root);
    environment.PORTAVOZ_RELEASE_COMMIT = '0'.repeat(40);
    const result = spawnSync(join(repository, 'scripts', basename(PACKAGER)), [], {
      cwd: repository,
      encoding: 'utf8',
      env: environment,
    });

    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /does not match HEAD at preflight/);
    assert.equal(existsSync(join(repository, 'make-app.log')), false);
  });
});

test('failed final signature leaves no qualification bundle', () => {
  withTempDir(root => {
    const {repository, environment} = makeFixture(root);
    environment.FIXTURE_CODESIGN_STATUS = '1';
    const result = spawnSync(join(repository, 'scripts', basename(PACKAGER)), [], {
      cwd: repository,
      encoding: 'utf8',
      env: environment,
    });

    assert.notEqual(result.status, 0);
    assert.equal(existsSync(join(repository, 'dist', 'Portavoz Sync Qualification.app')), false);
    assert.deepEqual(
      readdirSync(join(repository, 'dist')).filter(entry => entry.startsWith('.Portavoz-Sync-Qualification.')),
      [],
    );
    assert.equal(existsSync(join(repository, 'verify.log')), false);
  });
});

test('dev install rejects production profile before building', () => {
  const result = spawnSync(
    'make',
    ['install', 'PORTAVOZ_PROVISIONING_PROFILE=/private/tmp/fixture.provisionprofile'],
    {cwd: REPOSITORY, encoding: 'utf8'},
  );
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /cannot mutate a production-profile app/);
  assert.ok(!(result.stdout + result.stderr).includes('Building portavoz-app'));
});

test('rejects expired cert, legacy Sub-CA cert, and profile signer mismatch before building', () => {
  const expired = makeSyntheticCertificate({
    notBefore: daysFromNow(-60),
    notAfter: daysFromNow(-1),
  });
  const legacy = makeSyntheticCertificate({
    issuer: LEGACY_ISSUER_RDNS,
    notBefore: daysFromNow(-10),
    notAfter: daysFromNow(365),
  });
  const g2 = makeSyntheticCertificate({
    notBefore: daysFromNow(-10),
    notAfter: daysFromNow(365),
  });

  for (const [label, options, pattern] of [
    ['expired', {cert: expired}, /expired on/],
    ['legacy Sub-CA', {cert: legacy}, /OU=Apple Certification Authority/],
    ['profile mismatch', {cert: g2, profileCerts: [legacy]}, /DeveloperCertificates/],
  ]) {
    withTempDir(root => {
      const {repository, environment} = makeFixture(root, options);
      const result = spawnSync(join(repository, 'scripts', basename(PACKAGER)), [], {
        cwd: repository,
        encoding: 'utf8',
        env: environment,
      });
      assert.equal(result.status, 1, `${label}: ${result.stdout}${result.stderr}`);
      assert.match(result.stderr, pattern, label);
      assert.equal(existsSync(join(repository, 'make-app.log')), false, `${label}: make-app.sh must not run`);
    });
  }
});
