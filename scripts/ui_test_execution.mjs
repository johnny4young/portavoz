#!/usr/bin/env node
// Write a content-free classification of one hosted XCUITest invocation.

import { createHash } from 'node:crypto';
import {
  chmodSync,
  closeSync,
  existsSync,
  fchmodSync,
  fsyncSync,
  linkSync,
  mkdirSync,
  openSync,
  readFileSync,
  rmSync,
  statSync,
  writeSync,
} from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

export const SCHEMA_VERSION = 1;
export const SUPPORTED_LOCALES = new Set(['default', 'en', 'es']);
export const MAXIMUM_LOG_BYTES = 64 * 1024 * 1024;
export const INTERRUPTION_SIGNATURE = Buffer.from(
  'PORTAVOZ_UI_INTERRUPTION_BLOCKED cleanup=',
  'utf8',
);
export const HOST_INFRASTRUCTURE_SIGNATURES = Object.freeze({
  'automation-mode-timeout': Buffer.from(
    'Timed out while enabling automation mode',
    'utf8',
  ),
});

export class ExecutionError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ExecutionError';
  }
}

export function exactInteger(value, label, { minimum, maximum }) {
  const trimmed = typeof value === 'string' ? value.trim() : '';
  if (!/^[+-]?\d+$/.test(trimmed)) {
    throw new ExecutionError(`${label} must be an integer`);
  }
  const parsed = Number.parseInt(trimmed, 10);
  if (!Number.isSafeInteger(parsed)) {
    throw new ExecutionError(`${label} must be an integer`);
  }
  if (parsed < minimum || parsed > maximum) {
    throw new ExecutionError(`${label} must be within ${minimum}...${maximum}`);
  }
  return parsed;
}

function parseStrictJsonObject(raw) {
  // Only the document's own caseCount is typed; a nested namesake is not.
  const holders = [];
  const parsed = JSON.parse(raw, function typed(key, value, context) {
    if (key === 'caseCount' && typeof value === 'number' && !/^-?\d+$/.test(context.source)) {
      holders.push(this);
    }
    return value;
  });
  return { parsed, invalidInt: holders.includes(parsed) };
}

export function runtimeCaseCount(path) {
  let stats;
  try {
    stats = statSync(path);
  } catch {
    return null;
  }
  if (!stats.isFile()) return null;

  let document;
  try {
    const raw = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(readFileSync(path));
    const { parsed, invalidInt } = parseStrictJsonObject(raw);
    if (invalidInt) return null;
    document = parsed;
  } catch {
    return null;
  }
  if (!document || typeof document !== 'object' || Array.isArray(document)) {
    return null;
  }
  const count = document.caseCount;
  const cases = document.tests;
  if (
    typeof count !== 'number'
    || !Number.isInteger(count)
    || count < 0
    || !Array.isArray(cases)
    || cases.length !== count
  ) {
    return null;
  }
  return count;
}

export function readLog(path) {
  let stats;
  try {
    stats = statSync(path);
  } catch {
    throw new ExecutionError('XCUITest log is unreadable');
  }
  if (!stats.isFile()) {
    throw new ExecutionError('XCUITest log is unreadable');
  }
  if (stats.size > MAXIMUM_LOG_BYTES) {
    throw new ExecutionError('XCUITest log exceeds the size limit');
  }
  try {
    return readFileSync(path);
  } catch {
    throw new ExecutionError('XCUITest log is unreadable');
  }
}

export function classify({
  exitStatus,
  resultBundlePresent,
  runtimeReceiptPresent,
  runtimeCases,
  log,
}) {
  const bytes = Buffer.isBuffer(log) ? log : Buffer.from(log, 'utf8');
  // A runner can restart after the safety stop and print a zero-test success.
  // Neither that summary nor a later exit 0 qualifies an interrupted journey.
  if (bytes.includes(INTERRUPTION_SIGNATURE)) {
    return ['evidence-failure', null];
  }
  const hasExecutedCases = runtimeCases !== null && runtimeCases > 0;
  if (exitStatus === 0) {
    if (resultBundlePresent && runtimeReceiptPresent && hasExecutedCases) {
      return ['completed', null];
    }
    return ['evidence-failure', null];
  }
  if (runtimeReceiptPresent) {
    // A surviving but unusable receipt is not proof of a pre-case failure.
    return [hasExecutedCases ? 'test-failure' : 'evidence-failure', null];
  }
  const matching = Object.entries(HOST_INFRASTRUCTURE_SIGNATURES)
    .filter(([, signature]) => bytes.includes(signature))
    .map(([code]) => code);
  if (matching.length === 1) {
    return ['known-host-infrastructure', matching[0]];
  }
  return ['unclassified-failure', null];
}

function sortKeys(value) {
  if (Array.isArray(value)) return value.map(sortKeys);
  if (value !== null && typeof value === 'object') {
    const ordered = {};
    for (const key of Object.keys(value).sort()) {
      ordered[key] = sortKeys(value[key]);
    }
    return ordered;
  }
  return value;
}

export function writeNewAtomic(path, document) {
  const parent = dirname(path);
  mkdirSync(parent, { recursive: true, mode: 0o700 });
  const payload = Buffer.from(`${JSON.stringify(sortKeys(document))}\n`, 'utf8');
  let temporary = null;
  let fd = null;
  try {
    for (let attempt = 0; attempt < 32; attempt += 1) {
      const candidate = join(
        parent,
        `.${basename(path)}.${process.pid}.${Date.now()}.${Math.random().toString(16).slice(2, 10)}`,
      );
      try {
        fd = openSync(candidate, 'wx', 0o600);
        temporary = candidate;
        break;
      } catch (error) {
        if (error?.code !== 'EEXIST') throw error;
      }
    }
    if (fd === null || temporary === null) {
      throw new ExecutionError('unable to allocate temporary execution receipt');
    }
    fchmodSync(fd, 0o600);
    writeSync(fd, payload);
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    if (existsSync(path)) {
      throw new ExecutionError('execution receipt already exists');
    }
    try {
      linkSync(temporary, path);
    } catch (error) {
      if (error?.code === 'EEXIST') {
        throw new ExecutionError('execution receipt already exists');
      }
      throw error;
    }
    chmodSync(path, 0o600);
  } finally {
    if (fd !== null) {
      try { closeSync(fd); } catch {}
    }
    if (temporary !== null) {
      rmSync(temporary, { force: true });
    }
  }
}

function parseCliArgs(argv) {
  const { values } = parseArgs({
    args: argv,
    strict: true,
    allowPositionals: false,
    options: {
      locale: { type: 'string' },
      'selector-count': { type: 'string' },
      'exit-status': { type: 'string' },
      log: { type: 'string' },
      result: { type: 'string' },
      'runtime-receipt': { type: 'string' },
      output: { type: 'string' },
    },
  });
  for (const required of [
    'locale',
    'selector-count',
    'exit-status',
    'log',
    'result',
    'runtime-receipt',
    'output',
  ]) {
    if (values[required] === undefined) {
      throw new TypeError(`missing required option --${required}`);
    }
  }
  return values;
}

function isDirectory(path) {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

function isFile(path) {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

export function main(argv = process.argv.slice(2)) {
  let values;
  try {
    values = parseCliArgs(argv);
  } catch (error) {
    console.error(error.message);
    return 2;
  }

  if (!SUPPORTED_LOCALES.has(values.locale)) {
    console.error('unsupported XCUITest locale');
    return 2;
  }

  let exitStatus;
  let classification;
  let log;
  try {
    const selectorCount = exactInteger(values['selector-count'], 'selector count', {
      minimum: 0,
      maximum: 10_000,
    });
    exitStatus = exactInteger(values['exit-status'], 'exit status', {
      minimum: 0,
      maximum: 255,
    });
    log = readLog(values.log);
    const resultPresent = isDirectory(values.result);
    const runtimePresent = isFile(values['runtime-receipt']);
    const cases = runtimeCaseCount(values['runtime-receipt']);
    let signature;
    [classification, signature] = classify({
      exitStatus,
      resultBundlePresent: resultPresent,
      runtimeReceiptPresent: runtimePresent,
      runtimeCases: cases,
      log,
    });
    const document = {
      classification,
      failureSignature: signature,
      locale: values.locale,
      logSHA256: createHash('sha256').update(log).digest('hex'),
      resultBundlePresent: resultPresent,
      runtimeReceiptPresent: runtimePresent,
      schemaVersion: SCHEMA_VERSION,
      selectorCount,
      xcodebuildExitStatus: exitStatus,
    };
    writeNewAtomic(values.output, document);
  } catch (error) {
    if (error instanceof ExecutionError) {
      console.error(`UI execution classification failed: ${error.message}`);
      return 2;
    }
    throw error;
  }

  console.log(`XCUITest execution: ${values.locale} ${classification} (exit ${exitStatus}).`);
  // Preserve the raw log and fail local runners too, even if Xcode's restarted
  // worker reported success. Other classified failures retain the writer's
  // existing successful-receipt contract.
  return log.includes(INTERRUPTION_SIGNATURE) ? 2 : 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exit(main());
}
