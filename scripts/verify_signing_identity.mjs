#!/usr/bin/env node
// Preflight verification for macOS code-signing identities and provisioning profiles.

import {execFileSync} from 'node:child_process';
import {X509Certificate} from 'node:crypto';
import {existsSync, statSync} from 'node:fs';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';
import {loadPlist} from './ui_host.mjs';

export const DEFAULT_WARN_DAYS = 30;
export const MS_PER_DAY = 86_400_000;
export const LEGACY_SUB_CA_NOT_AFTER = new Date('2027-02-01T22:12:15Z');

const SHA1_REGEX = /^[0-9A-Fa-f]{40}$/;
const ISO_UTC_REGEX = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?Z$/;
const NON_NEGATIVE_INT_REGEX = /^\d+$/;
const IDENTITY_LINE_REGEX = /^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"(.+)"(?:\s+\(([^()]+)\))?\s*$/;
const PEM_CERT_REGEX = /-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/g;

export class SigningIdentityError extends Error {
  constructor(message, exitCode = 1) {
    super(message);
    this.name = 'SigningIdentityError';
    this.exitCode = exitCode;
  }
}

export function parseDistinguishedName(dnText) {
  const entries = [];
  const values = new Map();
  if (typeof dnText !== 'string' || dnText.length === 0) {
    return {entries, values};
  }
  for (const rawLine of dnText.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line) continue;
    const eqIndex = line.indexOf('=');
    if (eqIndex <= 0) continue;
    const key = line.slice(0, eqIndex).trim();
    const value = line.slice(eqIndex + 1);
    entries.push([key, value]);
    const list = values.get(key);
    if (list) {
      list.push(value);
    } else {
      values.set(key, [value]);
    }
  }
  return {entries, values};
}

export function parseFindIdentityOutput(output) {
  const matchingByKey = new Map();
  const validSha1s = new Set();
  let section = 'matching';

  for (const line of String(output ?? '').split(/\r?\n/)) {
    if (/^\s*Matching identities\s*$/i.test(line)) {
      section = 'matching';
      continue;
    }
    if (/^\s*Valid identities only\s*$/i.test(line)) {
      section = 'valid';
      continue;
    }
    const match = IDENTITY_LINE_REGEX.exec(line);
    if (!match) continue;
    const sha1 = match[1].toUpperCase();
    const name = match[2];
    const status = match[3] ? match[3].trim() : null;

    if (section === 'valid') {
      if (!status) validSha1s.add(sha1);
      continue;
    }

    const dedupeKey = `${sha1}\0${name}`;
    const existing = matchingByKey.get(dedupeKey);
    if (!existing) {
      matchingByKey.set(dedupeKey, {sha1, name, status});
    } else if (!existing.status && status) {
      existing.status = status;
    }
  }

  return {matching: [...matchingByKey.values()], validSha1s};
}

function assertValidIdentityArg(identity) {
  if (typeof identity !== 'string' || identity.length === 0 || identity === '-' || identity !== identity.trim()) {
    throw new SigningIdentityError(
      'signing identity must be a non-empty certificate name or 40-character SHA-1 hash (not "-" or padded with whitespace)',
      64,
    );
  }
}

export function resolveIdentityEntry(identity, parsed) {
  assertValidIdentityArg(identity);
  const candidates = parsed?.matching ?? [];
  let matches;

  if (SHA1_REGEX.test(identity)) {
    const normalized = identity.toUpperCase();
    matches = candidates.filter(entry => entry.sha1 === normalized);
  } else {
    const exact = candidates.filter(entry => entry.name === identity);
    matches = exact.length > 0 ? exact : candidates.filter(entry => entry.name.includes(identity));
  }

  const bySha1 = new Map();
  for (const entry of matches) {
    const existing = bySha1.get(entry.sha1);
    if (!existing) {
      bySha1.set(entry.sha1, {...entry});
    } else if (!existing.status && entry.status) {
      existing.status = entry.status;
    }
  }

  if (bySha1.size === 0) {
    throw new SigningIdentityError(`signing identity "${identity}" was not found in keychain code-signing identities`, 1);
  }
  if (bySha1.size > 1) {
    const hashes = [...bySha1.keys()].sort().join(', ');
    throw new SigningIdentityError(
      `signing identity "${identity}" is ambiguous (${bySha1.size} matching certificates: ${hashes}); pass the 40-character SHA-1 hash`,
      1,
    );
  }

  const resolved = [...bySha1.values()][0];
  const validSha1s = parsed?.validSha1s ?? new Set();
  return {
    sha1: resolved.sha1,
    name: resolved.name,
    status: resolved.status,
    isValid: validSha1s.has(resolved.sha1) && !resolved.status,
  };
}

export function extractCertificateBySha1(pemStream, sha1) {
  const target = String(sha1 ?? '').toUpperCase();
  const blocks = String(pemStream ?? '').match(PEM_CERT_REGEX) ?? [];
  for (const block of blocks) {
    let cert;
    try {
      cert = new X509Certificate(block);
    } catch {
      continue;
    }
    const fingerprint = cert.fingerprint.replace(/:/g, '').toUpperCase();
    if (fingerprint === target) {
      return cert;
    }
  }
  throw new SigningIdentityError(`certificate ${target} was not found in keychain certificate export`, 1);
}

export function classifyIssuer(issuerDn) {
  const entries = issuerDn?.entries ?? [];
  const values = issuerDn?.values ?? new Map();
  if (entries.length !== 4 || values.size !== 4) {
    return 'other';
  }
  const requiredKeys = ['CN', 'OU', 'O', 'C'];
  for (const key of requiredKeys) {
    const list = values.get(key);
    if (!list || list.length !== 1) return 'other';
  }
  const cn = values.get('CN')[0];
  const ou = values.get('OU')[0];
  const org = values.get('O')[0];
  const country = values.get('C')[0];

  if (cn !== 'Developer ID Certification Authority' || org !== 'Apple Inc.' || country !== 'US') {
    return 'other';
  }
  if (ou === 'G2') return 'developer-id-g2';
  if (ou === 'Apple Certification Authority') return 'developer-id-legacy';
  return 'other';
}

export function parseProvisioningProfile(plistData) {
  let profile;
  try {
    const raw = Buffer.isBuffer(plistData) ? plistData : Buffer.from(String(plistData ?? ''), 'utf8');
    profile = loadPlist(raw);
  } catch (error) {
    throw new SigningIdentityError(
      `failed to parse decoded provisioning profile plist: ${error instanceof Error ? error.message : String(error)}`,
      1,
    );
  }
  if (
    profile === null
    || typeof profile !== 'object'
    || Array.isArray(profile)
    || Buffer.isBuffer(profile)
    || profile instanceof Date
  ) {
    throw new SigningIdentityError('provisioning profile plist root must be a dictionary', 1);
  }
  const certs = profile.DeveloperCertificates;
  if (!Array.isArray(certs) || certs.length === 0) {
    throw new SigningIdentityError('provisioning profile contains no DeveloperCertificates entries', 1);
  }
  const certificateSha1s = new Set();
  for (const rawCert of certs) {
    if (!Buffer.isBuffer(rawCert) || rawCert.length === 0) {
      throw new SigningIdentityError('provisioning profile DeveloperCertificates contains a non-binary or empty entry', 1);
    }
    let cert;
    try {
      cert = new X509Certificate(rawCert);
    } catch (error) {
      throw new SigningIdentityError(
        `provisioning profile DeveloperCertificates contains an invalid X.509 certificate: ${error instanceof Error ? error.message : String(error)}`,
        1,
      );
    }
    certificateSha1s.add(cert.fingerprint.replace(/:/g, '').toUpperCase());
  }
  const expirationDate = profile.ExpirationDate;
  if (!(expirationDate instanceof Date) || !Number.isFinite(expirationDate.getTime())) {
    throw new SigningIdentityError('provisioning profile has missing or invalid ExpirationDate', 1);
  }
  return {certificateSha1s, expirationDate};
}

export function extractProfileCertificateSha1s(plistData) {
  return parseProvisioningProfile(plistData).certificateSha1s;
}

export function validateSigningCertificate({
  entry,
  cert,
  mode = 'release',
  warnDays = DEFAULT_WARN_DAYS,
  allowLegacySubCa = false,
  now = new Date(),
  profileCertificateSha1s = null,
  profileExpirationDate = null,
}) {
  if (mode !== 'release' && mode !== 'local') {
    throw new SigningIdentityError(`unsupported verification mode: ${mode}`, 64);
  }
  if (!(now instanceof Date) || !Number.isFinite(now.getTime())) {
    throw new SigningIdentityError('invalid reference timestamp for certificate validation', 64);
  }
  if (!Number.isInteger(warnDays) || warnDays < 0) {
    throw new SigningIdentityError('warnDays must be a non-negative integer', 64);
  }

  const validFrom = cert?.validFromDate;
  const validTo = cert?.validToDate;
  if (
    !(validFrom instanceof Date)
    || !Number.isFinite(validFrom.getTime())
    || !(validTo instanceof Date)
    || !Number.isFinite(validTo.getTime())
  ) {
    throw new SigningIdentityError(`signing certificate ${entry.sha1} has invalid validity dates`, 1);
  }

  if (now.getTime() < validFrom.getTime()) {
    throw new SigningIdentityError(
      `signing certificate ${entry.sha1} is not valid until ${validFrom.toISOString()}`,
      1,
    );
  }
  if (now.getTime() >= validTo.getTime()) {
    throw new SigningIdentityError(
      `signing certificate ${entry.sha1} expired on ${validTo.toISOString()}`,
      1,
    );
  }

  // Checked after dates so an expired cert reports its exact expiration timestamp.
  if (!entry.isValid) {
    const statusDetail = entry.status ? ` (${entry.status})` : '';
    const trustHint = entry.status && /NOT_TRUSTED|UNTRUSTED|CHAIN|ISSUER/i.test(entry.status)
      ? '; Apple Developer ID Certification Authority (G2) intermediate certificate may be missing or untrusted in the keychain'
      : '';
    throw new SigningIdentityError(
      `signing identity ${entry.sha1} is not a valid code-signing identity in keychain${statusDetail}${trustHint}`,
      1,
    );
  }

  const subjectDn = parseDistinguishedName(cert.subject);
  const issuerDn = parseDistinguishedName(cert.issuer);
  const subjectCNs = subjectDn.values.get('CN') ?? [];
  if (mode === 'release' && subjectCNs.length !== 1) {
    throw new SigningIdentityError(`signing certificate ${entry.sha1} has missing or ambiguous subject CN`, 1);
  }
  if (subjectCNs.length > 1) {
    throw new SigningIdentityError(`signing certificate ${entry.sha1} has ambiguous subject CN`, 1);
  }
  const subjectCN = subjectCNs[0] ?? entry.name;
  const issuerKind = classifyIssuer(issuerDn);
  const issuerOU = (issuerDn.values.get('OU') ?? []).join(',') || 'unknown';
  const warnings = [];

  if (mode === 'release') {
    if (!subjectCN.startsWith('Developer ID Application:')) {
      throw new SigningIdentityError(
        `signing certificate ${entry.sha1} (${subjectCN}) is not a Developer ID Application certificate`,
        1,
      );
    }
    if (issuerKind === 'developer-id-g2') {
      // Valid G2 Sub-CA issuer.
    } else if (issuerKind === 'developer-id-legacy') {
      if (now.getTime() >= LEGACY_SUB_CA_NOT_AFTER.getTime()) {
        throw new SigningIdentityError(
          `signing certificate ${entry.sha1} (${subjectCN}) chains to Apple's legacy Developer ID Sub-CA (OU=Apple Certification Authority) which expired on ${LEGACY_SUB_CA_NOT_AFTER.toISOString()}; rotate to a Developer ID Application certificate issued by Developer ID Certification Authority (OU=G2)`,
          1,
        );
      }
      if (allowLegacySubCa) {
        warnings.push(
          `warning: signing certificate ${entry.sha1} (${subjectCN}) chains to Apple's legacy Developer ID Sub-CA (OU=Apple Certification Authority) expiring 2027-02-01; rotate to a Developer ID Application certificate issued by OU=G2 before 2027-02-01 (PORTAVOZ_ALLOW_LEGACY_SUB_CA=1 is temporary).`,
        );
      } else {
        throw new SigningIdentityError(
          `signing certificate ${entry.sha1} (${subjectCN}) chains to Apple's legacy Developer ID Sub-CA (OU=Apple Certification Authority) expiring 2027-02-01; rotate to a Developer ID Application certificate issued by Developer ID Certification Authority (OU=G2), or export PORTAVOZ_ALLOW_LEGACY_SUB_CA=1 for a temporary pre-expiry release`,
          1,
        );
      }
    } else {
      throw new SigningIdentityError(
        `signing certificate ${entry.sha1} (${subjectCN}) is not issued by Apple Developer ID Certification Authority (OU=G2) (issuer: ${cert.issuer.replace(/\r?\n/g, ', ')})`,
        1,
      );
    }
  } else if (issuerKind === 'developer-id-legacy') {
    if (now.getTime() >= LEGACY_SUB_CA_NOT_AFTER.getTime()) {
      throw new SigningIdentityError(
        `signing certificate ${entry.sha1} (${subjectCN}) chains to Apple's legacy Developer ID Sub-CA (OU=Apple Certification Authority) which expired on ${LEGACY_SUB_CA_NOT_AFTER.toISOString()}; rotate to a Developer ID Application certificate issued by Developer ID Certification Authority (OU=G2)`,
        1,
      );
    }
    warnings.push(
      `warning: signing certificate ${entry.sha1} (${subjectCN}) chains to Apple's legacy Developer ID Sub-CA (OU=Apple Certification Authority) expiring 2027-02-01; rotate to a G2-issued Developer ID Application certificate before 2027-02-01.`,
    );
  }

  if (issuerKind === 'developer-id-legacy') {
    const legacySubCaRemainingMs = LEGACY_SUB_CA_NOT_AFTER.getTime() - now.getTime();
    if (legacySubCaRemainingMs < warnDays * MS_PER_DAY) {
      const legacyRemainingDays = Math.floor(legacySubCaRemainingMs / MS_PER_DAY);
      warnings.push(
        `warning: Apple's legacy Developer ID Sub-CA (OU=Apple Certification Authority) expires in ${legacyRemainingDays} day(s) on ${LEGACY_SUB_CA_NOT_AFTER.toISOString()}.`,
      );
    }
  }

  if (profileCertificateSha1s !== null && !profileCertificateSha1s.has(entry.sha1)) {
    throw new SigningIdentityError(
      `provisioning profile DeveloperCertificates does not authorize signing identity ${entry.sha1}; regenerate and download the Developer ID provisioning profile with this certificate`,
      1,
    );
  }

  if (profileExpirationDate !== null) {
    if (!(profileExpirationDate instanceof Date) || !Number.isFinite(profileExpirationDate.getTime())) {
      throw new SigningIdentityError('provisioning profile has missing or invalid ExpirationDate', 1);
    }
    if (now.getTime() >= profileExpirationDate.getTime()) {
      throw new SigningIdentityError(
        `provisioning profile expired on ${profileExpirationDate.toISOString()}; regenerate and download a new Developer ID provisioning profile`,
        1,
      );
    }
    const profileRemainingMs = profileExpirationDate.getTime() - now.getTime();
    if (profileRemainingMs < warnDays * MS_PER_DAY) {
      const profileRemainingDays = Math.floor(profileRemainingMs / MS_PER_DAY);
      warnings.push(
        `warning: provisioning profile expires in ${profileRemainingDays} day(s) on ${profileExpirationDate.toISOString()}.`,
      );
    }
  }

  const remainingMs = validTo.getTime() - now.getTime();
  if (remainingMs < warnDays * MS_PER_DAY) {
    const remainingDays = Math.floor(remainingMs / MS_PER_DAY);
    warnings.push(
      `warning: signing certificate ${entry.sha1} (${subjectCN}) expires in ${remainingDays} day(s) on ${validTo.toISOString()}.`,
    );
  }

  return {
    sha1: entry.sha1,
    subjectCN,
    issuerKind,
    issuerOU,
    validFrom,
    validTo,
    profileExpirationDate,
    warnings,
  };
}

function defaultExecSecurity(args) {
  const options = {maxBuffer: 16 * 1024 * 1024};
  if (args[0] !== 'cms') {
    options.encoding = 'utf8';
  }
  return execFileSync('security', args, options);
}

function runSecurity(execSecurity, args) {
  try {
    return execSecurity(args);
  } catch (error) {
    const stderrText = error && typeof error === 'object' && 'stderr' in error
      ? String(error.stderr ?? '').trim()
      : '';
    const detail = stderrText || (error instanceof Error ? error.message : String(error));
    throw new SigningIdentityError(`security ${args[0]} failed: ${detail}`, 1);
  }
}

export function verifySigningIdentity({
  identity,
  mode = 'release',
  warnDays = DEFAULT_WARN_DAYS,
  allowLegacySubCa = false,
  provisioningProfile = null,
  now = new Date(),
  execSecurity = defaultExecSecurity,
}) {
  assertValidIdentityArg(identity);
  if (provisioningProfile !== null && provisioningProfile !== undefined) {
    if (typeof provisioningProfile !== 'string' || provisioningProfile.length === 0) {
      throw new SigningIdentityError('provisioning profile path must be a non-empty string', 64);
    }
    if (!existsSync(provisioningProfile) || !statSync(provisioningProfile).isFile()) {
      throw new SigningIdentityError(`provisioning profile not found: ${provisioningProfile}`, 66);
    }
  }

  const findIdentityOut = runSecurity(execSecurity, ['find-identity', '-p', 'codesigning']);
  const parsedIdentities = parseFindIdentityOutput(findIdentityOut);
  const entry = resolveIdentityEntry(identity, parsedIdentities);

  const pemStream = runSecurity(execSecurity, ['find-certificate', '-a', '-p']);
  const cert = extractCertificateBySha1(pemStream, entry.sha1);

  let profileCertificateSha1s = null;
  let profileExpirationDate = null;
  if (provisioningProfile) {
    const plistData = runSecurity(execSecurity, ['cms', '-D', '-i', provisioningProfile]);
    const parsedProfile = parseProvisioningProfile(plistData);
    profileCertificateSha1s = parsedProfile.certificateSha1s;
    profileExpirationDate = parsedProfile.expirationDate;
  }

  return validateSigningCertificate({
    entry,
    cert,
    mode,
    warnDays,
    allowLegacySubCa,
    now,
    profileCertificateSha1s,
    profileExpirationDate,
  });
}

function parseIsoUtc(raw) {
  if (!ISO_UTC_REGEX.test(raw)) {
    throw new SigningIdentityError(`--now must be an ISO-8601 UTC timestamp (got: ${raw})`, 64);
  }
  const date = new Date(raw);
  if (!Number.isFinite(date.getTime()) || !date.toISOString().startsWith(raw.slice(0, 19))) {
    throw new SigningIdentityError(`--now is not a valid calendar UTC timestamp (got: ${raw})`, 64);
  }
  return date;
}

export function parseArgs(argv) {
  const options = {
    identity: null,
    mode: 'release',
    warnDays: DEFAULT_WARN_DAYS,
    allowLegacySubCa: false,
    provisioningProfile: null,
    now: new Date(),
  };
  const valueFlags = new Set(['--identity', '--mode', '--warn-days', '--provisioning-profile', '--now']);

  for (let i = 0; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--allow-legacy-sub-ca') {
      options.allowLegacySubCa = true;
      continue;
    }

    let flag = null;
    let value = null;
    if (valueFlags.has(token)) {
      if (i + 1 >= argv.length) {
        throw new SigningIdentityError(`missing value for ${token}`, 64);
      }
      flag = token;
      value = argv[i + 1];
      i += 1;
    } else {
      const eq = token.indexOf('=');
      if (eq > 0 && valueFlags.has(token.slice(0, eq))) {
        flag = token.slice(0, eq);
        value = token.slice(eq + 1);
      } else {
        throw new SigningIdentityError(`unexpected argument: ${token}`, 64);
      }
    }

    if (flag === '--identity') {
      options.identity = value;
    } else if (flag === '--mode') {
      if (value !== 'release' && value !== 'local') {
        throw new SigningIdentityError(`--mode must be "release" or "local" (got: ${value})`, 64);
      }
      options.mode = value;
    } else if (flag === '--warn-days') {
      if (!NON_NEGATIVE_INT_REGEX.test(value)) {
        throw new SigningIdentityError(`--warn-days must be a non-negative integer (got: ${value})`, 64);
      }
      const parsed = Number(value);
      if (!Number.isSafeInteger(parsed)) {
        throw new SigningIdentityError(`--warn-days out of range (got: ${value})`, 64);
      }
      options.warnDays = parsed;
    } else if (flag === '--provisioning-profile') {
      if (value.length === 0) {
        throw new SigningIdentityError('--provisioning-profile requires a non-empty path', 64);
      }
      options.provisioningProfile = value;
    } else if (flag === '--now') {
      options.now = parseIsoUtc(value);
    }
  }

  assertValidIdentityArg(options.identity);
  return options;
}

export function main(argv = process.argv.slice(2)) {
  try {
    const options = parseArgs(argv);
    const result = verifySigningIdentity(options);
    for (const warning of result.warnings) {
      process.stderr.write(`${warning}\n`);
    }
    process.stdout.write(
      `Verified signing identity ${result.sha1} (${result.subjectCN}, issuer OU=${result.issuerOU}, notAfter=${result.validTo.toISOString()}, mode=${options.mode}).\n`,
    );
    return 0;
  } catch (error) {
    process.stderr.write(`error: ${error instanceof Error ? error.message : String(error)}\n`);
    return error instanceof SigningIdentityError ? error.exitCode : 1;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exit(main());
}
