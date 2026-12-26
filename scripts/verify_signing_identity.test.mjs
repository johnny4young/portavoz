import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {chmodSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {test} from 'node:test';
import {fileURLToPath} from 'node:url';

import {
  G2_ISSUER_RDNS,
  LEGACY_ISSUER_RDNS,
  WWDR_ISSUER_RDNS,
  formatFindIdentityOutput,
  makeProvisioningProfilePlist,
  makeSyntheticCertificate,
} from './signing_test_fixture.mjs';
import {
  SigningIdentityError,
  classifyIssuer,
  extractCertificateBySha1,
  extractProfileCertificateSha1s,
  parseArgs,
  parseDistinguishedName,
  parseFindIdentityOutput,
  resolveIdentityEntry,
  validateSigningCertificate,
  verifySigningIdentity,
} from './verify_signing_identity.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'verify_signing_identity.mjs');
const FIXED_NOW = new Date('2026-12-26T00:00:00Z');

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'verify-signing-identity-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function makeMockSecurity({entries, certs, profileXmlByPath = {}}) {
  const findIdentityOut = formatFindIdentityOutput(entries);
  const pemStream = certs.map(cert => cert.pem).join('\n');
  return args => {
    if (args[0] === 'find-identity') return findIdentityOut;
    if (args[0] === 'find-certificate') return pemStream;
    if (args[0] === 'cms' && args[1] === '-D' && args[2] === '-i') {
      const xml = profileXmlByPath[args[3]];
      if (xml === undefined) throw new Error(`unexpected profile path: ${args[3]}`);
      return xml;
    }
    throw new Error(`unexpected security invocation: ${args.join(' ')}`);
  };
}

test('accepts valid G2 Developer ID Application certificate by SHA-1 and by CN with zero warnings', () => {
  const g2 = makeSyntheticCertificate({
    notBefore: '2026-01-01T00:00:00Z',
    notAfter: '2027-06-01T00:00:00Z',
  });
  const execSecurity = makeMockSecurity({
    entries: [{sha1: g2.sha1, name: g2.name}],
    certs: [g2],
  });

  for (const identity of [g2.sha1, g2.sha1.toLowerCase(), g2.name]) {
    const result = verifySigningIdentity({identity, mode: 'release', now: FIXED_NOW, execSecurity});
    assert.equal(result.sha1, g2.sha1);
    assert.equal(result.subjectCN, g2.name);
    assert.equal(result.issuerKind, 'developer-id-g2');
    assert.equal(result.issuerOU, 'G2');
    assert.deepEqual(result.warnings, []);
  }
});

test('emits expiry warning when valid G2 cert has fewer than 30 days left and checks exact 30-day boundary', () => {
  const expiringSoon = makeSyntheticCertificate({
    notBefore: '2026-01-01T00:00:00Z',
    notAfter: '2027-01-10T00:00:00Z',
  });
  const execSoon = makeMockSecurity({
    entries: [{sha1: expiringSoon.sha1, name: expiringSoon.name}],
    certs: [expiringSoon],
  });
  const soonResult = verifySigningIdentity({identity: expiringSoon.sha1, mode: 'release', now: FIXED_NOW, execSecurity: execSoon});
  assert.equal(soonResult.warnings.length, 1);
  assert.match(soonResult.warnings[0], /expires in 15 day\(s\)/);
  assert.match(soonResult.warnings[0], /2027-01-10T00:00:00\.000Z/);

  // Exact 30-day boundary: == 30 days emits no warning; 1 second under 30 days warns.
  const boundaryCert = makeSyntheticCertificate({
    notBefore: '2026-01-01T00:00:00Z',
    notAfter: '2027-01-25T00:00:00Z',
  });
  const execBoundary = makeMockSecurity({
    entries: [{sha1: boundaryCert.sha1, name: boundaryCert.name}],
    certs: [boundaryCert],
  });
  const atExact30 = verifySigningIdentity({
    identity: boundaryCert.sha1,
    mode: 'release',
    now: new Date('2026-12-26T00:00:00Z'),
    execSecurity: execBoundary,
  });
  assert.deepEqual(atExact30.warnings, []);

  const under30 = verifySigningIdentity({
    identity: boundaryCert.sha1,
    mode: 'release',
    now: new Date('2026-12-26T00:00:01Z'),
    execSecurity: execBoundary,
  });
  assert.equal(under30.warnings.length, 1);
  assert.match(under30.warnings[0], /expires in 29 day\(s\)/);
});

test('fails closed on expired and not-yet-valid G2 certificates', () => {
  const expired = makeSyntheticCertificate({
    notBefore: '2025-01-01T00:00:00Z',
    notAfter: '2026-12-26T00:00:00Z',
  });
  assert.throws(
    () =>
      verifySigningIdentity({
        identity: expired.sha1,
        mode: 'release',
        now: FIXED_NOW,
        execSecurity: makeMockSecurity({
          entries: [{sha1: expired.sha1, name: expired.name, status: 'CSSMERR_TP_CERT_EXPIRED'}],
          certs: [expired],
        }),
      }),
    error => error instanceof SigningIdentityError && error.exitCode === 1 && /expired on 2026-12-26T00:00:00\.000Z/.test(error.message),
  );

  const future = makeSyntheticCertificate({
    notBefore: '2027-01-01T00:00:00Z',
    notAfter: '2028-01-01T00:00:00Z',
  });
  assert.throws(
    () =>
      verifySigningIdentity({
        identity: future.sha1,
        mode: 'release',
        now: FIXED_NOW,
        execSecurity: makeMockSecurity({
          entries: [{sha1: future.sha1, name: future.name}],
          certs: [future],
        }),
      }),
    error => error instanceof SigningIdentityError && error.exitCode === 1 && /not valid until 2027-01-01T00:00:00\.000Z/.test(error.message),
  );
});

test('handles legacy Sub-CA in release mode: fails by default, allows unexpired with override, still rejects expired', () => {
  const legacy = makeSyntheticCertificate({
    issuer: LEGACY_ISSUER_RDNS,
    notBefore: '2026-05-12T03:24:42Z',
    notAfter: '2027-02-01T22:12:15Z',
  });
  const execSecurity = makeMockSecurity({
    entries: [{sha1: legacy.sha1, name: legacy.name}],
    certs: [legacy],
  });

  assert.throws(
    () => verifySigningIdentity({identity: legacy.sha1, mode: 'release', now: FIXED_NOW, execSecurity}),
    error =>
      error instanceof SigningIdentityError
      && error.exitCode === 1
      && /OU=Apple Certification Authority/.test(error.message)
      && /OU=G2/.test(error.message)
      && /2027-02-01/.test(error.message),
  );

  const overridden = verifySigningIdentity({
    identity: legacy.sha1,
    mode: 'release',
    allowLegacySubCa: true,
    now: FIXED_NOW,
    execSecurity,
  });
  assert.equal(overridden.issuerKind, 'developer-id-legacy');
  assert.ok(overridden.warnings.some(warning => /legacy Developer ID Sub-CA/.test(warning)));

  assert.throws(
    () =>
      verifySigningIdentity({
        identity: legacy.sha1,
        mode: 'release',
        allowLegacySubCa: true,
        now: new Date('2027-02-01T22:12:15Z'),
        execSecurity,
      }),
    error => error instanceof SigningIdentityError && error.exitCode === 1 && /expired on 2027-02-01T22:12:15\.000Z/.test(error.message),
  );
});

test('rejects non-Developer-ID certs in release mode even with --allow-legacy-sub-ca', () => {
  const devCert = makeSyntheticCertificate({
    subject: [
      ['CN', 'Apple Development: Fixture (TEAMID1234)'],
      ['OU', 'TEAMID1234'],
      ['O', 'Fixture'],
      ['C', 'US'],
    ],
    issuer: WWDR_ISSUER_RDNS,
  });
  const execSecurity = makeMockSecurity({
    entries: [{sha1: devCert.sha1, name: devCert.name}],
    certs: [devCert],
  });

  for (const allowLegacySubCa of [false, true]) {
    assert.throws(
      () => verifySigningIdentity({identity: devCert.sha1, mode: 'release', allowLegacySubCa, now: FIXED_NOW, execSecurity}),
      error => error instanceof SigningIdentityError && error.exitCode === 1,
    );
  }
});

test('rejects spoofed issuer DNs including substring, wrong org, duplicate RDN, and extra RDN', () => {
  const spoofedIssuers = [
    [
      ['CN', 'Fake OU=G2'],
      ['OU', 'G2'],
      ['O', 'Apple Inc.'],
      ['C', 'US'],
    ],
    [
      ['CN', 'Developer ID Certification Authority'],
      ['OU', 'G20'],
      ['O', 'Apple Inc.'],
      ['C', 'US'],
    ],
    [
      ['CN', 'Developer ID Certification Authority'],
      ['OU', 'G2'],
      ['O', 'Evil Inc.'],
      ['C', 'US'],
    ],
    [
      ['CN', 'Developer ID Certification Authority'],
      ['OU', 'Evil'],
      ['OU', 'G2'],
      ['O', 'Apple Inc.'],
      ['C', 'US'],
    ],
    [
      ['CN', 'Developer ID Certification Authority'],
      ['OU', 'G2'],
      ['O', 'Apple Inc.'],
      ['C', 'US'],
      ['L', 'Cupertino'],
    ],
  ];

  for (const issuer of spoofedIssuers) {
    const spoofed = makeSyntheticCertificate({issuer});
    assert.equal(classifyIssuer(parseDistinguishedName(spoofed.cert.issuer)), 'other');
    const execSecurity = makeMockSecurity({
      entries: [{sha1: spoofed.sha1, name: spoofed.name}],
      certs: [spoofed],
    });
    for (const allowLegacySubCa of [false, true]) {
      assert.throws(
        () => verifySigningIdentity({identity: spoofed.sha1, mode: 'release', allowLegacySubCa, now: FIXED_NOW, execSecurity}),
        error => error instanceof SigningIdentityError && error.exitCode === 1,
      );
    }
  }
});

test('rejects Developer ID Installer certificate issued by G2 when Developer ID Application is required', () => {
  const installer = makeSyntheticCertificate({
    subject: [
      ['CN', 'Developer ID Installer: Fixture (TEAMID1234)'],
      ['OU', 'TEAMID1234'],
      ['O', 'Fixture'],
      ['C', 'US'],
    ],
    issuer: G2_ISSUER_RDNS,
  });
  const execSecurity = makeMockSecurity({
    entries: [{sha1: installer.sha1, name: installer.name}],
    certs: [installer],
  });
  assert.throws(
    () => verifySigningIdentity({identity: installer.sha1, mode: 'release', now: FIXED_NOW, execSecurity}),
    error => error instanceof SigningIdentityError && error.exitCode === 1 && /Developer ID Application/.test(error.message),
  );
});

test('handles ambiguous identities by name, disambiguates by SHA-1, deduplicates same SHA-1 across keychains, and rejects missing identity', () => {
  const certA = makeSyntheticCertificate();
  const certB = makeSyntheticCertificate();
  const execAmbiguous = makeMockSecurity({
    entries: [
      {sha1: certA.sha1, name: certA.name},
      {sha1: certB.sha1, name: certB.name},
    ],
    certs: [certA, certB],
  });

  assert.throws(
    () => verifySigningIdentity({identity: certA.name, mode: 'release', now: FIXED_NOW, execSecurity: execAmbiguous}),
    error => error instanceof SigningIdentityError && error.exitCode === 1 && /ambiguous/.test(error.message) && /40-character SHA-1/.test(error.message),
  );

  const disambiguated = verifySigningIdentity({identity: certB.sha1, mode: 'release', now: FIXED_NOW, execSecurity: execAmbiguous});
  assert.equal(disambiguated.sha1, certB.sha1);

  const execDuplicate = makeMockSecurity({
    entries: [
      {sha1: certA.sha1, name: certA.name},
      {sha1: certA.sha1, name: certA.name},
    ],
    certs: [certA],
  });
  const deduped = verifySigningIdentity({identity: certA.name, mode: 'release', now: FIXED_NOW, execSecurity: execDuplicate});
  assert.equal(deduped.sha1, certA.sha1);

  assert.throws(
    () => verifySigningIdentity({identity: 'F'.repeat(40), mode: 'release', now: FIXED_NOW, execSecurity: execDuplicate}),
    error => error instanceof SigningIdentityError && error.exitCode === 1 && /not found/.test(error.message),
  );
});

test('rejects revoked or untrusted unexpired certificates with G2 intermediate hint on trust error', () => {
  const cert = makeSyntheticCertificate();
  assert.throws(
    () =>
      verifySigningIdentity({
        identity: cert.sha1,
        mode: 'release',
        now: FIXED_NOW,
        execSecurity: makeMockSecurity({
          entries: [{sha1: cert.sha1, name: cert.name, status: 'CSSMERR_TP_CERT_REVOKED'}],
          certs: [cert],
        }),
      }),
    error => error instanceof SigningIdentityError && error.exitCode === 1 && /CSSMERR_TP_CERT_REVOKED/.test(error.message),
  );

  assert.throws(
    () =>
      verifySigningIdentity({
        identity: cert.sha1,
        mode: 'release',
        now: FIXED_NOW,
        execSecurity: makeMockSecurity({
          entries: [{sha1: cert.sha1, name: cert.name, status: 'CSSMERR_TP_NOT_TRUSTED'}],
          certs: [cert],
        }),
      }),
    error =>
      error instanceof SigningIdentityError
      && error.exitCode === 1
      && /CSSMERR_TP_NOT_TRUSTED/.test(error.message)
      && /G2/.test(error.message),
  );
});

test('rejects invalid CLI arguments with exit code 64', () => {
  const invalidArgLists = [
    [],
    ['--identity', ''],
    ['--identity', '-'],
    ['--identity', '  ABC  '],
    ['--identity', 'A'.repeat(40), '--now', 'not-a-date'],
    ['--identity', 'A'.repeat(40), '--now', '2026-02-30T00:00:00Z'],
    ['--identity', 'A'.repeat(40), '--warn-days', 'NaN'],
    ['--identity', 'A'.repeat(40), '--warn-days', '-1'],
    ['--identity', 'A'.repeat(40), '--mode', 'staging'],
    ['--identity', 'A'.repeat(40), '--unknown-flag'],
  ];

  for (const argv of invalidArgLists) {
    assert.throws(
      () => parseArgs(argv),
      error => error instanceof SigningIdentityError && error.exitCode === 64,
      `expected exit 64 for ${JSON.stringify(argv)}`,
    );
  }
});

test('local mode accepts Apple Development, warns on unexpired legacy Sub-CA, and still rejects expired/ambiguous/missing', () => {
  const devCert = makeSyntheticCertificate({
    subject: [
      ['CN', 'Apple Development: Fixture (TEAMID1234)'],
      ['OU', 'TEAMID1234'],
      ['O', 'Fixture'],
      ['C', 'US'],
    ],
    issuer: WWDR_ISSUER_RDNS,
  });
  const devResult = verifySigningIdentity({
    identity: devCert.sha1,
    mode: 'local',
    now: FIXED_NOW,
    execSecurity: makeMockSecurity({entries: [{sha1: devCert.sha1, name: devCert.name}], certs: [devCert]}),
  });
  assert.deepEqual(devResult.warnings, []);

  const legacy = makeSyntheticCertificate({
    issuer: LEGACY_ISSUER_RDNS,
    notBefore: '2026-05-12T03:24:42Z',
    notAfter: '2027-02-01T22:12:15Z',
  });
  const legacyResult = verifySigningIdentity({
    identity: legacy.sha1,
    mode: 'local',
    now: FIXED_NOW,
    execSecurity: makeMockSecurity({entries: [{sha1: legacy.sha1, name: legacy.name}], certs: [legacy]}),
  });
  assert.ok(legacyResult.warnings.some(warning => /legacy Developer ID Sub-CA/.test(warning)));

  assert.throws(
    () =>
      verifySigningIdentity({
        identity: legacy.sha1,
        mode: 'local',
        now: new Date('2027-02-01T22:12:15Z'),
        execSecurity: makeMockSecurity({entries: [{sha1: legacy.sha1, name: legacy.name}], certs: [legacy]}),
      }),
    error => error instanceof SigningIdentityError && error.exitCode === 1,
  );

  const dupA = makeSyntheticCertificate();
  const dupB = makeSyntheticCertificate();
  assert.throws(
    () =>
      verifySigningIdentity({
        identity: dupA.name,
        mode: 'local',
        now: FIXED_NOW,
        execSecurity: makeMockSecurity({
          entries: [
            {sha1: dupA.sha1, name: dupA.name},
            {sha1: dupB.sha1, name: dupB.name},
          ],
          certs: [dupA, dupB],
        }),
      }),
    error => error instanceof SigningIdentityError && error.exitCode === 1 && /ambiguous/.test(error.message),
  );
});

test('validates provisioning profile DeveloperCertificates authorization, missing profile (66), and malformed profile (1)', () => {
  withTempDir(dir => {
    const g2 = makeSyntheticCertificate();
    const legacy = makeSyntheticCertificate({issuer: LEGACY_ISSUER_RDNS});
    const matchingProfile = join(dir, 'matching.provisionprofile');
    const mismatchedProfile = join(dir, 'mismatched.provisionprofile');
    const malformedProfile = join(dir, 'malformed.provisionprofile');
    const missingProfile = join(dir, 'missing.provisionprofile');
    writeFileSync(matchingProfile, 'stub');
    writeFileSync(mismatchedProfile, 'stub');
    writeFileSync(malformedProfile, 'stub');

    const execSecurity = makeMockSecurity({
      entries: [{sha1: g2.sha1, name: g2.name}],
      certs: [g2],
      profileXmlByPath: {
        [matchingProfile]: makeProvisioningProfilePlist({developerCertificates: [g2]}),
        [mismatchedProfile]: makeProvisioningProfilePlist({developerCertificates: [legacy]}),
        [malformedProfile]: '<plist version="1.0"><dict><key>DeveloperCertificates</key><array/></dict></plist>',
      },
    });

    const ok = verifySigningIdentity({
      identity: g2.sha1,
      mode: 'release',
      provisioningProfile: matchingProfile,
      now: FIXED_NOW,
      execSecurity,
    });
    assert.equal(ok.sha1, g2.sha1);

    assert.throws(
      () =>
        verifySigningIdentity({
          identity: g2.sha1,
          mode: 'release',
          provisioningProfile: mismatchedProfile,
          now: FIXED_NOW,
          execSecurity,
        }),
      error => error instanceof SigningIdentityError && error.exitCode === 1 && /DeveloperCertificates/.test(error.message),
    );

    assert.throws(
      () =>
        verifySigningIdentity({
          identity: g2.sha1,
          mode: 'release',
          provisioningProfile: missingProfile,
          now: FIXED_NOW,
          execSecurity,
        }),
      error => error instanceof SigningIdentityError && error.exitCode === 66,
    );

    assert.throws(
      () =>
        verifySigningIdentity({
          identity: g2.sha1,
          mode: 'release',
          provisioningProfile: malformedProfile,
          now: FIXED_NOW,
          execSecurity,
        }),
      error => error instanceof SigningIdentityError && error.exitCode === 1,
    );
  });
});

test('CLI end-to-end executes with fake security binary on PATH', () => {
  withTempDir(dir => {
    const g2 = makeSyntheticCertificate({
      notBefore: '2026-01-01T00:00:00Z',
      notAfter: '2027-06-01T00:00:00Z',
    });
    const profilePath = join(dir, 'Portavoz.provisionprofile');
    const plistPath = join(dir, 'profile.plist');
    const findIdPath = join(dir, 'find-identity.txt');
    const pemPath = join(dir, 'certs.pem');
    writeFileSync(profilePath, 'cms-stub');
    writeFileSync(plistPath, makeProvisioningProfilePlist({developerCertificates: [g2]}));
    writeFileSync(findIdPath, formatFindIdentityOutput([{sha1: g2.sha1, name: g2.name}]));
    writeFileSync(pemPath, g2.pem);

    const securityStub = join(dir, 'security');
    writeFileSync(
      securityStub,
      `#!/bin/sh
case "$1" in
  find-identity) cat "${findIdPath}" ;;
  find-certificate) cat "${pemPath}" ;;
  cms) cat "${plistPath}" ;;
  *) echo "unexpected security args: $*" >&2; exit 2 ;;
esac
`,
      'utf8',
    );
    chmodSync(securityStub, 0o755);

    const result = spawnSync(
      process.execPath,
      [
        SCRIPT,
        '--identity',
        g2.sha1,
        '--mode',
        'release',
        '--provisioning-profile',
        profilePath,
        '--now',
        '2026-12-26T00:00:00Z',
      ],
      {
        encoding: 'utf8',
        env: {...process.env, PATH: `${dir}:${process.env.PATH}`},
      },
    );

    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stderr, '');
    assert.match(result.stdout, new RegExp(g2.sha1));
    assert.match(result.stdout, /OU=G2/);
    assert.match(result.stdout, /2027-06-01T00:00:00\.000Z/);
  });
});

test('pure helpers parse DNs, find-identity output, certificate streams, and profile certificates directly', () => {
  const g2 = makeSyntheticCertificate();
  const dn = parseDistinguishedName('CN=Developer ID Certification Authority\nOU=G2\nO=Apple Inc.\nC=US');
  assert.equal(classifyIssuer(dn), 'developer-id-g2');

  const parsed = parseFindIdentityOutput(formatFindIdentityOutput([{sha1: g2.sha1, name: g2.name}]));
  const entry = resolveIdentityEntry(g2.sha1, parsed);
  assert.equal(entry.isValid, true);
  assert.equal(extractCertificateBySha1(g2.pem, g2.sha1).fingerprint, g2.cert.fingerprint);

  const sha1s = extractProfileCertificateSha1s(makeProvisioningProfilePlist({developerCertificates: [g2]}));
  assert.equal(sha1s.has(g2.sha1), true);
  assert.equal(
    validateSigningCertificate({entry, cert: g2.cert, now: FIXED_NOW, profileCertificateSha1s: sha1s}).sha1,
    g2.sha1,
  );
});

test('enforces provisioning profile ExpirationDate (fail closed on expired/missing/invalid, warn within warnDays)', () => {
  withTempDir(dir => {
    const g2 = makeSyntheticCertificate({
      notBefore: '2026-01-01T00:00:00Z',
      notAfter: '2031-01-01T00:00:00Z',
    });
    const expiredProfile = join(dir, 'expired.provisionprofile');
    const boundaryExpiredProfile = join(dir, 'boundary-expired.provisionprofile');
    const soonProfile = join(dir, 'soon.provisionprofile');
    const boundaryOkProfile = join(dir, 'boundary-ok.provisionprofile');
    const missingDateProfile = join(dir, 'missing-date.provisionprofile');
    const invalidDateProfile = join(dir, 'invalid-date.provisionprofile');
    for (const p of [
      expiredProfile,
      boundaryExpiredProfile,
      soonProfile,
      boundaryOkProfile,
      missingDateProfile,
      invalidDateProfile,
    ]) {
      writeFileSync(p, 'stub');
    }

    const baseCertTag = `<data>${g2.der.toString('base64')}</data>`;
    const execSecurity = makeMockSecurity({
      entries: [{sha1: g2.sha1, name: g2.name}],
      certs: [g2],
      profileXmlByPath: {
        [expiredProfile]: makeProvisioningProfilePlist({
          developerCertificates: [g2],
          expirationDate: '2026-12-01T00:00:00Z',
        }),
        [boundaryExpiredProfile]: makeProvisioningProfilePlist({
          developerCertificates: [g2],
          expirationDate: '2026-12-26T00:00:00Z',
        }),
        [soonProfile]: makeProvisioningProfilePlist({
          developerCertificates: [g2],
          expirationDate: '2027-01-10T00:00:00Z',
        }),
        [boundaryOkProfile]: makeProvisioningProfilePlist({
          developerCertificates: [g2],
          expirationDate: '2027-01-25T00:00:00Z',
        }),
        [missingDateProfile]: `<plist version="1.0"><dict><key>DeveloperCertificates</key><array>${baseCertTag}</array></dict></plist>`,
        [invalidDateProfile]: `<plist version="1.0"><dict><key>DeveloperCertificates</key><array>${baseCertTag}</array><key>ExpirationDate</key><date>not-a-date</date></dict></plist>`,
      },
    });

    for (const [profilePath, expectedRe] of [
      [expiredProfile, /provisioning profile expired on 2026-12-01T00:00:00\.000Z/],
      [boundaryExpiredProfile, /provisioning profile expired on 2026-12-26T00:00:00\.000Z/],
      [missingDateProfile, /ExpirationDate/],
      [invalidDateProfile, /ExpirationDate/],
    ]) {
      assert.throws(
        () =>
          verifySigningIdentity({
            identity: g2.sha1,
            mode: 'release',
            provisioningProfile: profilePath,
            now: FIXED_NOW,
            execSecurity,
          }),
        error => error instanceof SigningIdentityError && error.exitCode === 1 && expectedRe.test(error.message),
      );
    }

    const soon = verifySigningIdentity({
      identity: g2.sha1,
      mode: 'release',
      provisioningProfile: soonProfile,
      now: FIXED_NOW,
      execSecurity,
    });
    assert.equal(soon.warnings.length, 1);
    assert.match(soon.warnings[0], /provisioning profile expires in 15 day\(s\) on 2027-01-10T00:00:00\.000Z/);

    const exact30 = verifySigningIdentity({
      identity: g2.sha1,
      mode: 'release',
      provisioningProfile: boundaryOkProfile,
      now: new Date('2026-12-26T00:00:00Z'),
      execSecurity,
    });
    assert.deepEqual(exact30.warnings, []);

    const under30 = verifySigningIdentity({
      identity: g2.sha1,
      mode: 'release',
      provisioningProfile: boundaryOkProfile,
      now: new Date('2026-12-26T00:00:01Z'),
      execSecurity,
    });
    assert.equal(under30.warnings.length, 1);
    assert.match(under30.warnings[0], /provisioning profile expires in 29 day\(s\)/);
  });
});

test('CLI decodes binary plist (bplist00) output from security cms without UTF-8 corruption', () => {
  withTempDir(dir => {
    const g2 = makeSyntheticCertificate({
      notBefore: '2026-01-01T00:00:00Z',
      notAfter: '2027-06-01T00:00:00Z',
    });
    const profilePath = join(dir, 'Portavoz.provisionprofile');
    const bplistPath = join(dir, 'profile.bplist');
    const xmlPath = join(dir, 'profile.xml');
    const findIdPath = join(dir, 'find-identity.txt');
    const pemPath = join(dir, 'certs.pem');
    // Raw binary bytes invalid in UTF-8; UTF-8 decoding would rewrite them to U+FFFD.
    const rawBplist = Buffer.concat([Buffer.from('bplist00', 'ascii'), Buffer.from([0xff, 0xfe, 0x00, 0x80])]);
    writeFileSync(profilePath, 'cms-stub');
    writeFileSync(bplistPath, rawBplist);
    writeFileSync(xmlPath, makeProvisioningProfilePlist({developerCertificates: [g2], expirationDate: '2031-01-01T00:00:00Z'}));
    writeFileSync(findIdPath, formatFindIdentityOutput([{sha1: g2.sha1, name: g2.name}]));
    writeFileSync(pemPath, g2.pem);

    const securityStub = join(dir, 'security');
    writeFileSync(
      securityStub,
      `#!/bin/sh
case "$1" in
  find-identity) cat "${findIdPath}" ;;
  find-certificate) cat "${pemPath}" ;;
  cms) cat "${bplistPath}" ;;
  *) echo "unexpected security args: $*" >&2; exit 2 ;;
esac
`,
      'utf8',
    );
    chmodSync(securityStub, 0o755);

    const plutilStub = join(dir, 'plutil');
    writeFileSync(
      plutilStub,
      `#!${process.execPath}
const fs = require('node:fs');
const expected = fs.readFileSync(${JSON.stringify(bplistPath)});
const received = fs.readFileSync(0);
if (!received.equals(expected)) {
  process.stderr.write('bplist bytes were corrupted: got ' + received.toString('hex') + '\\n');
  process.exit(3);
}
process.stdout.write(fs.readFileSync(${JSON.stringify(xmlPath)}, 'utf8'));
`,
      'utf8',
    );
    chmodSync(plutilStub, 0o755);

    const result = spawnSync(
      process.execPath,
      [
        SCRIPT,
        '--identity',
        g2.sha1,
        '--mode',
        'release',
        '--provisioning-profile',
        profilePath,
        '--now',
        '2026-12-26T00:00:00Z',
      ],
      {
        encoding: 'utf8',
        env: {...process.env, PATH: `${dir}:${process.env.PATH}`},
      },
    );
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stderr, '');
  });
});

test('enforces legacy Sub-CA expiration ceiling (2027-02-01T22:12:15Z) even when leaf validTo is later', () => {
  const longLivedLegacy = makeSyntheticCertificate({
    issuer: LEGACY_ISSUER_RDNS,
    notBefore: '2026-05-12T03:24:42Z',
    notAfter: '2028-06-01T00:00:00Z',
  });
  const execSecurity = makeMockSecurity({
    entries: [{sha1: longLivedLegacy.sha1, name: longLivedLegacy.name}],
    certs: [longLivedLegacy],
  });

  // Past or at legacy Sub-CA expiry: fail closed in both release (--allow-legacy-sub-ca) and local mode.
  for (const nowIso of ['2027-02-01T22:12:15Z', '2027-02-02T00:00:00Z']) {
    for (const opts of [
      {mode: 'release', allowLegacySubCa: true},
      {mode: 'local', allowLegacySubCa: false},
    ]) {
      assert.throws(
        () =>
          verifySigningIdentity({
            identity: longLivedLegacy.sha1,
            ...opts,
            now: new Date(nowIso),
            execSecurity,
          }),
        error =>
          error instanceof SigningIdentityError
          && error.exitCode === 1
          && /2027-02-01T22:12:15\.000Z/.test(error.message)
          && /OU=Apple Certification Authority/.test(error.message),
      );
    }
  }

  // Within warnDays of legacy Sub-CA expiry: warns with remaining Sub-CA days even though leaf has >1 year left.
  for (const opts of [
    {mode: 'release', allowLegacySubCa: true},
    {mode: 'local', allowLegacySubCa: false},
  ]) {
    const soon = verifySigningIdentity({
      identity: longLivedLegacy.sha1,
      ...opts,
      now: new Date('2027-01-15T00:00:00Z'),
      execSecurity,
    });
    assert.ok(
      soon.warnings.some(w => /expires in 17 day\(s\) on 2027-02-01T22:12:15\.000Z/.test(w)),
      `expected Sub-CA expiry warning in ${JSON.stringify(soon.warnings)}`,
    );
  }
});

test('parses and detects ambiguity for signing identities whose CN contains embedded double quotes', () => {
  const quotedName = 'Developer ID Application: Acme "Labs" (T1)';
  const quotedCert = makeSyntheticCertificate({
    subject: [
      ['UID', 'T1'],
      ['CN', quotedName],
      ['OU', 'T1'],
      ['O', 'Acme "Labs"'],
      ['C', 'US'],
    ],
    issuer: G2_ISSUER_RDNS,
  });
  const quotedCert2 = makeSyntheticCertificate({
    subject: [
      ['UID', 'T1'],
      ['CN', quotedName],
      ['OU', 'T1'],
      ['O', 'Acme "Labs"'],
      ['C', 'US'],
    ],
    issuer: G2_ISSUER_RDNS,
  });

  const parsedWithStatus = parseFindIdentityOutput(
    formatFindIdentityOutput([
      {sha1: quotedCert.sha1, name: quotedName},
      {sha1: quotedCert2.sha1, name: quotedName, status: 'CSSMERR_TP_CERT_REVOKED'},
    ]),
  );
  assert.equal(parsedWithStatus.matching.length, 2);
  assert.equal(parsedWithStatus.matching[0].name, quotedName);
  assert.equal(parsedWithStatus.matching[0].status, null);
  assert.equal(parsedWithStatus.matching[1].name, quotedName);
  assert.equal(parsedWithStatus.matching[1].status, 'CSSMERR_TP_CERT_REVOKED');

  const ok = verifySigningIdentity({
    identity: quotedName,
    mode: 'release',
    now: FIXED_NOW,
    execSecurity: makeMockSecurity({
      entries: [{sha1: quotedCert.sha1, name: quotedName}],
      certs: [quotedCert],
    }),
  });
  assert.equal(ok.sha1, quotedCert.sha1);
  assert.equal(ok.subjectCN, parseDistinguishedName(quotedCert.cert.subject).values.get('CN')[0]);

  // Ambiguous quoted CN must fail closed instead of dropping lines.
  assert.throws(
    () =>
      verifySigningIdentity({
        identity: quotedName,
        mode: 'release',
        now: FIXED_NOW,
        execSecurity: makeMockSecurity({
          entries: [
            {sha1: quotedCert.sha1, name: quotedName},
            {sha1: quotedCert2.sha1, name: quotedName},
          ],
          certs: [quotedCert, quotedCert2],
        }),
      }),
    error => error instanceof SigningIdentityError && error.exitCode === 1 && /ambiguous/.test(error.message),
  );
});

test('runSecurity falls back to error.message when error.stderr is an empty or whitespace-only Buffer', () => {
  withTempDir(dir => {
    const g2 = makeSyntheticCertificate();
    const profilePath = join(dir, 'empty-stderr.provisionprofile');
    writeFileSync(profilePath, 'cms-stub');

    for (const emptyStderr of [Buffer.alloc(0), Buffer.from('   \n')]) {
      const baseExec = makeMockSecurity({
        entries: [{sha1: g2.sha1, name: g2.name}],
        certs: [g2],
      });
      assert.throws(
        () =>
          verifySigningIdentity({
            identity: g2.sha1,
            mode: 'release',
            provisioningProfile: profilePath,
            now: FIXED_NOW,
            execSecurity(args) {
              if (args[0] === 'cms') {
                const err = new Error('Command failed: security cms -D -i profile');
                err.stderr = emptyStderr;
                throw err;
              }
              return baseExec(args);
            },
          }),
        error =>
          error instanceof SigningIdentityError
          && error.exitCode === 1
          && /security cms failed: Command failed: security cms -D -i profile/.test(error.message),
      );
    }
  });
});
