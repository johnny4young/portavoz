#!/usr/bin/env node
// Rejects a signing identity a public build cannot ship with, before the build spends minutes on it.

import {execFileSync} from 'node:child_process';
import {X509Certificate, createHash} from 'node:crypto';
import {fileURLToPath} from 'node:url';
import {isEntryPoint} from './entry_point.mjs';
import {loadPlist} from './ui_host.mjs';

const WARN_DAYS = 30;
const developerIdIssuer = unit => `CN=Developer ID Certification Authority\nOU=${unit}\nO=Apple Inc.\nC=US`;
const G2_ISSUER = developerIdIssuer('G2');
const LEGACY_ISSUER = developerIdIssuer('Apple Certification Authority');

/**
 * Takes the output of `security find-identity -v`, `find-certificate -a -p` and `cms -D`.
 * Returns the certificate and its warnings, or throws the reason it cannot sign a public build.
 */
export function checkSigningIdentity({
  identity, validIdentities, certificates, profile, allowLegacy = false, now = new Date(),
}) {
  const matches = new Set();
  for (const [, sha1, name] of validIdentities.matchAll(/^\s*\d+\) ([0-9A-F]{40}) "(.+)"$/gm)) {
    if (sha1 === identity.toUpperCase() || name.includes(identity)) matches.add(sha1);
  }
  if (matches.size === 0) {
    throw new Error(`no valid code-signing identity matches "${identity}": it is missing, expired, revoked or untrusted`);
  }
  if (matches.size > 1) {
    throw new Error(`"${identity}" is ambiguous; pass one SHA-1: ${[...matches].join(', ')}`);
  }

  const [sha1] = matches;
  // Hashed before parsing, so an odd certificate elsewhere in the keychain cannot stop a release.
  const der = [...certificates.matchAll(/-----BEGIN CERTIFICATE-----([^-]+)-----END/g)]
    .map(([, body]) => Buffer.from(body, 'base64'))
    .find(candidate => createHash('sha1').update(candidate).digest('hex').toUpperCase() === sha1);
  if (!der) throw new Error(`certificate ${sha1} is not in the keychain`);
  const certificate = new X509Certificate(der);

  const warnings = [];
  const expiry = certificate.validToDate.toISOString();
  const daysLeft = (certificate.validToDate - now) / 86_400_000;
  // Negated so an unreadable date also fails.
  if (!(daysLeft > 0)) throw new Error(`certificate ${sha1} expired on ${expiry}`);
  if (daysLeft < WARN_DAYS) warnings.push(`certificate ${sha1} expires on ${expiry}`);

  if (certificate.issuer === LEGACY_ISSUER) {
    const legacy = `certificate ${sha1} comes from Apple's original Developer ID authority, which expires on 2027-02-01; `
      + 'replace it with one from the G2 Sub-CA';
    if (!allowLegacy) throw new Error(`${legacy}, or set PORTAVOZ_ALLOW_LEGACY_SUB_CA=1 for a release before that date`);
    warnings.push(legacy);
  } else if (certificate.issuer !== G2_ISSUER) {
    throw new Error(`certificate ${sha1} is not a Developer ID certificate: ${certificate.issuer.replaceAll('\n', ', ')}`);
  }

  const authorized = loadPlist(profile)?.DeveloperCertificates;
  if (!Array.isArray(authorized) || !authorized.some(entry => der.equals(entry))) {
    throw new Error(`the provisioning profile does not authorize certificate ${sha1}; regenerate it with that certificate`);
  }
  return {certificate, warnings};
}

function main([identity, profilePath, ...extra]) {
  if (!identity || !profilePath || extra.length > 0) {
    console.error('usage: scripts/verify_signing_identity.mjs <identity SHA-1 or name> <provisioning profile>');
    return 64;
  }
  const security = (...args) => execFileSync('security', args, {maxBuffer: 16 * 1024 * 1024});
  try {
    const {certificate, warnings} = checkSigningIdentity({
      identity,
      validIdentities: security('find-identity', '-v', '-p', 'codesigning').toString(),
      certificates: security('find-certificate', '-a', '-p').toString(),
      profile: security('cms', '-D', '-i', profilePath),
      allowLegacy: process.env.PORTAVOZ_ALLOW_LEGACY_SUB_CA === '1',
    });
    for (const warning of warnings) console.error(`warning: ${warning}`);
    console.log(`Signing identity OK: ${certificate.fingerprint}, valid until ${certificate.validToDate.toISOString()}`);
    return 0;
  } catch (error) {
    console.error(`error: ${error.message}`);
    return 1;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exitCode = main(process.argv.slice(2));
}
