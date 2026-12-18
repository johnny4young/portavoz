import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  INFO_PLIST_KEYS_BY_SOURCE,
  escapeStringsValue,
  localizedValue,
  writeTable,
} from './export-localizations.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'export-localizations.mjs');

test('escapeStringsValue escapes backslashes, quotes, newlines, and tabs', () => {
  assert.equal(escapeStringsValue('a\\b"c\nd\te'), 'a\\\\b\\"c\\nd\\te');
});

test('localizedValue falls back to the source key when a translation is absent or empty', () => {
  assert.equal(localizedValue({}, 'en', 'Hello'), 'Hello');
  assert.equal(localizedValue({localizations: {es: {stringUnit: {value: ''}}}}, 'es', 'Hello'), 'Hello');
  assert.equal(
    localizedValue({localizations: {es: {stringUnit: {value: 'Hola'}}}}, 'es', 'Hello'),
    'Hola',
  );
});

test('CLI exports en and es runtime strings tables from repository catalogs', () => {
  const dir = mkdtempSync(join(tmpdir(), 'export-l10n-'));
  try {
    const result = spawnSync(process.execPath, [SCRIPT, dir], {
      cwd: ROOT,
      encoding: 'utf8',
    });
    assert.equal(result.status, 0, result.stderr);
    for (const locale of ['en', 'es']) {
      const localizable = join(dir, `${locale}.lproj`, 'Localizable.strings');
      const infoPlist = join(dir, `${locale}.lproj`, 'InfoPlist.strings');
      assert.equal(existsSync(localizable), true);
      assert.equal(existsSync(infoPlist), true);
      assert.match(
        readFileSync(localizable, 'utf8'),
        /^\/\* Generated from Resources\/Localization\/Portavoz\/Localizable\.xcstrings\. Do not edit\. \*\//,
      );
      assert.match(
        readFileSync(infoPlist, 'utf8'),
        /^\/\* Generated from Resources\/Localization\/Portavoz\/InfoPlist\.xcstrings\. Do not edit\. \*\//,
      );
    }
    const enInfo = readFileSync(join(dir, 'en.lproj', 'InfoPlist.strings'), 'utf8');
    const esInfo = readFileSync(join(dir, 'es.lproj', 'InfoPlist.strings'), 'utf8');
    assert.match(enInfo, /"CFBundleDisplayName" = "Portavoz";/);
    assert.match(esInfo, /"NSMicrophoneUsageDescription" = "Portavoz graba tu micrófono/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI exits 66 when localization catalogs are missing', () => {
  const dir = mkdtempSync(join(tmpdir(), 'export-l10n-missing-'));
  try {
    const result = spawnSync(process.execPath, [SCRIPT, join(dir, 'out')], {
      cwd: dir,
      encoding: 'utf8',
    });
    assert.equal(result.status, 66);
    assert.match(result.stderr, /missing localization catalog\(s\):/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('writeTable fails when InfoPlist catalog omits a mapped source string', () => {
  const dir = mkdtempSync(join(tmpdir(), 'export-l10n-info-'));
  try {
    const catalog = join(dir, 'InfoPlist.xcstrings');
    writeFileSync(catalog, JSON.stringify({strings: {Portavoz: {}}}), 'utf8');
    assert.throws(
      () => writeTable('InfoPlist', catalog, join(dir, 'out')),
      /InfoPlist catalog missing mapped source string\(s\):/,
    );
    assert.ok(Object.keys(INFO_PLIST_KEYS_BY_SOURCE).length >= 9);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('writeTable ignores prototype-named keys and sorts by code point like Python', () => {
  const dir = mkdtempSync(join(tmpdir(), 'export-l10n-order-'));
  try {
    const info = join(dir, 'InfoPlist.xcstrings');
    const strings = Object.fromEntries(Object.keys(INFO_PLIST_KEYS_BY_SOURCE).map(key => [key, {}]));
    strings.constructor = {};
    writeFileSync(info, JSON.stringify({strings}), 'utf8');
    writeTable('InfoPlist', info, join(dir, 'out'));
    assert.doesNotMatch(readFileSync(join(dir, 'out', 'en.lproj', 'InfoPlist.strings'), 'utf8'), /constructor/);

    const localizable = join(dir, 'Localizable.xcstrings');
    writeFileSync(localizable, JSON.stringify({strings: {'\u{1F600}': {}, '！': {}}}), 'utf8');
    writeTable('Localizable', localizable, join(dir, 'out'));
    const body = readFileSync(join(dir, 'out', 'en.lproj', 'Localizable.strings'), 'utf8');
    assert.ok(body.indexOf('！') < body.indexOf('\u{1F600}'), body);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
