#!/usr/bin/env node
// Copy a UI run's `pr-*` screenshots out of its result bundle for the PR artifact.
// Evidence only: a run with no bundle or no such screenshot still succeeds, so this
// step never changes a lane's outcome.

import {execFileSync} from 'node:child_process';
import {copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const PREFIX = 'pr-';
export const MAX_SCREENSHOTS = 6;
export const EXPORT_TIMEOUT_SECONDS = 60;
export const NAME = /^pr-[a-z0-9-]+$/;

export function selectedAttachments(manifest) {
  if (!Array.isArray(manifest)) {
    throw new TypeError('manifest must be a list');
  }
  const found = new Map();
  for (const testEntry of manifest) {
    const attachments = testEntry?.attachments ?? [];
    if (!Array.isArray(attachments)) {
      throw new TypeError('attachments must be a list');
    }
    for (const attachment of attachments) {
      const suggested = typeof attachment?.suggestedHumanReadableName === 'string'
        ? attachment.suggestedHumanReadableName : '';
      const exported = typeof attachment?.exportedFileName === 'string'
        ? attachment.exportedFileName : '';
      const name = suggested.split('_', 1)[0];
      if (NAME.test(name) && exported.endsWith('.png') && !found.has(name)) {
        found.set(name, exported);
      }
    }
  }
  return Object.fromEntries(
    [...found.entries()].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)).slice(0, MAX_SCREENSHOTS),
  );
}

function isDirectory(path) {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

export function exportScreenshots(result, output, {exec = execFileSync, stdout = process.stdout} = {}) {
  if (!isDirectory(result)) {
    stdout.write(`No result bundle at ${result}.\n`);
    return 0;
  }
  const scratch = mkdtempSync(join(tmpdir(), 'pr-screenshots-'));
  try {
    exec('xcrun', ['xcresulttool', 'export', 'attachments', '--path', String(result), '--output-path', scratch], {
      timeout: EXPORT_TIMEOUT_SECONDS * 1000,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    const manifest = JSON.parse(readFileSync(join(scratch, 'manifest.json'), 'utf8'));
    const selected = selectedAttachments(manifest);
    mkdirSync(output, {recursive: true});
    for (const [name, exported] of Object.entries(selected)) {
      copyFileSync(join(scratch, exported), join(output, `${name}.png`));
    }
    const count = Object.keys(selected).length;
    stdout.write(`Recorded ${count} PR screenshots.\n`);
    return count;
  } finally {
    rmSync(scratch, {recursive: true, force: true});
  }
}

function parseArgs(argv) {
  const parsed = {};
  for (let i = 0; i < argv.length; i += 2) {
    const flag = argv[i];
    const value = argv[i + 1];
    if (!['--result', '--output'].includes(flag) || value === undefined || flag in parsed) {
      throw new Error('Usage: pr_screenshots.mjs --result <xcresult> --output <dir>');
    }
    parsed[flag] = value;
  }
  if (!parsed['--result'] || !parsed['--output']) {
    throw new Error('Missing required --result or --output');
  }
  return {result: parsed['--result'], output: parsed['--output']};
}

export function main(argv = process.argv.slice(2), {exec = execFileSync, stdout = process.stdout, stderr = process.stderr} = {}) {
  const {result, output} = parseArgs(argv);
  try {
    exportScreenshots(result, output, {exec, stdout});
  } catch (error) {
    stderr.write(`::warning title=PR screenshots::${error?.message ?? error}\n`);
  }
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
