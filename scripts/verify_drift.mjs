#!/usr/bin/env node
// M1 acceptance check: cumulative clock drift between capture channels.
//
// Usage:
//   node scripts/verify_drift.mjs microphone.wav system.wav [--threshold-ms 50]
//
// Cross-correlates RMS envelopes of a window near the START of both files and a
// window near the END:
//   lag_start = mic-vs-system offset at the beginning
//   lag_end   = mic-vs-system offset at the end
//   drift     = |lag_end - lag_start|
// Constant offsets cancel out; cumulative clock divergence must stay < 50 ms over 30 minutes.

import {execFileSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

export const COARSE_HOP_MS = 5;
export const FINE_HOP_MS = 1;
// Core Audio process taps align to the shared session host clock via
// `.initialOffset`, so normal recordings start near zero lag; keeping a ±5 s
// search window still catches legacy recordings or coarse hardware skew.
export const MAX_LAG_MS = 5000;
export const FINE_SPAN_MS = 15;

export const USAGE = `Usage: node scripts/verify_drift.mjs microphone.wav system.wav [--threshold-ms 50]`;

export class DriftVerificationError extends Error {}

export function parseWavBuffer(buffer, label = 'audio.wav') {
  if (
    buffer.length < 12 ||
    buffer.subarray(0, 4).toString('ascii') !== 'RIFF' ||
    buffer.subarray(8, 12).toString('ascii') !== 'WAVE'
  ) {
    throw new DriftVerificationError(`${label}: not a RIFF/WAVE file`);
  }

  let channels = null;
  let rate = null;
  let bitsPerSample = null;
  let dataSlice = null;
  let offset = 12;

  while (offset + 8 <= buffer.length) {
    const chunkId = buffer.subarray(offset, offset + 4).toString('ascii');
    const chunkSize = buffer.readUInt32LE(offset + 4);
    const dataStart = offset + 8;
    // Like Python's wave module, read the samples a short data chunk holds.
    const dataEnd = chunkId === 'data' ? Math.min(dataStart + chunkSize, buffer.length) : dataStart + chunkSize;
    if (dataEnd > buffer.length) {
      throw new DriftVerificationError(`${label}: truncated ${chunkId} chunk`);
    }
    if (chunkId === 'fmt ') {
      if (chunkSize < 16) {
        throw new DriftVerificationError(`${label}: invalid fmt chunk`);
      }
      const audioFormat = buffer.readUInt16LE(dataStart);
      if (audioFormat !== 1 && audioFormat !== 0xfffe) {
        throw new DriftVerificationError(`${label}: expected PCM format, got ${audioFormat}`);
      }
      channels = buffer.readUInt16LE(dataStart + 2);
      rate = buffer.readUInt32LE(dataStart + 4);
      bitsPerSample = buffer.readUInt16LE(dataStart + 14);
    } else if (chunkId === 'data') {
      dataSlice = buffer.subarray(dataStart, dataEnd);
    }
    offset = dataEnd + (chunkSize % 2);
  }

  if (channels === null || rate === null || bitsPerSample === null || dataSlice === null) {
    throw new DriftVerificationError(`${label}: missing fmt or data chunk`);
  }
  if (bitsPerSample !== 16) {
    throw new DriftVerificationError(`${label}: expected 16-bit PCM, got ${bitsPerSample}-bit`);
  }
  if (channels < 1) {
    throw new DriftVerificationError(`${label}: invalid channel count ${channels}`);
  }

  const totalSamples = Math.floor(dataSlice.length / 2);
  const frameCount = Math.floor(totalSamples / channels);
  const mono = new Int16Array(frameCount);
  const strideBytes = channels * 2;
  for (let i = 0; i < frameCount; i += 1) {
    mono[i] = dataSlice.readInt16LE(i * strideBytes);
  }
  return {rate, samples: mono};
}

export function readMonoWav(filePath) {
  if (filePath.endsWith('.caf')) {
    const dir = mkdtempSync(join(tmpdir(), 'verify-drift-'));
    try {
      const converted = join(dir, 'converted.wav');
      execFileSync('afconvert', ['-f', 'WAVE', '-d', 'LEI16', filePath, converted], {
        stdio: ['ignore', 'pipe', 'pipe'],
      });
      return parseWavBuffer(readFileSync(converted), filePath);
    } finally {
      rmSync(dir, {recursive: true, force: true});
    }
  }
  return parseWavBuffer(readFileSync(filePath), filePath);
}

export function envelope(samples, rate, hopMs, startS, lengthS) {
  const hop = Math.trunc((rate * hopMs) / 1000);
  if (hop < 1) {
    throw new DriftVerificationError(`sample rate ${rate} Hz is too low for a ${hopMs} ms hop`);
  }
  const begin = Math.trunc(startS * rate);
  const end = Math.min(begin + Math.trunc(lengthS * rate), samples.length);
  const count = hop > 0 && end - hop > begin ? Math.ceil((end - hop - begin) / hop) : 0;
  const out = new Float64Array(count);
  let sum = 0;
  let index = 0;
  for (let i = begin; i < end - hop; i += hop) {
    let acc = 0;
    for (let j = i; j < i + hop; j += 1) {
      const value = j >= 0 && j < samples.length ? samples[j] : 0;
      acc += value >= 0 ? value : -value;
    }
    const meanWindow = acc / hop;
    out[index] = meanWindow;
    sum += meanWindow;
    index += 1;
  }
  const mean = count > 0 ? sum / count : 0.0;
  for (let i = 0; i < count; i += 1) {
    out[i] -= mean;
  }
  return out;
}

export function bestLagMs(
  mic,
  micRate,
  system,
  systemRate,
  windowStartS,
  windowS,
  hopMs,
  centerMs,
  spanMs,
) {
  const lagMin = centerMs - spanMs;
  const lagMax = centerMs + spanMs;
  const regionStartS = windowStartS + lagMin / 1000;
  const regionLenS = windowS + (lagMax - lagMin) / 1000;

  const a = envelope(mic, micRate, hopMs, windowStartS, windowS);
  const b = envelope(system, systemRate, hopMs, regionStartS, regionLenS);
  const lags = b.length - a.length;
  if (a.length === 0 || lags < 1) {
    throw new DriftVerificationError(
      'window falls outside one of the files — recording too short?',
    );
  }

  let bestScore = -Infinity;
  let bestIndex = 0;
  for (let offset = 0; offset < lags; offset += 1) {
    let score = 0.0;
    for (let i = 0; i < a.length; i += 1) {
      score += a[i] * b[offset + i];
    }
    if (score > bestScore) {
      bestScore = score;
      bestIndex = offset;
    }
  }
  return lagMin + bestIndex * hopMs;
}

export function measureLag(
  mic,
  micRate,
  system,
  systemRate,
  windowStartS,
  windowS,
  onWarning = message => process.stderr.write(`${message}\n`),
) {
  const coarse = bestLagMs(
    mic,
    micRate,
    system,
    systemRate,
    windowStartS,
    windowS,
    COARSE_HOP_MS,
    0,
    MAX_LAG_MS,
  );
  if (Math.abs(coarse) >= MAX_LAG_MS - COARSE_HOP_MS) {
    onWarning(
      `warning: lag at t=${windowStartS.toFixed(0)}s hit the ±${MAX_LAG_MS} ms ` +
        'search edge — the real offset is likely outside the range and the ' +
        'drift figure is unreliable; raise MAX_LAG_MS',
    );
  }
  return bestLagMs(
    mic,
    micRate,
    system,
    systemRate,
    windowStartS,
    windowS,
    FINE_HOP_MS,
    coarse,
    FINE_SPAN_MS,
  );
}

function formatSignedInteger(value) {
  const rounded = Math.round(value);
  return `${rounded >= 0 ? '+' : ''}${rounded}`;
}

export function analyzeDrift(micData, systemData, onWarning) {
  const duration = Math.min(
    micData.samples.length / micData.rate,
    systemData.samples.length / systemData.rate,
  );
  const margin = Math.min(5.0, duration / 10);
  const window = Math.min(20.0, duration / 3);
  if (duration < 6) {
    throw new DriftVerificationError(
      `recording too short to measure (${duration.toFixed(1)}s); need at least ~6s`,
    );
  }
  const lagStart = measureLag(
    micData.samples,
    micData.rate,
    systemData.samples,
    systemData.rate,
    margin,
    window,
    onWarning,
  );
  const lagEnd = measureLag(
    micData.samples,
    micData.rate,
    systemData.samples,
    systemData.rate,
    duration - margin - window,
    window,
    onWarning,
  );
  const drift = Math.abs(lagEnd - lagStart);
  return {duration, window, lagStart, lagEnd, drift};
}

export function main(argv = process.argv.slice(2)) {
  const args = [];
  let threshold = 50.0;
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--threshold-ms' && i + 1 < argv.length) {
      threshold = Number.parseFloat(argv[i + 1]);
      i += 1;
    } else {
      args.push(argv[i]);
    }
  }
  if (args.length !== 2 || !Number.isFinite(threshold)) {
    process.stderr.write(`${USAGE}\n`);
    return 1;
  }

  try {
    const micData = readMonoWav(args[0]);
    const systemData = readMonoWav(args[1]);
    const {duration, window, lagStart, lagEnd, drift} = analyzeDrift(micData, systemData);

    process.stdout.write(`duration analyzed : ${duration.toFixed(1)}s\n`);
    process.stdout.write(
      `lag at start      : ${formatSignedInteger(lagStart)} ms  (constant offset: start order + latency + acoustics)\n`,
    );
    process.stdout.write(`lag at end        : ${formatSignedInteger(lagEnd)} ms\n`);
    process.stdout.write(`cumulative drift  : ${drift.toFixed(0)} ms\n`);
    if (duration < 600) {
      process.stdout.write(
        'note: short recording — the acceptance criterion applies to 30 min (1800s)\n',
      );
    }
    if (window < 15) {
      process.stdout.write(
        `warning: ${window.toFixed(1)}s windows can alias on repetitive music — use a longer recording or a podcast\n`,
      );
    }
    process.stdout.write(`${drift < threshold ? 'PASS' : 'FAIL'} (threshold ${threshold.toFixed(0)} ms)\n`);
    return drift < threshold ? 0 : 1;
  } catch (error) {
    process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
    return 1;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exit(main());
}
