#!/usr/bin/env node
// Emit content-free XCTest identifiers from one private Swift test log.

import {closeSync, openSync, readSync, statSync} from 'node:fs';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const MAXIMUM_LOG_BYTES = 16 * 1024 * 1024;
export const FAILURE_PATTERN = /Test Case '(-\[[^']+\])' failed|error: (-\[[^\]]+\])/g;
export const IDENTIFIER_PATTERN = /^-\[([A-Za-z0-9_.]+) ([A-Za-z0-9_]+)\]$/;

export class FailureSummaryError extends Error {
  constructor(message) {
    super(message);
    this.name = 'FailureSummaryError';
  }
}

export function normalizeIdentifier(raw) {
  const match = IDENTIFIER_PATTERN.exec(raw);
  if (!match) {
    return null;
  }
  return `${match[1]}/${match[2]}`;
}

export function failedTestIdentifiers(text) {
  const ordered = [];
  const seen = new Set();
  for (const match of text.matchAll(FAILURE_PATTERN)) {
    const raw = match[1] || match[2];
    const identifier = normalizeIdentifier(raw);
    if (identifier !== null && !seen.has(identifier)) {
      seen.add(identifier);
      ordered.push(identifier);
    }
  }
  return ordered;
}

export function loadPrivateLog(path) {
  let stats;
  try {
    stats = statSync(path);
  } catch {
    throw new FailureSummaryError('Swift test diagnostic log is unavailable');
  }
  if (!stats.isFile()) {
    throw new FailureSummaryError('Swift test diagnostic log is unavailable');
  }
  let fd;
  try {
    fd = openSync(path, 'r');
    const chunks = [];
    const chunkSize = 64 * 1024;
    let total = 0;
    while (total <= MAXIMUM_LOG_BYTES) {
      const remaining = MAXIMUM_LOG_BYTES + 1 - total;
      const buf = Buffer.allocUnsafe(Math.min(chunkSize, remaining));
      const bytesRead = readSync(fd, buf, 0, buf.length, null);
      if (bytesRead === 0) break;
      chunks.push(buf.subarray(0, bytesRead));
      total += bytesRead;
    }
    if (total === 0 || total > MAXIMUM_LOG_BYTES) {
      throw new FailureSummaryError('Swift test diagnostic log is outside its bound');
    }
    return Buffer.concat(chunks, total).toString('utf8');
  } catch (error) {
    if (error instanceof FailureSummaryError) throw error;
    throw new FailureSummaryError('Swift test diagnostic log could not be read');
  } finally {
    if (fd !== undefined) {
      try { closeSync(fd); } catch {}
    }
  }
}

export function main(argv = process.argv.slice(2), {stderr = process.stderr} = {}) {
  if (argv.length !== 1) {
    stderr.write('usage: swift_test_failure_summary.mjs <private-log>\n');
    return 64;
  }
  let identifiers;
  try {
    identifiers = failedTestIdentifiers(loadPrivateLog(argv[0]));
  } catch (error) {
    if (error instanceof FailureSummaryError) {
      stderr.write(`Swift package failure summary unavailable: ${error.message}\n`);
      return 2;
    }
    throw error;
  }

  stderr.write('Swift package failure summary (content-free):\n');
  if (identifiers.length > 0) {
    for (const identifier of identifiers) {
      stderr.write(`failed_test=${identifier}\n`);
    }
  } else {
    stderr.write('failed_test=unavailable\n');
  }
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
