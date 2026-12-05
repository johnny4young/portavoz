import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {dumpPlistXml, loadPlist} from './ui_host.mjs';
import {
  EntitlementsError,
  materialize,
  normalizedPrefixes,
  requireAliasValue,
} from './materialize-cloudkit-entitlements.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'materialize-cloudkit-entitlements.mjs');

function runMaterializer({
  base = {'com.apple.developer.icloud-services': ['CloudKit']},
  profile = null,
  bundleId = 'app.portavoz.mac',
  rawBase = null,
  rawProfile = null,
} = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'materialize-entitlements-'));
  try {
    const basePath = join(dir, 'base.plist');
    const profilePath = join(dir, 'profile.plist');
    const outputPath = join(dir, 'output.plist');
    const resolvedProfile = profile ?? {
      ApplicationIdentifierPrefix: ['TEAMID1234'],
      Entitlements: {
        'com.apple.application-identifier': 'TEAMID1234.app.portavoz.mac',
        'com.apple.developer.team-identifier': 'TEAMID1234',
      },
      TeamIdentifier: ['TEAMID1234'],
      ExpirationDate: new Date('2027-01-01T00:00:00Z'),
      DeveloperCertificates: [Buffer.from('cert-bytes')],
    };

    writeFileSync(basePath, rawBase ?? dumpPlistXml(base));
    writeFileSync(profilePath, rawProfile ?? dumpPlistXml(resolvedProfile));

    const result = spawnSync(
      process.execPath,
      [SCRIPT, basePath, profilePath, outputPath, bundleId],
      {encoding: 'utf8'},
    );
    const output = existsSync(outputPath) ? loadPlist(readFileSync(outputPath)) : null;
    return {result, output};
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('materializes profile-owned mac identity and preserves base entitlements', () => {
  const {result, output} = runMaterializer();
  assert.equal(result.status, 0, result.stderr);
  assert.equal(output['com.apple.application-identifier'], 'TEAMID1234.app.portavoz.mac');
  assert.equal(output['com.apple.developer.team-identifier'], 'TEAMID1234');
  assert.deepEqual(output['com.apple.developer.icloud-services'], ['CloudKit']);
});

test('accepts matching application-identifier aliases and rejects conflicting aliases', () => {
  const {result, output} = runMaterializer({
    profile: {
      ApplicationIdentifierPrefix: ['TEAMID1234'],
      Entitlements: {
        'com.apple.application-identifier': 'TEAMID1234.app.portavoz.mac',
        'application-identifier': 'TEAMID1234.app.portavoz.mac',
        'com.apple.developer.team-identifier': 'TEAMID1234',
      },
      TeamIdentifier: ['TEAMID1234'],
    },
  });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(output['com.apple.application-identifier'], 'TEAMID1234.app.portavoz.mac');

  assert.throws(
    () =>
      requireAliasValue(
        {
          'com.apple.application-identifier': 'TEAM1.app.portavoz.mac',
          'application-identifier': 'TEAM2.app.portavoz.mac',
        },
        ['com.apple.application-identifier', 'application-identifier'],
        'provisioning profile',
      ),
    /conflicting application identifiers/,
  );
});

test('rejects foreign profile app identifier without writing output', () => {
  const {result, output} = runMaterializer({
    profile: {
      ApplicationIdentifierPrefix: ['TEAMID1234'],
      Entitlements: {
        'com.apple.application-identifier': 'TEAMID1234.app.portavoz.other',
        'com.apple.developer.team-identifier': 'TEAMID1234',
      },
      TeamIdentifier: ['TEAMID1234'],
    },
  });
  assert.notEqual(result.status, 0);
  assert.equal(output, null);
  assert.match(result.stderr, /does not authorize/);
});

test('rejects hard-coded base identity, wildcard bundle ids, inconsistent team ids, and invalid plists', () => {
  const hardCoded = runMaterializer({
    base: {
      'com.apple.developer.icloud-services': ['CloudKit'],
      'com.apple.application-identifier': 'TEAMID1234.app.portavoz.mac',
    },
  });
  assert.notEqual(hardCoded.result.status, 0);
  assert.equal(hardCoded.output, null);
  assert.match(hardCoded.result.stderr, /must not hard-code/);

  const wildcard = runMaterializer({bundleId: 'app.portavoz.*'});
  assert.notEqual(wildcard.result.status, 0);
  assert.match(wildcard.result.stderr, /bundle identifier must be explicit/);

  const badXml = runMaterializer({rawBase: Buffer.from('not a plist')});
  assert.notEqual(badXml.result.status, 0);
  assert.match(badXml.result.stderr, /unable to decode base entitlements property list/);

  const arrayPlist = runMaterializer({rawBase: Buffer.from(dumpPlistXml(['not-a-dict']))});
  assert.notEqual(arrayPlist.result.status, 0);
  assert.match(arrayPlist.result.stderr, /base entitlements property list is not a dictionary/);

  assert.throws(
    () => normalizedPrefixes({ApplicationIdentifierPrefix: ['BAD.PREFIX']}),
    EntitlementsError,
  );
  assert.throws(
    () =>
      materialize(
        {},
        {
          ApplicationIdentifierPrefix: ['TEAMID1234'],
          Entitlements: {
            'com.apple.application-identifier': 'TEAMID1234.app.portavoz.mac',
            'com.apple.developer.team-identifier': 'TEAMID1234',
          },
          TeamIdentifier: ['OTHERTEAM'],
        },
        'app.portavoz.mac',
      ),
    /team identifier is inconsistent/,
  );
});
