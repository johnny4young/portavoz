#!/usr/bin/env node
// Materialize profile-owned macOS identity into production entitlements.

import {randomBytes} from 'node:crypto';
import {closeSync, mkdirSync, openSync, readFileSync, renameSync, rmSync, writeFileSync} from 'node:fs';
import {basename, dirname, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {dumpPlistXml, loadPlist} from './ui_host.mjs';
import {isEntryPoint} from './entry_point.mjs';

export const APPLICATION_IDENTIFIER_KEYS = Object.freeze([
  'com.apple.application-identifier',
  'application-identifier',
]);

export class EntitlementsError extends Error {}

function isPlainDictionary(value) {
  return (
    value !== null &&
    typeof value === 'object' &&
    !Array.isArray(value) &&
    !Buffer.isBuffer(value) &&
    !(value instanceof Date)
  );
}

export function loadDictionary(filePath, label) {
  let value;
  try {
    const raw = readFileSync(filePath);
    if (raw.subarray(0, 6).toString('ascii') !== 'bplist') {
      new TextDecoder('utf-8', {fatal: true}).decode(raw);
    }
    value = loadPlist(raw);
  } catch {
    throw new EntitlementsError(`unable to decode ${label} property list`);
  }
  if (!isPlainDictionary(value)) {
    throw new EntitlementsError(`${label} property list is not a dictionary`);
  }
  return value;
}

export function requireAliasValue(container, keys, label) {
  const values = [];
  for (const key of keys) {
    if (!Object.prototype.hasOwnProperty.call(container, key)) {
      continue;
    }
    const value = container[key];
    if (typeof value !== 'string' || !value) {
      throw new EntitlementsError(`${label} has invalid ${key}`);
    }
    values.push(value);
  }
  if (values.length === 0) {
    throw new EntitlementsError(`${label} has no application identifier entitlement`);
  }
  if (new Set(values).size !== 1) {
    throw new EntitlementsError(`${label} has conflicting application identifiers`);
  }
  return values[0];
}

export function normalizedPrefixes(profile) {
  const prefixes = profile.ApplicationIdentifierPrefix;
  if (
    !Array.isArray(prefixes) ||
    prefixes.length === 0 ||
    prefixes.some(
      prefix =>
        typeof prefix !== 'string' ||
        !prefix ||
        prefix !== prefix.trim() ||
        prefix.includes('.'),
    )
  ) {
    throw new EntitlementsError('provisioning profile has no valid ApplicationIdentifierPrefix');
  }
  return prefixes;
}

export function materialize(base, profile, bundleIdentifier) {
  const profileEntitlements = profile.Entitlements;
  if (!isPlainDictionary(profileEntitlements)) {
    throw new EntitlementsError('provisioning profile has no valid Entitlements dictionary');
  }

  const applicationIdentifier = requireAliasValue(
    profileEntitlements,
    APPLICATION_IDENTIFIER_KEYS,
    'provisioning profile',
  );
  const expectedApplicationIdentifiers = new Set(
    normalizedPrefixes(profile).map(prefix => `${prefix}.${bundleIdentifier}`),
  );
  if (!expectedApplicationIdentifiers.has(applicationIdentifier)) {
    throw new EntitlementsError(
      `provisioning profile application identifier does not authorize '${bundleIdentifier}'`,
    );
  }

  const teamIdentifier = profileEntitlements['com.apple.developer.team-identifier'];
  if (typeof teamIdentifier !== 'string' || !teamIdentifier) {
    throw new EntitlementsError('provisioning profile has no valid developer team identifier');
  }
  const teamIdentifiers = profile.TeamIdentifier;
  if (
    !Array.isArray(teamIdentifiers) ||
    teamIdentifiers.length === 0 ||
    teamIdentifiers.some(identifier => typeof identifier !== 'string' || !identifier) ||
    !teamIdentifiers.includes(teamIdentifier)
  ) {
    throw new EntitlementsError('provisioning profile team identifier is inconsistent');
  }

  for (const key of [...APPLICATION_IDENTIFIER_KEYS, 'com.apple.developer.team-identifier']) {
    if (Object.prototype.hasOwnProperty.call(base, key)) {
      throw new EntitlementsError(`base production entitlements must not hard-code ${key}`);
    }
  }

  const result = {...base};
  result["com.apple.application-identifier"] = applicationIdentifier;
  result["com.apple.developer.team-identifier"] = teamIdentifier;
  return result;
}

export function writeAtomic(destination, value) {
  const parent = dirname(destination);
  mkdirSync(parent, {recursive: true});
  const temporary = join(
    parent,
    `.${basename(destination)}.${process.pid}.${randomBytes(6).toString('hex')}`,
  );
  let fd;
  try {
    fd = openSync(temporary, 'wx', 0o600);
    writeFileSync(fd, dumpPlistXml(value), 'utf8');
    closeSync(fd);
    fd = undefined;
    renameSync(temporary, destination);
  } finally {
    if (fd !== undefined) {
      closeSync(fd);
    }
    rmSync(temporary, {force: true});
  }
}

export function main(argv = process.argv.slice(2)) {
  try {
    if (argv.length !== 4) {
      throw new EntitlementsError(
        'usage: materialize-cloudkit-entitlements.mjs ' +
          '<base.plist> <profile.plist> <output.plist> <bundle-id>',
      );
    }
    const [basePath, profilePath, outputPath, bundleIdentifier] = argv;
    if (!bundleIdentifier || bundleIdentifier.includes('*')) {
      throw new EntitlementsError('bundle identifier must be explicit');
    }

    const base = loadDictionary(basePath, 'base entitlements');
    const profile = loadDictionary(profilePath, 'provisioning profile');
    writeAtomic(outputPath, materialize(base, profile, bundleIdentifier));
    return 0;
  } catch (error) {
    process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
    return 1;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exit(main());
}
