import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {X509Certificate} from 'node:crypto';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {test} from 'node:test';
import {rootCertificates} from 'node:tls';
import {checkSigningIdentity} from './verify_signing_identity.mjs';

// Synthetic leaves with the issuer names of Apple's two Developer ID authorities, valid for 100 years.
const g2 = fixture(
  'MIIBfjCCASYCAQEwCQYHKoZIzj0EATBeMS0wKwYDVQQDDCREZXZlbG9wZXIgSUQgQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkxCzAJBgNVBAsMAk' +
  'cyMRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzAgFw0yNjEyMjkyMzU5MDBaGA8yMTI2MTIwNTIzNTkwMFowOTE3MDUGA1UEAwwu' +
  'RGV2ZWxvcGVyIElEIEFwcGxpY2F0aW9uOiBGaXh0dXJlIChURUFNSUQxMjM0KTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABGEXFn5z4j3U1F' +
  'yeV0Q1R9asADzBlXoIo4pZ54AwKoTUaQypXhqEtpetZlca2sDpync7roYCi8z+J8cm1cpqFm0wCQYHKoZIzj0EAQNHADBEAiAXgQh47LQh1idK' +
  'DxmIHgOguTlwFY7NDKcW3J4aGdDVwgIgK6VUM5iyZ5F2Y9cF1ntex7c9ffMgOacRRVrt+da88ms=',
);
const legacy = fixture(
  'MIIBmjCCAUECAQEwCQYHKoZIzj0EATB5MS0wKwYDVQQDDCREZXZlbG9wZXIgSUQgQ2VydGlmaWNhdGlvbiBBdXRob3JpdHkxJjAkBgNVBAsMHU' +
  'FwcGxlIENlcnRpZmljYXRpb24gQXV0aG9yaXR5MRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzAgFw0yNjEyMjkyMzU5MDBaGA8y' +
  'MTI2MTIwNTIzNTkwMFowOTE3MDUGA1UEAwwuRGV2ZWxvcGVyIElEIEFwcGxpY2F0aW9uOiBGaXh0dXJlIChURUFNSUQxMjM0KTBZMBMGByqGSM' +
  '49AgEGCCqGSM49AwEHA0IABCCqPJvExcNOg0STUh+00oNkzRTzcG7w+w+RMgowAZqBAtW/x6oxy65LPTVKbAr0iOoBtBK+RxFgPd8f7DYL0/ww' +
  'CQYHKoZIzj0EAQNIADBFAiEA9K0WO28G7l8+dRoU196uwWWj5a83czUuesO79FXyhdYCIH0/7wNg2kxogfcm2nyKq8eGNS22u6uQn+xW5ZB4Dx' +
  '+i',
);
const makeApp = readFileSync(new URL('./make-app.sh', import.meta.url), 'utf8');

function fixture(base64) {
  const {raw, fingerprint, validToDate} = new X509Certificate(Buffer.from(base64, 'base64'));
  return {
    pem: `-----BEGIN CERTIFICATE-----\n${base64}\n-----END CERTIFICATE-----\n`,
    der: raw.toString('base64'),
    sha1: fingerprint.replaceAll(':', ''),
    validTo: validToDate.getTime(),
  };
}

const identities = (...certs) => certs
  .map((cert, index) => `  ${index + 1}) ${cert.sha1} "Developer ID Application: Fixture (TEAMID1234)"\n`)
  .join('') + `     ${certs.length} valid identities found\n`;
const profile = (...certs) => `<plist version="1.0"><dict><key>DeveloperCertificates</key><array>${
  certs.map(cert => `<data>${cert.der}</data>`).join('')}</array></dict></plist>`;

const check = (cert, overrides = {}) => checkSigningIdentity({
  identity: cert.sha1,
  validIdentities: identities(g2, legacy),
  certificates: g2.pem + legacy.pem,
  profile: profile(g2, legacy),
  ...overrides,
});

test('a G2 certificate that the profile authorizes passes without warnings', () => {
  assert.deepEqual(check(g2).warnings, []);
  assert.deepEqual(check(g2, {identity: g2.sha1.toLowerCase()}).warnings, []);
});

test('the original Developer ID authority needs the override and still warns', () => {
  assert.throws(() => check(legacy), /original Developer ID authority.*PORTAVOZ_ALLOW_LEGACY_SUB_CA=1/);
  assert.match(check(legacy, {allowLegacy: true}).warnings.join(), /replace it with one from the G2 Sub-CA/);
});

test('an expired certificate fails even with the override, and one near expiry warns', () => {
  const day = 86_400_000;
  for (const cert of [g2, legacy]) {
    assert.throws(() => check(cert, {allowLegacy: true, now: new Date(cert.validTo)}), /expired on/);
  }
  assert.match(check(g2, {now: new Date(g2.validTo - 29 * day)}).warnings.join(), /expires on/);
  assert.deepEqual(check(g2, {now: new Date(g2.validTo - 30 * day)}).warnings, []);
});

test('a certificate name is refused, because two certificates can share it', () => {
  assert.throws(() => check(g2, {
    identity: 'Developer ID Application: Fixture (TEAMID1234)', validIdentities: identities(g2),
  }), /pass the SHA-1/);
});

test('missing and empty input fails', () => {
  assert.throws(() => check(g2, {validIdentities: identities(legacy)}), /no valid code-signing identity/);
  assert.throws(() => check(g2, {validIdentities: ''}), /no valid code-signing identity/);
  assert.throws(() => check(g2, {certificates: ''}), /not in the keychain/);
  assert.throws(() => check(g2, {profile: ''}));
});

test('a certificate from any other issuer fails', () => {
  const [root] = rootCertificates;
  const {raw, fingerprint} = new X509Certificate(root);
  const other = {sha1: fingerprint.replaceAll(':', ''), der: raw.toString('base64')};
  assert.throws(() => check(other, {
    validIdentities: identities(other), certificates: root, profile: profile(other), allowLegacy: true,
  }), /not a Developer ID certificate/);
});

test('a profile that does not list the certificate fails', () => {
  assert.throws(() => check(g2, {profile: profile(legacy)}), /does not authorize/);
  assert.throws(() => check(g2, {profile: profile()}), /does not authorize/);
});

/** Runs make-app.sh up to the first build step, with a fake `security` that knows one identity. */
function preflight(cert, env = {}) {
  const end = makeApp.indexOf('# A release must ship the MLX metallib');
  assert.ok(end > 0 && end < makeApp.indexOf('swift build'), 'the preflight must end before the build');
  const dir = mkdtempSync(join(tmpdir(), 'signing-preflight-'));
  try {
    for (const [name, text] of Object.entries({
      'find-identity': identities(cert), 'find-certificate': cert.pem, cms: profile(cert),
    })) writeFileSync(join(dir, name), text);
    writeFileSync(join(dir, 'security'), `#!/bin/sh\ncat "${dir}/$1"\n`, {mode: 0o755});
    return spawnSync('/bin/bash', ['-c', `${makeApp.slice(0, end)}\necho ready`, 'scripts/make-app.sh', '--release'], {
      cwd: new URL('..', import.meta.url),
      encoding: 'utf8',
      env: {
        PATH: `${dir}:${process.env.PATH}`,
        PORTAVOZ_SIGN_IDENTITY: cert.sha1,
        PORTAVOZ_PROVISIONING_PROFILE: join(dir, 'cms'),
        ...env,
      },
    });
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('make-app.sh checks a public build before compiling, and leaves local builds alone', () => {
  const passed = preflight(g2);
  assert.equal(passed.status, 0, passed.stderr);
  assert.match(passed.stdout, /Signing identity OK[^]*ready/);

  const refused = preflight(legacy);
  assert.equal(refused.status, 1, refused.stderr);
  assert.doesNotMatch(refused.stdout, /ready/);
  const allowed = preflight(legacy, {PORTAVOZ_ALLOW_LEGACY_SUB_CA: '1'});
  assert.equal(allowed.status, 0, allowed.stderr);
  assert.match(allowed.stderr, /warning: /);

  assert.equal(preflight(legacy, {PORTAVOZ_PROVISIONING_PROFILE: ''}).status, 0);
  assert.equal(preflight(g2, {PORTAVOZ_PROVISIONING_PROFILE: '', PORTAVOZ_NOTARY_PROFILE: 'notary'}).status, 64);
});

test('the disk image asks for a secure timestamp explicitly', () => {
  const makeDmg = readFileSync(new URL('./make-dmg.sh', import.meta.url), 'utf8');
  assert.match(makeDmg, /codesign --force --timestamp --sign "\$PORTAVOZ_SIGN_IDENTITY" "\$DMG"/);
});

test('a Sparkle helper that cannot be signed stops the build before the framework is sealed', () => {
  const nested = ['/Versions/B/XPCServices/Downloader.xpc', '/Versions/B/XPCServices/Installer.xpc',
    '/Versions/B/Autoupdate', '/Versions/B/Updater.app', ''];
  assert.match(makeApp, /^set -euo pipefail$/m);
  // Exact lines: a redirect or `|| true` would hide a helper left with its upstream ad-hoc signature.
  assert.deepEqual(
    makeApp.split('\n').filter(line => line.startsWith('codesign ') && line.includes('Sparkle.framework')),
    nested.map(path => `codesign "\${SIGN_FLAGS[@]}" --sign "$SIGN_ID" "$APP/Contents/Frameworks/Sparkle.framework${path}"`),
  );
});
