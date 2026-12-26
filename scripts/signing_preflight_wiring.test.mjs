import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {test} from 'node:test';
import {fileURLToPath} from 'node:url';

import {
  LEGACY_ISSUER_RDNS,
  formatFindIdentityOutput,
  makeProvisioningProfilePlist,
  makeSyntheticCertificate,
} from './signing_test_fixture.mjs';
import {LEGACY_SUB_CA_NOT_AFTER} from './verify_signing_identity.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const MAKE_APP = readFileSync(join(ROOT, 'scripts', 'make-app.sh'), 'utf8');
const MAKE_DMG = readFileSync(join(ROOT, 'scripts', 'make-dmg.sh'), 'utf8');
const DAY_MS = 86_400_000;
const LEGACY_SUB_CA_CUTOFF_MS = LEGACY_SUB_CA_NOT_AFTER.getTime();

function daysFromNow(days) {
  return new Date(Date.now() + days * DAY_MS).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

function assertLegacyAllowedOrExpired(res, expectedMode, onAllowed = null, onExpired = null) {
  if (Date.now() < LEGACY_SUB_CA_CUTOFF_MS) {
    assert.equal(res.status, 0, res.stderr);
    assert.match(res.stdout, new RegExp(`mode=${expectedMode}`));
    assert.match(res.stderr, /legacy Developer ID Sub-CA/);
    if (onAllowed) onAllowed();
  } else {
    assert.equal(res.status, 1, res.stdout + res.stderr);
    assert.match(res.stderr, /legacy Developer ID Sub-CA.*expired on 2027-02-01T22:12:15\.000Z/);
    if (onExpired) onExpired();
  }
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'signing-preflight-wiring-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function makeExecutable(path, content) {
  writeFileSync(path, content, 'utf8');
  chmodSync(path, 0o755);
}

function installSecurityStub(binDir, {entries, certs, profileXmlByPath = {}, logPath = null}) {
  const dataDir = mkdtempSync(join(binDir, 'secdata-'));
  writeFileSync(join(dataDir, 'find-identity.txt'), formatFindIdentityOutput(entries), 'utf8');
  writeFileSync(join(dataDir, 'certs.pem'), certs.map(c => c.pem).join('\n'), 'utf8');
  writeFileSync(join(dataDir, 'profiles.json'), JSON.stringify(profileXmlByPath), 'utf8');
  makeExecutable(
    join(binDir, 'security'),
    `#!${process.execPath}
const fs = require('node:fs');
const path = require('node:path');
const args = process.argv.slice(2);
const logPath = ${JSON.stringify(logPath)};
if (logPath) fs.appendFileSync(logPath, JSON.stringify(args) + '\\n', 'utf8');
if (args[0] === 'find-identity') {
  process.stdout.write(fs.readFileSync(${JSON.stringify(join(dataDir, 'find-identity.txt'))}, 'utf8'));
} else if (args[0] === 'find-certificate') {
  process.stdout.write(fs.readFileSync(${JSON.stringify(join(dataDir, 'certs.pem'))}, 'utf8'));
} else if (args[0] === 'cms' && args[1] === '-D' && args[2] === '-i') {
  const map = JSON.parse(fs.readFileSync(${JSON.stringify(join(dataDir, 'profiles.json'))}, 'utf8'));
  const xml = map[args[3]];
  if (xml === undefined) {
    process.stderr.write('unknown profile: ' + args[3] + '\\n');
    process.exit(1);
  }
  process.stdout.write(xml);
} else {
  process.stderr.write('unexpected security args: ' + args.join(' ') + '\\n');
  process.exit(2);
}
`,
  );
}

function runMakeAppPreflight(binDir, extraEnv = {}) {
  const marker = '# A release must ship the MLX metallib';
  const end = MAKE_APP.indexOf(marker);
  assert.ok(end > 0, 'make-app.sh must retain the MLX preflight marker');
  const env = {...process.env};
  delete env.PORTAVOZ_SIGN_IDENTITY;
  delete env.PORTAVOZ_PROVISIONING_PROFILE;
  delete env.PORTAVOZ_REQUIRE_CLOUDKIT_PROFILE;
  delete env.PORTAVOZ_NOTARY_PROFILE;
  delete env.PORTAVOZ_ALLOW_LEGACY_SUB_CA;
  env.PATH = `${binDir}:${process.env.PATH}`;
  Object.assign(env, extraEnv);
  return spawnSync('/bin/bash', ['-c', `${MAKE_APP.slice(0, end)}\necho preflight-ok`, 'scripts/make-app.sh', '--release'], {
    cwd: ROOT,
    encoding: 'utf8',
    env,
  });
}

test('make-app.sh preflight handles ad-hoc, local, release, legacy override, and profile mismatch before build', () => {
  withTempDir(dir => {
    const binDir = join(dir, 'bin');
    mkdirSync(binDir, {recursive: true});
    const logPath = join(dir, 'security.log');
    const g2 = makeSyntheticCertificate({
      notBefore: daysFromNow(-10),
      notAfter: daysFromNow(365),
    });
    const legacy = makeSyntheticCertificate({
      issuer: LEGACY_ISSUER_RDNS,
      notBefore: daysFromNow(-10),
      notAfter: daysFromNow(365),
    });
    const matchingProfile = join(dir, 'matching.provisionprofile');
    const mismatchedProfile = join(dir, 'mismatched.provisionprofile');
    writeFileSync(matchingProfile, 'stub');
    writeFileSync(mismatchedProfile, 'stub');

    installSecurityStub(binDir, {
      entries: [
        {sha1: g2.sha1, name: g2.name},
        {sha1: legacy.sha1, name: legacy.name},
      ],
      certs: [g2, legacy],
      profileXmlByPath: {
        [matchingProfile]: makeProvisioningProfilePlist({developerCertificates: [g2, legacy]}),
        [mismatchedProfile]: makeProvisioningProfilePlist({developerCertificates: [legacy]}),
      },
      logPath,
    });

    // 1. Ad-hoc skips verify_signing_identity.mjs completely.
    const adHoc = runMakeAppPreflight(binDir, {});
    assert.equal(adHoc.status, 0, adHoc.stderr);
    assert.match(adHoc.stdout, /preflight-ok/);
    assert.equal(existsSync(logPath), false);

    // 2. Ordinary non-'-' identity runs --mode local (G2 passes cleanly; legacy warns before Sub-CA expiry, fails on/after).
    const localG2 = runMakeAppPreflight(binDir, {
      PORTAVOZ_SIGN_IDENTITY: g2.sha1,
    });
    assert.equal(localG2.status, 0, localG2.stderr);
    assert.match(localG2.stdout, /mode=local/);
    assert.match(localG2.stdout, /preflight-ok/);
    assert.equal(localG2.stderr, '');

    const localLegacy = runMakeAppPreflight(binDir, {
      PORTAVOZ_SIGN_IDENTITY: legacy.sha1,
    });
    assertLegacyAllowedOrExpired(localLegacy, 'local');

    // 3. PORTAVOZ_REQUIRE_CLOUDKIT_PROFILE=1 without profile exits 64 before verifier.
    const missingProfileReq = runMakeAppPreflight(binDir, {
      PORTAVOZ_SIGN_IDENTITY: g2.sha1,
      PORTAVOZ_REQUIRE_CLOUDKIT_PROFILE: '1',
    });
    assert.equal(missingProfileReq.status, 64);
    assert.match(missingProfileReq.stderr, /PORTAVOZ_PROVISIONING_PROFILE/);

    // 4. Release mode (triggered by profile or notary profile) rejects legacy without override, allows with override.
    for (const triggerEnv of [
      {PORTAVOZ_PROVISIONING_PROFILE: matchingProfile},
      {PORTAVOZ_REQUIRE_CLOUDKIT_PROFILE: '1', PORTAVOZ_PROVISIONING_PROFILE: matchingProfile},
      {PORTAVOZ_NOTARY_PROFILE: 'notary-fixture', PORTAVOZ_PROVISIONING_PROFILE: matchingProfile},
    ]) {
      const blocked = runMakeAppPreflight(binDir, {
        PORTAVOZ_SIGN_IDENTITY: legacy.sha1,
        ...triggerEnv,
      });
      assert.equal(blocked.status, 1, blocked.stdout + blocked.stderr);
      assert.match(blocked.stderr, /OU=Apple Certification Authority/);

      const allowed = runMakeAppPreflight(binDir, {
        PORTAVOZ_SIGN_IDENTITY: legacy.sha1,
        PORTAVOZ_ALLOW_LEGACY_SUB_CA: '1',
        ...triggerEnv,
      });
      assertLegacyAllowedOrExpired(allowed, 'release');
    }

    // 5. Mismatched provisioning profile DeveloperCertificates fails before MLX metallib / swift build.
    const mismatch = runMakeAppPreflight(binDir, {
      PORTAVOZ_SIGN_IDENTITY: g2.sha1,
      PORTAVOZ_PROVISIONING_PROFILE: mismatchedProfile,
    });
    assert.equal(mismatch.status, 1, mismatch.stdout + mismatch.stderr);
    assert.match(mismatch.stderr, /DeveloperCertificates/);
  });
});

function makeDmgFixture(root, {entries, certs, profileXmlByPath = {}}) {
  const repo = join(root, 'repo');
  const scripts = join(repo, 'scripts');
  const bin = join(root, 'bin');
  mkdirSync(scripts, {recursive: true});
  mkdirSync(bin, {recursive: true});

  for (const name of ['verify_signing_identity.mjs', 'entry_point.mjs', 'ui_host.mjs']) {
    copyFileSync(join(ROOT, 'scripts', name), join(scripts, name));
  }

  const plistBuddyPath = join(bin, 'PlistBuddy');
  makeExecutable(plistBuddyPath, '#!/bin/sh\necho 1.2.3\n');

  const parts = MAKE_DMG.split('/usr/libexec/PlistBuddy');
  assert.equal(parts.length, 2, 'make-dmg.sh must reference /usr/libexec/PlistBuddy exactly once');
  const patchedDmg = parts.join(plistBuddyPath);
  makeExecutable(join(scripts, 'make-dmg.sh'), patchedDmg);

  const log = join(root, 'calls.log');
  makeExecutable(
    join(scripts, 'make-app.sh'),
    `#!/bin/bash
set -euo pipefail
echo "make-app.sh $*" >> "${log}"
mkdir -p dist/Portavoz.app/Contents
printf '<plist/>' > dist/Portavoz.app/Contents/Info.plist
`,
  );
  makeExecutable(join(scripts, 'verify-cloudkit-capabilities.sh'), `#!/bin/sh\necho "verify-cloudkit $*" >> "${log}"\n`);
  makeExecutable(join(scripts, 'verify-distribution.sh'), `#!/bin/sh\necho "verify-distribution $*" >> "${log}"\n`);

  makeExecutable(join(bin, 'codesign'), `#!/bin/sh\necho "codesign $*" >> "${log}"\n`);
  makeExecutable(join(bin, 'xcrun'), `#!/bin/sh\necho "xcrun $*" >> "${log}"\n`);
  makeExecutable(join(bin, 'ditto'), `#!/bin/sh\necho "ditto $*" >> "${log}"\ntouch "$5"\n`);
  makeExecutable(join(bin, 'hdiutil'), `#!/bin/sh\necho "hdiutil $*" >> "${log}"\nwhile [ $# -gt 1 ]; do shift; done\ntouch "$1"\n`);
  makeExecutable(join(bin, 'shasum'), `#!/bin/sh\necho "0000000000000000000000000000000000000000  $3"\n`);

  installSecurityStub(bin, {entries, certs, profileXmlByPath});

  const baseEnv = {...process.env};
  delete baseEnv.PORTAVOZ_SIGN_IDENTITY;
  delete baseEnv.PORTAVOZ_NOTARY_PROFILE;
  delete baseEnv.PORTAVOZ_ALLOW_LEGACY_SUB_CA;
  delete baseEnv.PORTAVOZ_PROVISIONING_PROFILE;
  delete baseEnv.PORTAVOZ_REQUIRE_CLOUDKIT_PROFILE;
  baseEnv.PATH = `${bin}:${process.env.PATH}`;
  return {repo, log, baseEnv};
}

test('make-dmg.sh enforces preflight before build and signs DMG with --timestamp', () => {
  withTempDir(root => {
    const g2 = makeSyntheticCertificate({
      notBefore: daysFromNow(-10),
      notAfter: daysFromNow(365),
    });
    const legacy = makeSyntheticCertificate({
      issuer: LEGACY_ISSUER_RDNS,
      notBefore: daysFromNow(-10),
      notAfter: daysFromNow(365),
    });

    // 1. Rejected identity fails before make-app.sh and notarytool both with and without --skip-build.
    for (const args of [[], ['--skip-build']]) {
      const sub = mkdtempSync(join(root, 'reject-'));
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: legacy.sha1, name: legacy.name}],
        certs: [legacy],
      });
      if (args.includes('--skip-build')) {
        mkdirSync(join(repo, 'dist', 'Portavoz.app', 'Contents'), {recursive: true});
      }
      const res = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), args, {
        cwd: repo,
        encoding: 'utf8',
        env: {...baseEnv, PORTAVOZ_SIGN_IDENTITY: legacy.sha1, PORTAVOZ_NOTARY_PROFILE: 'notary-test'},
      });
      assert.equal(res.status, 1, res.stdout + res.stderr);
      assert.match(res.stderr, /OU=Apple Certification Authority/);
      assert.equal(existsSync(log), false, 'make-app.sh and notarytool must not run when preflight fails');
    }

    // 2. Signed non-notarized DMG runs --mode local and signs DMG with --timestamp (tested with G2 and legacy).
    {
      const sub = mkdtempSync(join(root, 'local-g2-'));
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: g2.sha1, name: g2.name}],
        certs: [g2],
      });
      const res = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), [], {
        cwd: repo,
        encoding: 'utf8',
        env: {...baseEnv, PORTAVOZ_SIGN_IDENTITY: g2.sha1},
      });
      assert.equal(res.status, 0, res.stderr);
      assert.match(res.stdout, /mode=local/);
      assert.equal(res.stderr, '');
      const calls = readFileSync(log, 'utf8');
      assert.match(calls, new RegExp(`codesign --force --timestamp --sign ${g2.sha1} dist/Portavoz-1\\.2\\.3\\.dmg`));
    }

    {
      const sub = mkdtempSync(join(root, 'local-'));
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: legacy.sha1, name: legacy.name}],
        certs: [legacy],
      });
      const res = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), [], {
        cwd: repo,
        encoding: 'utf8',
        env: {...baseEnv, PORTAVOZ_SIGN_IDENTITY: legacy.sha1},
      });
      assertLegacyAllowedOrExpired(
        res,
        'local',
        () => {
          const calls = readFileSync(log, 'utf8');
          assert.match(calls, new RegExp(`codesign --force --timestamp --sign ${legacy.sha1} dist/Portavoz-1\\.2\\.3\\.dmg`));
        },
        () => {
          assert.equal(existsSync(log), false, 'make-app.sh must not run when legacy Sub-CA is expired');
        },
      );
    }

    // 3. Notarized DMG runs --mode release, accepts G2, and forwards override only when set.
    {
      const sub = mkdtempSync(join(root, 'notarized-g2-'));
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [
          {sha1: g2.sha1, name: g2.name},
          {sha1: legacy.sha1, name: legacy.name},
        ],
        certs: [g2, legacy],
      });
      const res = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), [], {
        cwd: repo,
        encoding: 'utf8',
        env: {...baseEnv, PORTAVOZ_SIGN_IDENTITY: g2.sha1, PORTAVOZ_NOTARY_PROFILE: 'notary-test'},
      });
      assert.equal(res.status, 0, res.stderr);
      assert.match(res.stdout, /mode=release/);
      const calls = readFileSync(log, 'utf8');
      assert.match(calls, new RegExp(`codesign --force --timestamp --sign ${g2.sha1} dist/Portavoz-1\\.2\\.3\\.dmg`));
      assert.match(calls, /xcrun notarytool submit/);
    }

    {
      const sub = mkdtempSync(join(root, 'notarized-override-'));
      const {repo, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: legacy.sha1, name: legacy.name}],
        certs: [legacy],
      });
      const res = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), [], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: legacy.sha1,
          PORTAVOZ_NOTARY_PROFILE: 'notary-test',
          PORTAVOZ_ALLOW_LEGACY_SUB_CA: '1',
        },
      });
      assertLegacyAllowedOrExpired(res, 'release');
    }

    // 4. --skip-build + PORTAVOZ_NOTARY_PROFILE rejects mismatched profile before notarytool (explicit env or embedded).
    {
      const sub = mkdtempSync(join(root, 'skip-build-env-mismatch-'));
      const mismatchedProfile = join(sub, 'mismatched.provisionprofile');
      writeFileSync(mismatchedProfile, 'stub');
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: g2.sha1, name: g2.name}],
        certs: [g2],
        profileXmlByPath: {
          [mismatchedProfile]: makeProvisioningProfilePlist({developerCertificates: [legacy]}),
        },
      });
      mkdirSync(join(repo, 'dist', 'Portavoz.app', 'Contents'), {recursive: true});
      const res = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), ['--skip-build'], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: g2.sha1,
          PORTAVOZ_NOTARY_PROFILE: 'notary-test',
          PORTAVOZ_PROVISIONING_PROFILE: mismatchedProfile,
        },
      });
      assert.equal(res.status, 1, res.stdout + res.stderr);
      assert.match(res.stderr, /DeveloperCertificates/);
      assert.equal(existsSync(log), false, 'notarytool must not run when explicit profile mismatches');
    }

    {
      const sub = mkdtempSync(join(root, 'skip-build-embedded-mismatch-'));
      const embeddedRel = 'dist/Portavoz.app/Contents/embedded.provisionprofile';
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: g2.sha1, name: g2.name}],
        certs: [g2],
        profileXmlByPath: {
          [embeddedRel]: makeProvisioningProfilePlist({developerCertificates: [legacy]}),
        },
      });
      mkdirSync(join(repo, 'dist', 'Portavoz.app', 'Contents'), {recursive: true});
      writeFileSync(join(repo, embeddedRel), 'stub');
      const res = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), ['--skip-build'], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: g2.sha1,
          PORTAVOZ_NOTARY_PROFILE: 'notary-test',
        },
      });
      assert.equal(res.status, 1, res.stdout + res.stderr);
      assert.match(res.stderr, /DeveloperCertificates/);
      assert.equal(existsSync(log), false, 'notarytool must not run when embedded profile mismatches');
    }

    {
      const sub = mkdtempSync(join(root, 'skip-build-embedded-match-'));
      const embeddedRel = 'dist/Portavoz.app/Contents/embedded.provisionprofile';
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: g2.sha1, name: g2.name}],
        certs: [g2],
        profileXmlByPath: {
          [embeddedRel]: makeProvisioningProfilePlist({developerCertificates: [g2]}),
        },
      });
      mkdirSync(join(repo, 'dist', 'Portavoz.app', 'Contents'), {recursive: true});
      writeFileSync(join(repo, 'dist', 'Portavoz.app', 'Contents', 'Info.plist'), '<plist/>');
      writeFileSync(join(repo, embeddedRel), 'stub');
      const res = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), ['--skip-build'], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: g2.sha1,
          PORTAVOZ_NOTARY_PROFILE: 'notary-test',
        },
      });
      assert.equal(res.status, 0, res.stderr);
      assert.match(res.stdout, /mode=release/);
      assert.match(readFileSync(log, 'utf8'), /xcrun notarytool submit/);
    }

    // 4b. --skip-build prefers the shipped embedded.provisionprofile over PORTAVOZ_PROVISIONING_PROFILE.
    {
      const sub = mkdtempSync(join(root, 'skip-build-embedded-precedence-'));
      const validEnvProfile = join(sub, 'valid-env.provisionprofile');
      const embeddedRel = 'dist/Portavoz.app/Contents/embedded.provisionprofile';
      writeFileSync(validEnvProfile, 'stub');
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: g2.sha1, name: g2.name}],
        certs: [g2],
        profileXmlByPath: {
          [validEnvProfile]: makeProvisioningProfilePlist({developerCertificates: [g2]}),
          [embeddedRel]: makeProvisioningProfilePlist({developerCertificates: [legacy]}),
        },
      });
      mkdirSync(join(repo, 'dist', 'Portavoz.app', 'Contents'), {recursive: true});
      writeFileSync(join(repo, 'dist', 'Portavoz.app', 'Contents', 'Info.plist'), '<plist/>');
      writeFileSync(join(repo, embeddedRel), 'stub');
      const res = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), ['--skip-build'], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: g2.sha1,
          PORTAVOZ_NOTARY_PROFILE: 'notary-test',
          PORTAVOZ_PROVISIONING_PROFILE: validEnvProfile,
        },
      });
      assert.equal(res.status, 1, res.stdout + res.stderr);
      assert.match(res.stderr, /DeveloperCertificates/);
      assert.equal(existsSync(log), false, 'notarytool must not run when embedded profile mismatches despite matching env var');
    }

    // 4c. --skip-build with embedded.provisionprofile and no release env vars still promotes to --mode release.
    {
      const sub = mkdtempSync(join(root, 'skip-build-embedded-promotes-release-'));
      const embeddedRel = 'dist/Portavoz.app/Contents/embedded.provisionprofile';
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [
          {sha1: g2.sha1, name: g2.name},
          {sha1: legacy.sha1, name: legacy.name},
        ],
        certs: [g2, legacy],
        profileXmlByPath: {
          [embeddedRel]: makeProvisioningProfilePlist({developerCertificates: [g2, legacy]}),
        },
      });
      mkdirSync(join(repo, 'dist', 'Portavoz.app', 'Contents'), {recursive: true});
      writeFileSync(join(repo, 'dist', 'Portavoz.app', 'Contents', 'Info.plist'), '<plist/>');
      writeFileSync(join(repo, embeddedRel), 'stub');
      const blocked = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), ['--skip-build'], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: legacy.sha1,
        },
      });
      assert.equal(blocked.status, 1, blocked.stdout + blocked.stderr);
      assert.match(blocked.stderr, /OU=Apple Certification Authority/);
      assert.equal(existsSync(log), false, 'DMG packaging must not run when embedded profile triggers release mode and rejects legacy Sub-CA');

      const allowed = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), ['--skip-build'], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: g2.sha1,
        },
      });
      assert.equal(allowed.status, 0, allowed.stderr);
      assert.match(allowed.stdout, /mode=release/);
    }

    // 5. PORTAVOZ_PROVISIONING_PROFILE or PORTAVOZ_REQUIRE_CLOUDKIT_PROFILE=1 without notary profile still uses --mode release.
    {
      const sub = mkdtempSync(join(root, 'profile-without-notary-'));
      const matchingProfile = join(sub, 'matching.provisionprofile');
      writeFileSync(matchingProfile, 'stub');
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: legacy.sha1, name: legacy.name}],
        certs: [legacy],
        profileXmlByPath: {
          [matchingProfile]: makeProvisioningProfilePlist({developerCertificates: [legacy]}),
        },
      });
      const blocked = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), [], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: legacy.sha1,
          PORTAVOZ_PROVISIONING_PROFILE: matchingProfile,
        },
      });
      assert.equal(blocked.status, 1, blocked.stdout + blocked.stderr);
      assert.match(blocked.stderr, /OU=Apple Certification Authority/);
      assert.equal(existsSync(log), false, 'make-app.sh must not run when legacy cert is blocked in release mode');

      const allowed = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), [], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: legacy.sha1,
          PORTAVOZ_PROVISIONING_PROFILE: matchingProfile,
          PORTAVOZ_ALLOW_LEGACY_SUB_CA: '1',
        },
      });
      assertLegacyAllowedOrExpired(allowed, 'release');
    }

    {
      const sub = mkdtempSync(join(root, 'cloudkit-flag-without-notary-'));
      const {repo, log, baseEnv} = makeDmgFixture(sub, {
        entries: [{sha1: legacy.sha1, name: legacy.name}],
        certs: [legacy],
      });
      const blocked = spawnSync(join(repo, 'scripts', 'make-dmg.sh'), [], {
        cwd: repo,
        encoding: 'utf8',
        env: {
          ...baseEnv,
          PORTAVOZ_SIGN_IDENTITY: legacy.sha1,
          PORTAVOZ_REQUIRE_CLOUDKIT_PROFILE: '1',
        },
      });
      assert.equal(blocked.status, 1, blocked.stdout + blocked.stderr);
      assert.match(blocked.stderr, /OU=Apple Certification Authority/);
      assert.equal(existsSync(log), false);
    }
  });
});
