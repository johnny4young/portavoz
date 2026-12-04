#!/usr/bin/env node
// Write one small, content-free receipt of what a UI lane was asked to run and ran.
// Kept on every run, unlike the large result bundle, so a later gate can verify
// coverage for this exact head and attempt without downloading evidence.

import {appendFileSync, chmodSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync} from 'node:fs';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const SCHEMA_VERSION = 1;
export const CASE_KEYS = Object.freeze(['durationSeconds', 'identifier', 'result']);

export function runtimeBudgetKey(selector) {
  return `${selector.split('/').slice(1).join('/')}()`;
}

function sortKeysDeep(value) {
  if (typeof value === 'number' && !Number.isFinite(value)) {
    throw new RangeError('Receipt cannot contain NaN or Infinity');
  }
  if (Array.isArray(value)) {
    return value.map(sortKeysDeep);
  }
  if (value !== null && typeof value === 'object') {
    return Object.fromEntries(
      Object.keys(value).sort().map(key => [key, sortKeysDeep(value[key])]),
    );
  }
  return value;
}

export function writeReceipt(filePath, receipt) {
  const parent = dirname(filePath);
  mkdirSync(parent, {recursive: true, mode: 0o700});
  chmodSync(parent, 0o700);
  const temporary = join(parent, `.${basename(filePath)}.${process.pid}.tmp`);
  try {
    const serialized = `${JSON.stringify(sortKeysDeep(receipt), null, 2)}\n`;
    writeFileSync(temporary, serialized, {encoding: 'utf8', mode: 0o600});
    chmodSync(temporary, 0o600);
    renameSync(temporary, filePath);
  } finally {
    rmSync(temporary, {force: true});
  }
}

function splitTokens(value) {
  return String(value ?? '').trim().split(/\s+/).filter(Boolean);
}

export function laneReceipt({
  locale,
  sha,
  attempt,
  toolchain,
  outcome,
  tests = '',
  deferred = 0,
  cut = '',
  scopeUnknown = false,
  runtime = null,
}) {
  const selected = new Map();
  for (const selector of splitTokens(tests)) {
    selected.set(runtimeBudgetKey(selector), selector);
  }
  const executed = (runtime?.tests ?? []).map(entry => ({
    durationSeconds: entry.durationSeconds,
    identifier: entry.identifier,
    result: entry.result,
  }));
  const ran = new Set(executed.map(entry => entry.identifier));
  return {
    schemaVersion: SCHEMA_VERSION,
    locale,
    sha,
    attempt,
    toolchain,
    outcome,
    selection: {
      selected: [...selected.values()].sort(),
      deferred,
      cut: splitTokens(cut).sort(),
      scopeUnknown,
    },
    runtimeReceiptPresent: runtime !== null,
    testDurationSeconds: runtime ? (runtime.testDurationSeconds ?? null) : null,
    executed,
    notExecuted: [...selected.entries()]
      .filter(([key]) => !ran.has(key))
      .map(([, selector]) => selector)
      .sort(),
  };
}

export function isComplete(receipt) {
  return (
    receipt.outcome === 'success'
    && receipt.runtimeReceiptPresent === true
    && receipt.notExecuted.length === 0
    && receipt.executed.every(entry => entry.result === 'Passed')
  );
}

export function readRuntime(filePath) {
  let document;
  try {
    document = JSON.parse(readFileSync(filePath, 'utf8'));
  } catch {
    return null;
  }
  if (!document || typeof document !== 'object' || Array.isArray(document)) {
    return null;
  }
  const cases = document.tests;
  if (!Array.isArray(cases)) {
    return null;
  }
  for (const entry of cases) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
      return null;
    }
    if (!CASE_KEYS.every(key => Object.hasOwn(entry, key))) {
      return null;
    }
  }
  return document;
}

function parseArgs(argv) {
  const allowed = new Set([
    '--locale', '--results', '--sha', '--attempt', '--toolchain', '--outcome',
    '--tests', '--deferred', '--cut', '--scope-unknown', '--github-output',
  ]);
  const required = ['--locale', '--results', '--sha', '--attempt', '--toolchain', '--outcome'];
  const parsed = {};
  for (let i = 0; i < argv.length; i += 2) {
    const flag = argv[i];
    const value = argv[i + 1];
    if (!allowed.has(flag) || value === undefined || flag in parsed) {
      throw new Error(`Invalid or duplicate argument: ${flag ?? ''}`);
    }
    parsed[flag] = value;
  }
  for (const flag of required) {
    if (!(flag in parsed)) {
      throw new Error(`Missing required argument: ${flag}`);
    }
  }
  if (!/^-?\d+$/.test(parsed['--attempt'])) {
    throw new Error(`Invalid --attempt: ${parsed['--attempt']}`);
  }
  const deferredRaw = parsed['--deferred'] ?? '0';
  if (!/^-?\d+$/.test(deferredRaw)) {
    throw new Error(`Invalid --deferred: ${deferredRaw}`);
  }
  const scopeUnknownRaw = parsed['--scope-unknown'] ?? 'false';
  if (scopeUnknownRaw !== 'true' && scopeUnknownRaw !== 'false') {
    throw new Error(`Invalid --scope-unknown: ${scopeUnknownRaw}`);
  }
  return {
    locale: parsed['--locale'],
    results: parsed['--results'],
    sha: parsed['--sha'],
    attempt: Number(parsed['--attempt']),
    toolchain: parsed['--toolchain'].trim(),
    outcome: parsed['--outcome'],
    tests: parsed['--tests'] ?? '',
    deferred: Number(deferredRaw),
    cut: parsed['--cut'] ?? '',
    scopeUnknown: scopeUnknownRaw === 'true',
    githubOutput: parsed['--github-output'] ?? null,
  };
}

export function main(argv = process.argv.slice(2)) {
  const args = parseArgs(argv);
  const receipt = laneReceipt({
    locale: args.locale,
    sha: args.sha,
    attempt: args.attempt,
    toolchain: args.toolchain,
    outcome: args.outcome,
    tests: args.tests,
    deferred: args.deferred,
    cut: args.cut,
    scopeUnknown: args.scopeUnknown,
    runtime: readRuntime(join(args.results, `${args.locale}-runtime.json`)),
  });
  writeReceipt(join(args.results, `${args.locale}-lane.json`), receipt);
  if (args.githubOutput) {
    appendFileSync(args.githubOutput, `complete=${isComplete(receipt) ? 'true' : 'false'}\n`, 'utf8');
  }
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
