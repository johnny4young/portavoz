#!/usr/bin/env node
// Export Portavoz String Catalogs to runtime .lproj/*.strings files.
//
// The shipping app bundle is still produced by scripts/make-app.sh rather than
// Xcode. This bridge keeps the modern source-of-truth catalogs while producing
// classic runtime resources that Bundle/SwiftUI can load from dist/Portavoz.app.

import {existsSync, mkdirSync, readFileSync, writeFileSync} from 'node:fs';
import {join, posix} from 'node:path';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

export const CATALOG_DIR = 'Resources/Localization/Portavoz';
export const CATALOGS = Object.freeze({
  Localizable: posix.join(CATALOG_DIR, 'Localizable.xcstrings'),
  InfoPlist: posix.join(CATALOG_DIR, 'InfoPlist.xcstrings'),
});
export const LOCALES = Object.freeze(['en', 'es']);
export const INFO_PLIST_KEYS_BY_SOURCE = Object.freeze({
  'Copyright © 2026 Johnny Young · FSL-1.1-MIT License': ['NSHumanReadableCopyright'],
  'Portavoz': ['CFBundleName', 'CFBundleDisplayName'],
  'Portavoz can use the macOS speech engine as an on-device transcription fallback.': [
    'NSSpeechRecognitionUsageDescription',
  ],
  'Portavoz captures system audio to transcribe other meeting participants. Audio never leaves your Mac.': [
    'NSAudioCaptureUsageDescription',
  ],
  'Portavoz reads calendar attendees only to suggest meeting speaker names. Nothing leaves your Mac.': [
    'NSCalendarsFullAccessUsageDescription',
  ],
  'Portavoz creates a reminder only after you preview and confirm it. It is saved to the Reminders list you choose, which may sync through that account.': [
    'NSRemindersFullAccessUsageDescription',
  ],
  'Portavoz records your microphone to transcribe your side of the meeting. Audio never leaves your Mac.': [
    'NSMicrophoneUsageDescription',
  ],
  'Portavoz stores meeting audio in the folder you choose, including external drives.': [
    'NSRemovableVolumesUsageDescription',
  ],
  'Portavoz stores meeting audio in the folder you choose.': [
    'NSDesktopFolderUsageDescription',
    'NSDocumentsFolderUsageDescription',
    'NSDownloadsFolderUsageDescription',
  ],
});

// Python sorts by code point; JavaScript's < compares UTF-16 code units.
function compareCodePoint(a, b) {
  const left = Array.from(a, ch => ch.codePointAt(0));
  const right = Array.from(b, ch => ch.codePointAt(0));
  for (let i = 0; i < Math.min(left.length, right.length); i += 1) {
    if (left[i] !== right[i]) return left[i] - right[i];
  }
  return left.length - right.length;
}

export function escapeStringsValue(value) {
  return String(value)
    .replaceAll('\\', '\\\\')
    .replaceAll('"', '\\"')
    .replaceAll('\n', '\\n')
    .replaceAll('\t', '\\t');
}

export function localizedValue(entry, locale, key) {
  const unit = entry?.localizations?.[locale]?.stringUnit?.value;
  return unit || key;
}

export function writeTable(table, catalogPath, destination, headerPath = catalogPath) {
  const catalog = JSON.parse(readFileSync(catalogPath, 'utf8'));
  const strings = catalog.strings ?? {};
  if (table === 'InfoPlist') {
    const missing = Object.keys(INFO_PLIST_KEYS_BY_SOURCE)
      .filter(source => !Object.prototype.hasOwnProperty.call(strings, source))
      .sort(compareCodePoint);
    if (missing.length > 0) {
      throw new Error(`InfoPlist catalog missing mapped source string(s): ${missing.join(', ')}`);
    }
  }
  const sortedKeys = Object.keys(strings).sort(compareCodePoint);
  const posixHeader = String(headerPath).replaceAll('\\', '/');
  for (const locale of LOCALES) {
    const lproj = join(destination, `${locale}.lproj`);
    mkdirSync(lproj, {recursive: true});
    const out = join(lproj, `${table}.strings`);
    const lines = [`/* Generated from ${posixHeader}. Do not edit. */\n`];
    const items = [];
    for (const key of sortedKeys) {
      const value = localizedValue(strings[key], locale, key);
      if (table === 'InfoPlist') {
        const plistKeys = Object.hasOwn(INFO_PLIST_KEYS_BY_SOURCE, key) ? INFO_PLIST_KEYS_BY_SOURCE[key] : [];
        for (const plistKey of plistKeys) {
          items.push([plistKey, value]);
        }
      } else {
        items.push([key, value]);
      }
    }
    items.sort((a, b) => compareCodePoint(a[0], b[0]) || compareCodePoint(a[1], b[1]));
    for (const [key, value] of items) {
      lines.push(`"${escapeStringsValue(key)}" = "${escapeStringsValue(value)}";\n`);
    }
    writeFileSync(out, lines.join(''), 'utf8');
  }
}

export function main(argv = process.argv.slice(2), catalogs = CATALOGS) {
  const destination = argv.length > 0 ? argv[0] : 'dist/Portavoz.app/Contents/Resources';
  const missing = Object.values(catalogs).filter(path => !existsSync(path));
  if (missing.length > 0) {
    process.stderr.write(`missing localization catalog(s): ${missing.join(', ')}\n`);
    return 66;
  }
  for (const [table, catalogPath] of Object.entries(catalogs)) {
    writeTable(table, catalogPath, destination);
  }
  return 0;
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exit(main());
}
