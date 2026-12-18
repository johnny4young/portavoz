import assert from 'node:assert/strict';
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import test from 'node:test';

import * as evidence from './long_capture_evidence.mjs';

const COMMIT = 'a'.repeat(40);
const EXPECTED_FRAMES = 10_800 * 16_000;

function makeReport() {
  const channel = {
    id: 'microphone',
    expectedFrames: EXPECTED_FRAMES,
    acceptedFrames: EXPECTED_FRAMES,
    publishedFrames: EXPECTED_FRAMES,
    durationSeconds: 10_800,
    byteCount: EXPECTED_FRAMES * 2 + 4_096,
    healthStatus: 'healthy',
  };
  const system = {...channel, id: 'system'};
  const baseline = 100_000_000;
  const peak = 110_000_000;
  return {
    schemaVersion: 1,
    generatedAt: '2026-07-31T18:00:00Z',
    buildConfiguration: 'release',
    sourceCommit: COMMIT,
    contentSource: 'synthetic-only',
    host: {
      operatingSystem: 'macOS 26.5',
      architecture: 'arm64',
      physicalMemoryBytes: 16 * 1024 ** 3,
    },
    configuration: {
      requestedDurationSeconds: 10_800,
      sampleRate: 16_000,
      chunkFrames: 4_800,
      expectedFramesPerChannel: EXPECTED_FRAMES,
      logicalChunksPerChannel: 36_000,
      canonicalThreeHourRun: true,
    },
    channels: [channel, system],
    result: {
      passed: true,
      driftFrames: 0,
      captureWallDurationMilliseconds: 20_000.0,
      stopWallDurationMilliseconds: 3_000.0,
      baselineHeapBytesInUse: baseline,
      peakHeapBytesInUse: peak,
      incrementalPeakHeapBytesInUse: peak - baseline,
      maximumIncrementalHeapBytesInUse: 16 * 1024 ** 2,
      endingHeapBytesInUse: 105_000_000,
    },
  };
}

test('exact canonical report passes', () => {
  evidence.validateReport(makeReport(), COMMIT);
});

test('unknown or content-bearing fields fail closed', () => {
  const withTitle = makeReport();
  withTitle.meetingTitle = 'private meeting';
  assert.throws(() => evidence.validateReport(withTitle, COMMIT), evidence.EvidenceError);

  const withPath = makeReport();
  withPath.channels[0].path = '/Users/person/meeting.caf';
  assert.throws(() => evidence.validateReport(withPath, COMMIT), evidence.EvidenceError);
});

test('source identity and Release build are mandatory', () => {
  const wrongCommit = makeReport();
  wrongCommit.sourceCommit = 'b'.repeat(40);
  assert.throws(() => evidence.validateReport(wrongCommit, COMMIT), evidence.EvidenceError);

  const debugBuild = makeReport();
  debugBuild.buildConfiguration = 'debug';
  assert.throws(() => evidence.validateReport(debugBuild, COMMIT), evidence.EvidenceError);
});

test('every channel must conserve exact frames and order', () => {
  const droppedFrame = makeReport();
  droppedFrame.channels[1].acceptedFrames -= 1;
  assert.throws(() => evidence.validateReport(droppedFrame, COMMIT), evidence.EvidenceError);

  const reversed = makeReport();
  reversed.channels.reverse();
  assert.throws(() => evidence.validateReport(reversed, COMMIT), evidence.EvidenceError);
});

test('nonfinite and inconsistent footprints fail closed', () => {
  const nanStop = makeReport();
  nanStop.result.stopWallDurationMilliseconds = Number.NaN;
  assert.throws(() => evidence.validateReport(nanStop, COMMIT), evidence.EvidenceError);

  const overBound = makeReport();
  overBound.result.peakHeapBytesInUse = 120_000_000;
  overBound.result.incrementalPeakHeapBytesInUse = 20_000_000;
  assert.throws(() => evidence.validateReport(overBound, COMMIT), evidence.EvidenceError);

  const mismatchedIncremental = makeReport();
  mismatchedIncremental.result.incrementalPeakHeapBytesInUse = 1;
  assert.throws(
    () => evidence.validateReport(mismatchedIncremental, COMMIT),
    evidence.EvidenceError,
  );

  const endingAbovePeak = makeReport();
  endingAbovePeak.result.endingHeapBytesInUse = 110_000_001;
  assert.throws(() => evidence.validateReport(endingAbovePeak, COMMIT), evidence.EvidenceError);
});

test('CLI verifies canonical report and returns exit 2 on invalid report', () => {
  const dir = mkdtempSync(join(tmpdir(), 'long-capture-test-'));
  try {
    const reportPath = join(dir, 'report.json');
    writeFileSync(reportPath, JSON.stringify(makeReport()), 'utf8');
    const out = [];
    const err = [];
    const code = evidence.mainFromArgs(['--report', reportPath, '--commit', COMMIT], {
      stdout: {write: (s) => out.push(s)},
      stderr: {write: (s) => err.push(s)},
    });
    assert.equal(code, 0);
    assert.equal(err.join(''), '');
    assert.match(out.join(''), /Long-capture evidence verified:/);

    const badErr = [];
    const badCode = evidence.mainFromArgs(['--report', reportPath, '--commit', 'b'.repeat(40)], {
      stdout: {write: () => {}},
      stderr: {write: (s) => badErr.push(s)},
    });
    assert.equal(badCode, 2);
    assert.match(badErr.join(''), /not bound to the requested source commit/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
