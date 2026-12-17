#!/usr/bin/env node
/** Fail-closed validation for accelerated long-capture evidence. */

import {readFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const COMMIT = /^[0-9a-f]{40}$/;
export const TOP_LEVEL_KEYS = new Set([
  'schemaVersion',
  'generatedAt',
  'buildConfiguration',
  'sourceCommit',
  'contentSource',
  'host',
  'configuration',
  'channels',
  'result',
]);
export const HOST_KEYS = new Set([
  'operatingSystem',
  'architecture',
  'physicalMemoryBytes',
]);
export const CONFIGURATION_KEYS = new Set([
  'requestedDurationSeconds',
  'sampleRate',
  'chunkFrames',
  'expectedFramesPerChannel',
  'logicalChunksPerChannel',
  'canonicalThreeHourRun',
]);
export const CHANNEL_KEYS = new Set([
  'id',
  'expectedFrames',
  'acceptedFrames',
  'publishedFrames',
  'durationSeconds',
  'byteCount',
  'healthStatus',
]);
export const RESULT_KEYS = new Set([
  'passed',
  'driftFrames',
  'captureWallDurationMilliseconds',
  'stopWallDurationMilliseconds',
  'baselineHeapBytesInUse',
  'peakHeapBytesInUse',
  'incrementalPeakHeapBytesInUse',
  'maximumIncrementalHeapBytesInUse',
  'endingHeapBytesInUse',
]);

export class EvidenceError extends Error {
  constructor(message, options) {
    super(message, options);
    this.name = 'EvidenceError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function exactKeys(value, expected, label) {
  if (!isPlainObject(value)) {
    throw new EvidenceError(`${label} must have the exact schema`);
  }
  const actual = Object.keys(value);
  if (actual.length !== expected.size || actual.some((key) => !expected.has(key))) {
    throw new EvidenceError(`${label} must have the exact schema`);
  }
  return value;
}

function integer(value, label, minimum = 0) {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < minimum) {
    throw new EvidenceError(`${label} must be an integer >= ${minimum}`);
  }
  return value;
}

function finite(value, label, minimum = 0) {
  if (typeof value !== 'number') {
    throw new EvidenceError(`${label} must be numeric`);
  }
  if (!Number.isFinite(value) || value < minimum) {
    throw new EvidenceError(`${label} must be finite and >= ${minimum}`);
  }
  return value;
}

function boundedString(value, label, maximum = 256) {
  if (typeof value !== 'string' || value.length === 0 || value.length > maximum) {
    throw new EvidenceError(`${label} must be a nonempty bounded string`);
  }
  return value;
}

function validateIsoTimestampWithOffset(raw) {
  const isoPattern =
    /^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(Z|[+-]\d{2}:\d{2})$/;
  if (!isoPattern.test(raw)) {
    throw new EvidenceError('generatedAt must include an offset');
  }
  const normalized = raw.includes(' ') ? raw.replace(' ', 'T') : raw;
  const parsed = Date.parse(normalized);
  if (Number.isNaN(parsed)) {
    throw new EvidenceError('generatedAt must be ISO-8601');
  }
  const [year, month, day] = normalized.slice(0, 10).split('-').map(Number);
  const check = new Date(Date.UTC(year, month - 1, day));
  if (
    check.getUTCFullYear() !== year
    || check.getUTCMonth() + 1 !== month
    || check.getUTCDate() !== day
  ) {
    throw new EvidenceError('generatedAt must be ISO-8601');
  }
}

export function validateReport(document, expectedCommit) {
  if (typeof expectedCommit !== 'string' || !COMMIT.test(expectedCommit)) {
    throw new EvidenceError('expected commit must be a lowercase 40-character SHA');
  }
  const report = exactKeys(document, TOP_LEVEL_KEYS, 'report');
  if (report.schemaVersion !== 1) {
    throw new EvidenceError('unexpected schemaVersion');
  }
  if (report.buildConfiguration !== 'release') {
    throw new EvidenceError('evidence must come from a Release build');
  }
  if (report.sourceCommit !== expectedCommit) {
    throw new EvidenceError('report is not bound to the requested source commit');
  }
  if (report.contentSource !== 'synthetic-only') {
    throw new EvidenceError('contentSource must be synthetic-only');
  }

  const generatedAt = boundedString(report.generatedAt, 'generatedAt', 64);
  validateIsoTimestampWithOffset(generatedAt);

  const host = exactKeys(report.host, HOST_KEYS, 'host');
  boundedString(host.operatingSystem, 'host.operatingSystem');
  boundedString(host.architecture, 'host.architecture', 64);
  integer(host.physicalMemoryBytes, 'host.physicalMemoryBytes', 1);

  const configuration = exactKeys(report.configuration, CONFIGURATION_KEYS, 'configuration');
  if (configuration.requestedDurationSeconds !== 10_800) {
    throw new EvidenceError('canonical evidence must simulate exactly three hours');
  }
  if (configuration.sampleRate !== 16_000) {
    throw new EvidenceError('canonical evidence must use 16 kHz PCM');
  }
  const chunkFrames = integer(configuration.chunkFrames, 'chunkFrames', 1);
  if (chunkFrames > 16_000) {
    throw new EvidenceError('chunkFrames exceeds one second');
  }
  const expectedFrames = 10_800 * 16_000;
  if (configuration.expectedFramesPerChannel !== expectedFrames) {
    throw new EvidenceError('expectedFramesPerChannel is inconsistent');
  }
  const expectedChunks = Math.floor((expectedFrames + chunkFrames - 1) / chunkFrames);
  if (configuration.logicalChunksPerChannel !== expectedChunks) {
    throw new EvidenceError('logicalChunksPerChannel is inconsistent');
  }
  if (configuration.canonicalThreeHourRun !== true) {
    throw new EvidenceError('canonicalThreeHourRun must be true');
  }

  const channels = report.channels;
  if (!Array.isArray(channels) || channels.length !== 2) {
    throw new EvidenceError('exactly two channel rows are required');
  }
  const identifiers = [];
  for (let index = 0; index < channels.length; index += 1) {
    const channel = exactKeys(channels[index], CHANNEL_KEYS, `channels[${index}]`);
    const identifier = channel.id;
    if (identifier !== 'microphone' && identifier !== 'system') {
      throw new EvidenceError('channel id is outside the closed contract');
    }
    identifiers.push(identifier);
    for (const key of ['expectedFrames', 'acceptedFrames', 'publishedFrames']) {
      if (channel[key] !== expectedFrames) {
        throw new EvidenceError(`${identifier}.${key} does not conserve frames`);
      }
    }
    if (finite(channel.durationSeconds, `${identifier}.durationSeconds`) !== 10_800) {
      throw new EvidenceError(`${identifier} duration is not three hours`);
    }
    if (integer(channel.byteCount, `${identifier}.byteCount`, 1) <= expectedFrames * 2) {
      throw new EvidenceError(`${identifier} file is smaller than its PCM payload`);
    }
    if (channel.healthStatus !== 'healthy') {
      throw new EvidenceError(`${identifier} publication is not healthy`);
    }
  }
  if (identifiers[0] !== 'microphone' || identifiers[1] !== 'system') {
    throw new EvidenceError('channels must be unique and canonical-order');
  }

  const result = exactKeys(report.result, RESULT_KEYS, 'result');
  if (result.passed !== true || result.driftFrames !== 0) {
    throw new EvidenceError('capture did not pass with zero frame drift');
  }
  finite(result.captureWallDurationMilliseconds, 'capture wall time');
  finite(result.stopWallDurationMilliseconds, 'Stop wall time');
  const baseline = integer(result.baselineHeapBytesInUse, 'baseline heap', 1);
  const peak = integer(result.peakHeapBytesInUse, 'peak heap', 1);
  const incremental = integer(result.incrementalPeakHeapBytesInUse, 'incremental peak heap');
  const maximumIncremental = integer(
    result.maximumIncrementalHeapBytesInUse,
    'maximum incremental heap',
    1,
  );
  const ending = integer(result.endingHeapBytesInUse, 'ending heap', 1);
  if (peak < baseline || incremental !== peak - baseline) {
    throw new EvidenceError('heap evidence is inconsistent');
  }
  if (ending > peak) {
    throw new EvidenceError('ending heap exceeds the observed peak');
  }
  if (maximumIncremental !== 16 * 1024 ** 2 || incremental > maximumIncremental) {
    throw new EvidenceError('duration-invariant heap bound was exceeded');
  }
}

export function mainFromArgs(
  argv = process.argv.slice(2),
  {stdout = process.stdout, stderr = process.stderr} = {},
) {
  let reportPath = null;
  let commit = null;
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (token === '--report' && index + 1 < argv.length) {
      index += 1;
      reportPath = argv[index];
    } else if (token.startsWith('--report=')) {
      reportPath = token.slice('--report='.length);
    } else if (token === '--commit' && index + 1 < argv.length) {
      index += 1;
      commit = argv[index];
    } else if (token.startsWith('--commit=')) {
      commit = token.slice('--commit='.length);
    } else {
      stderr.write(`long-capture-evidence: error: unrecognized argument: ${token}\n`);
      return 2;
    }
  }
  if (!reportPath || !commit) {
    stderr.write('long-capture-evidence: error: --report and --commit are required\n');
    return 2;
  }
  try {
    const raw = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(reportPath));
    const document = JSON.parse(raw);
    validateReport(document, commit);
  } catch (error) {
    if (
      error instanceof EvidenceError
      || error instanceof SyntaxError
      || error instanceof TypeError
      || (error instanceof Error && typeof error.code === 'string')
    ) {
      stderr.write(`long-capture-evidence: error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
  stdout.write(`Long-capture evidence verified: ${reportPath}\n`);
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = mainFromArgs();
}
