#!/usr/bin/env node
// Exercise real consumers with the unmodified AppServices export from Swift.

import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdirSync, readFileSync, writeFileSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as reliability from '../../scripts/release_reliability.mjs';

const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');

function escapeXml(value) {
  return String(value)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
}

function buildInfoPlist(entries) {
  const rows = Object.entries(entries)
    .map(([key, value]) => `  <key>${escapeXml(key)}</key>\n  <string>${escapeXml(value)}</string>`)
    .join('\n');
  return `<?xml version="1.0" encoding="UTF-8"?>\n`
    + `<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n`
    + `<plist version="1.0">\n<dict>\n${rows}\n</dict>\n</plist>\n`;
}

function main() {
  const reportPath = resolve(process.argv[2]);
  const report = JSON.parse(readFileSync(reportPath, 'utf8'));

  // A metadata-only synthetic Dev bundle, never an installed application.
  const app = join(dirname(reportPath), 'Portavoz Dev.app');
  const info = join(app, 'Contents', 'Info.plist');
  mkdirSync(dirname(info), {recursive: true});
  writeFileSync(
    info,
    buildInfoPlist({
      CFBundleIdentifier: 'app.portavoz.mac.dev',
      CFBundleShortVersionString: report.environment.appVersion,
      CFBundleVersion: report.environment.buildVersion,
    }),
    'utf8',
  );
  const output = join(dirname(reportPath), 'evidence');
  const result = spawnSync(
    process.execPath,
    [
      join(REPOSITORY, 'scripts', 'collect-field-evidence.mjs'),
      '--fixture',
      'model-cold-start',
      '--report',
      reportPath,
      '--meeting-reference',
      report.meetings[0].reference,
      '--app',
      app,
      '--output',
      output,
    ],
    {stdio: 'inherit'},
  );
  if (result.status !== 0) {
    return result.status ?? 1;
  }
  const manifest = JSON.parse(readFileSync(join(output, 'manifest.json'), 'utf8'));
  const actual = JSON.parse(readFileSync(join(output, 'support-before-refine.json'), 'utf8'));
  assert.deepStrictEqual(actual, report, 'Collection must not discard the host snapshot');
  const validated = reliability.validateFieldManifest(manifest, 'synthetic export');
  assert.equal(validated.outcome, 'not-observed', 'Synthetic export is not field qualification');
  process.stdout.write('support-roundtrip=validated\n');
  return 0;
}

process.exitCode = main();
