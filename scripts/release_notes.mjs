#!/usr/bin/env node
// Render one release's section of CHANGELOG.md as the HTML fragment Sparkle embeds.

import {readFileSync, writeFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

// Everything else would reach the update window as raw text or end the list early.
export const UNSUPPORTED = /^(?:#|\s+\S)|\]\(/;

export class ReleaseNotesError extends Error {}

function escapeRegExp(text) {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function escapeHtml(text) {
  return text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
}

export function section(changelog, version) {
  const heading = new RegExp(`^## ${escapeRegExp(version)} — \\S`);
  const lines = changelog.split('\n');
  const start = lines.findIndex(line => heading.test(line));
  if (start === -1) {
    throw new ReleaseNotesError(`CHANGELOG.md has no section for ${version}`);
  }
  const body = [];
  for (let i = start + 1; i < lines.length; i += 1) {
    if (lines[i].startsWith('## ')) {
      break;
    }
    body.push(lines[i]);
  }
  return body;
}

export function inline(text) {
  let escaped = escapeHtml(text);
  escaped = escaped.replace(/\*\*([^\n]+?)\*\*/g, '<strong>$1</strong>');
  return escaped.replace(/`([^\n]+?)`/g, '<code>$1</code>');
}

export function render(changelog, version) {
  const output = [];
  let inList = false;
  for (const line of section(changelog, version)) {
    if (UNSUPPORTED.test(line)) {
      throw new ReleaseNotesError(
        `CHANGELOG.md section for ${version} has Markdown the notes cannot show: ${line}`,
      );
    }
    const stripped = line.trim();
    if (stripped.startsWith('- ')) {
      if (!inList) {
        output.push('<ul>');
        inList = true;
      }
      output.push(`<li>${inline(stripped.slice(2))}</li>`);
      continue;
    }
    if (inList) {
      output.push('</ul>');
      inList = false;
    }
    if (stripped) {
      output.push(`<p>${inline(stripped)}</p>`);
    }
  }
  if (inList) {
    output.push('</ul>');
  }
  if (output.length === 0) {
    throw new ReleaseNotesError(`CHANGELOG.md has an empty section for ${version}`);
  }
  return `${output.join('\n')}\n`;
}

function parseArgs(argv) {
  const options = {};
  for (let i = 0; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--changelog' || token === '--version' || token === '--output') {
      if (i + 1 >= argv.length) {
        throw new ReleaseNotesError(`missing value for ${token}`);
      }
      options[token.slice(2)] = argv[i + 1];
      i += 1;
    } else if (token.startsWith('--changelog=')) {
      options.changelog = token.slice('--changelog='.length);
    } else if (token.startsWith('--version=')) {
      options.version = token.slice('--version='.length);
    } else if (token.startsWith('--output=')) {
      options.output = token.slice('--output='.length);
    } else {
      throw new ReleaseNotesError(`unexpected argument: ${token}`);
    }
  }
  for (const required of ['changelog', 'version', 'output']) {
    if (!options[required]) {
      throw new ReleaseNotesError(`missing required option --${required}`);
    }
  }
  return options;
}

export function main(argv = process.argv.slice(2)) {
  try {
    const options = parseArgs(argv);
    const changelogBytes = readFileSync(options.changelog);
    const changelogText = new TextDecoder('utf-8', {fatal: true}).decode(changelogBytes);
    const notes = render(changelogText, options.version);
    writeFileSync(options.output, notes, 'utf8');
  } catch (error) {
    process.stderr.write(`error: ${error instanceof Error ? error.message : String(error)}\n`);
    return 64;
  }
  return 0;
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exit(main());
}
