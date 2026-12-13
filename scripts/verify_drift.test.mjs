import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  DriftVerificationError,
  analyzeDrift,
  parseWavBuffer,
} from './verify_drift.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'verify_drift.mjs');

function encodeWav(samples, {rate = 8000, channels = 1, bitsPerSample = 16} = {}) {
  const bytesPerSample = bitsPerSample / 8;
  const dataSize = samples.length * bytesPerSample;
  const buffer = Buffer.alloc(44 + dataSize);
  buffer.write('RIFF', 0, 'ascii');
  buffer.writeUInt32LE(36 + dataSize, 4);
  buffer.write('WAVE', 8, 'ascii');
  buffer.write('fmt ', 12, 'ascii');
  buffer.writeUInt32LE(16, 16);
  buffer.writeUInt16LE(1, 20);
  buffer.writeUInt16LE(channels, 22);
  buffer.writeUInt32LE(rate, 24);
  buffer.writeUInt32LE(rate * channels * bytesPerSample, 28);
  buffer.writeUInt16LE(channels * bytesPerSample, 32);
  buffer.writeUInt16LE(bitsPerSample, 34);
  buffer.write('data', 36, 'ascii');
  buffer.writeUInt32LE(dataSize, 40);
  if (bitsPerSample === 16) {
    for (let i = 0; i < samples.length; i += 1) {
      buffer.writeInt16LE(samples[i], 44 + i * 2);
    }
  }
  return buffer;
}

function makeAperiodicSignal(durationS, rate) {
  // Deterministic PRNG amplitude bursts (aperiodic speech-like envelope).
  let state = 0x12345678;
  const next = () => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return state / 0xffffffff;
  };
  const length = Math.trunc(durationS * rate);
  const out = new Int16Array(length);
  let gain = 0;
  let remaining = 0;
  for (let i = 0; i < length; i += 1) {
    if (remaining <= 0) {
      remaining = Math.trunc((0.01 + next() * 0.04) * rate);
      gain = next() > 0.4 ? Math.trunc(8000 + next() * 14000) : 0;
    }
    remaining -= 1;
    out[i] = Math.trunc((next() * 2 - 1) * gain);
  }
  return out;
}

test('parseWavBuffer decodes mono and extracts channel 0 from stereo, rejecting non-16-bit PCM', () => {
  const mono = encodeWav([100, -200, 300], {rate: 16000, channels: 1});
  const parsedMono = parseWavBuffer(mono);
  assert.equal(parsedMono.rate, 16000);
  assert.deepEqual([...parsedMono.samples], [100, -200, 300]);

  const stereo = encodeWav([10, 99, -20, 88, 30, 77], {rate: 16000, channels: 2});
  const parsedStereo = parseWavBuffer(stereo);
  assert.deepEqual([...parsedStereo.samples], [10, -20, 30]);

  const wav24 = encodeWav([0, 0, 0], {rate: 16000, channels: 1, bitsPerSample: 24});
  assert.throws(() => parseWavBuffer(wav24), /expected 16-bit PCM, got 24-bit/);
  assert.throws(() => parseWavBuffer(Buffer.from('not-wav')), DriftVerificationError);
});

test('measures synthetic 60s ground truth (1s offset, 500 ppm stretch) within tolerance', () => {
  const rate = 4000;
  const durationS = 60;
  const base = makeAperiodicSignal(durationS + 3, rate);
  const mic = base.subarray(0, durationS * rate);
  // System lags mic by 1.000s at t=0 and stretches by +500 ppm (30 ms over 60s).
  const system = new Int16Array(durationS * rate);
  const startOffsetSamples = 1.0 * rate;
  const stretch = 1.0005;
  for (let i = 0; i < system.length; i += 1) {
    const src = Math.round(i / stretch - startOffsetSamples);
    system[i] = src >= 0 && src < base.length ? base[src] : 0;
  }

  const warnings = [];
  const report = analyzeDrift({rate, samples: mic}, {rate, samples: system}, msg => warnings.push(msg));
  assert.equal(warnings.length, 0);
  // Expected lag at start (t≈5..25s, center 15s) ≈ 1000 + 7.5 ms; drift across 30s center delta ≈ 15 ms.
  assert.ok(Math.abs(report.lagStart - 1008) <= 3, `unexpected lagStart ${report.lagStart}`);
  assert.ok(Math.abs(report.drift - 15) <= 3, `unexpected drift ${report.drift}`);

  const dir = mkdtempSync(join(tmpdir(), 'verify-drift-cli-'));
  try {
    const micPath = join(dir, 'mic.wav');
    const sysPath = join(dir, 'sys.wav');
    writeFileSync(micPath, encodeWav(mic, {rate}));
    writeFileSync(sysPath, encodeWav(system, {rate}));

    const pass = spawnSync(process.execPath, [SCRIPT, micPath, sysPath, '--threshold-ms', '50'], {
      encoding: 'utf8',
    });
    assert.equal(pass.status, 0, pass.stderr);
    assert.match(pass.stdout, /PASS \(threshold 50 ms\)/);

    const fail = spawnSync(process.execPath, [SCRIPT, micPath, sysPath, '--threshold-ms', '5'], {
      encoding: 'utf8',
    });
    assert.equal(fail.status, 1);
    assert.match(fail.stdout, /FAIL \(threshold 5 ms\)/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('rejects recordings shorter than 6 seconds', () => {
  const short = new Int16Array(4 * 1000);
  assert.throws(
    () => analyzeDrift({rate: 1000, samples: short}, {rate: 1000, samples: short}),
    /recording too short/,
  );
});

test('parseWavBuffer reads the samples a short data chunk holds, like Python wave', () => {
  const wav = encodeWav([1, 2, 3, 4]);
  wav.writeUInt32LE(0xffffffff, 40);
  assert.deepEqual(Array.from(parseWavBuffer(wav, 'short.wav').samples), [1, 2, 3, 4]);
});

test('analyzeDrift rejects a sample rate too low for its hop instead of spinning', () => {
  const samples = new Array(500 * 60).fill(0);
  const wav = encodeWav(samples, {rate: 500});
  const data = parseWavBuffer(wav, 'low.wav');
  assert.throws(() => analyzeDrift(data, data, () => {}), DriftVerificationError);
});
