import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {
  chmodSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';
import * as manifest from './semantic_scale_manifest.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const RUNNER = join(ROOT, 'scripts', 'run-semantic-scale-baseline.sh');
const CONTROL_RUNNER = join(ROOT, 'scripts', 'run-semantic-control-baseline.sh');
const PERF_RUNNER = join(ROOT, 'scripts', 'run-perf-ledger.sh');
const SWIFT_PROBE = join(ROOT, 'Sources', 'portavoz-cli', 'CLIBenchSemantic.swift');
const CONTROL_BASELINE = join(ROOT, 'docs', 'evidence', 'semantic-scale-current-control-20260813.json');
const THREE_VARIANT_BASELINE = join(ROOT, 'docs', 'evidence', 'semantic-scale-three-variant-diagnostic-20260813.json');
const CROSS_HOST_READINESS = join(ROOT, 'docs', 'evidence', 'semantic-scale-cross-host-readiness-20260819.json');
const RESOURCE_BASELINE_MATRIX = join(ROOT, 'docs', 'evidence', 'resource-baseline-matrix.json');

function withTempDir(run) {
  const dir = mkdtempSync(join(tmpdir(), 'semantic-scale-'));
  try {
    return run(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function sha256Hex(buffer) {
  return createHash('sha256').update(buffer).digest('hex');
}

function millisecondDistribution(count, value) {
  return {
    sampleCount: count,
    p50Milliseconds: value,
    p95Milliseconds: value + 0.1,
    maximumMilliseconds: value + 0.2,
  };
}

function byteDistribution(count, value) {
  return {
    sampleCount: count,
    p50Bytes: value,
    p95Bytes: value + 1,
    maximumBytes: value + 2,
  };
}

function stage(count, value) {
  return {
    wallTime: millisecondDistribution(count, value),
    processCPUTime: millisecondDistribution(count, value + 0.5),
  };
}

function checkpointReport(scale, {runs = 20, variants = 1, wall = 10.0} = {}) {
  const configuration = {
    measurementRuns: runs,
    warmupRuns: 2,
    embeddingDimension: 512,
    resultLimit: 12,
    segmentsPerMeeting: 200,
    queryVariants: variants,
  };
  const seed = stage(1, 100.0);
  const measured = stage(runs, wall);
  const report = {
    schemaVersion: 2,
    generatedAt: '2026-08-13T08:00:00Z',
    buildConfiguration: 'release',
    host: {
      operatingSystem: 'Version 26.5.2 (Build 25F84)',
      architecture: 'arm64',
      processorCount: 14,
      physicalMemoryBytes: 38_654_705_664,
    },
    configuration,
    semanticProfile: {
      modelIdentifier: 'apple-latin-v1',
      modelRevision: 1,
      vectorDimension: 512,
      pipelineIdentifier: 'token-mean-pooling-l2',
      pipelineRevision: 1,
      vectorSchemaVersion: 1,
      fingerprint: '',
    },
    semanticAssets: {
      provider: 'apple-natural-language',
      script: 'latin',
      availability: 'installed',
      downloadPolicy: 'never',
      usedByMeasuredVectors: false,
    },
    fixture: {
      version: 'semantic-scale-synthetic-v1',
      contentSource: 'synthetic-only',
      userLibraryAccess: 'none',
      vectorGenerator: 'lcg-normalized-float32-v1',
      transcriptGenerator: 'ordinal-placeholder-v1',
      ephemeralIdentityPolicy: 'excluded-from-comparison-v1',
    },
    queryPack: {
      version: 'semantic-present-vector-queries-v1',
      selectionPolicy: 'midpoint-consecutive-wrap-v1',
      firstQueryIndex: Math.floor(scale / 2),
    },
    checkpoint: {
      totalSegments: scale,
      meetingCount: Math.ceil(scale / 200),
      seedMilliseconds: 100.0,
      databaseBytes: scale * 4_400,
      rawEmbeddingBytes: scale * 512 * 4,
      resultCount: Math.min(scale, 12),
      stageTimings: {
        storeOpen: stage(1, 2.0),
        corpusSeed: seed,
        warmupQueries: stage(2, 5.0),
        measuredQueries: measured,
      },
      wallTime: measured.wallTime,
      processCPUTime: measured.processCPUTime,
      baselinePhysicalFootprint: byteDistribution(runs, 8_000_000),
      peakPhysicalFootprint: byteDistribution(runs, 16_000_000),
      incrementalPeakPhysicalFootprint: byteDistribution(runs, 8_000_000),
      endingPhysicalFootprint: byteDistribution(runs, 9_000_000),
    },
  };
  report.semanticProfile.fingerprint = manifest.semanticProfileFingerprint(report.semanticProfile);
  return report;
}

function identitySnapshot({clean = true, binary = 'b'.repeat(64)} = {}) {
  return {
    schemaVersion: 1,
    source: {
      commit: 'c'.repeat(40),
      worktreeClean: clean,
      worktreeStateSHA256: clean ? manifest.EMPTY_SHA256 : 'd'.repeat(64),
    },
    binary: {sha256: binary, sizeBytes: 80_000_000},
    toolchain: {
      swift: '6.3.3 (swiftlang-6.3.3.1.3 clang-2100.1.1.101)',
      target: 'arm64-apple-macosx26.0',
      xcode: 'Xcode 26.6',
      xcodeBuild: '17F113',
    },
    host: {
      operatingSystem: 'Version 26.5.2 (Build 25F84)',
      operatingSystemBuild: '25F84',
      architecture: 'arm64',
      hardwareModel: 'Mac16,6',
      processorCount: 14,
      physicalMemoryBytes: 38_654_705_664,
    },
    releaseBuild: {wallMilliseconds: 1_000.0},
  };
}

function canonicalManifest({
  clean = true,
  binary = 'b'.repeat(64),
  wall = 10.0,
  variants = 1,
  generatedAt = '2026-08-13T08:00:00Z',
} = {}) {
  const reports = manifest.CANONICAL_SCALES.map((scale, index) => checkpointReport(scale, {
    variants,
    wall: wall + index,
  }));
  return manifest.assembleManifest(identitySnapshot({clean, binary}), reports, generatedAt);
}

function repeatedManifests({variants = 1, clean = true} = {}) {
  return [0, 1, 2].map(index => canonicalManifest({
    variants,
    clean,
    wall: 60 + index,
    generatedAt: `2026-08-13T08:0${index}:00Z`,
  }));
}

function currentControlReceipt(
  profile,
  operatingSystemMajor,
  {budgetPass = true, generatedAt = '2026-08-13T09:00:00Z'} = {},
) {
  const startingWall = budgetPass ? 60 : 105;
  const documents = [0, 1, 2].map(index => canonicalManifest({
    wall: startingWall + index,
    generatedAt: `2026-08-13T08:0${index}:00Z`,
  }));
  const receipt = manifest.buildControlBaseline(documents, generatedAt);
  const profileIdentity = {
    'memory-8gb': [8 * manifest.GIBIBYTE, 'Mac14,2', 8],
    'memory-16gb': [16 * manifest.GIBIBYTE, 'Mac15,3', 10],
    reference: [36 * manifest.GIBIBYTE, 'Mac16,6', 14],
  }[profile];
  const osIdentity = {
    15: ['Version 15.7.4 (Build 24G517)', '24G517'],
    26: ['Version 26.5.2 (Build 25F84)', '25F84'],
  }[operatingSystemMajor];
  const {payload} = receipt.identity;
  payload.host = {
    operatingSystem: osIdentity[0],
    operatingSystemBuild: osIdentity[1],
    architecture: 'arm64',
    hardwareModel: profileIdentity[1],
    processorCount: profileIdentity[2],
    physicalMemoryBytes: profileIdentity[0],
  };
  payload.binary = {
    sha256: {'memory-8gb': '8', 'memory-16gb': '1', reference: 'f'}[profile].repeat(64),
    sizeBytes: 80_000_000 + profileIdentity[2],
  };
  payload.toolchain.target = `arm64-apple-macosx${operatingSystemMajor}.0`;
  receipt.identity.sha256 = sha256Hex(manifest.canonicalJson(payload));
  receipt.receiptSHA256 = manifest.controlReceiptSha256(receipt);
  return manifest.validateControlBaseline(receipt, 'synthetic receipt');
}

test('canonical manifest binds every comparability surface', () => {
  const document = canonicalManifest();
  assert.equal(document.schemaVersion, 2);
  assert.equal(document.kind, 'semantic-scale-run-manifest');
  assert.deepEqual(
    document.checkpoints.map(item => item.totalSegments),
    [1_000, 10_000, 50_000, 100_000],
  );
  assert.equal(document.comparability.measurementScope, 'canonical');
  assert.equal(document.comparability.retentionEligible, true);
  assert.match(document.comparability.identitySHA256, /^[0-9a-f]{64}$/);
  assert.deepEqual(document, manifest.validateManifest(document, 'manifest'));
});

test('custom dirty run is explicitly diagnostic', () => {
  const document = manifest.assembleManifest(
    identitySnapshot({clean: false}),
    [checkpointReport(1_000, {runs: 3})],
    '2026-08-13T08:00:00Z',
  );
  assert.equal(document.comparability.measurementScope, 'custom');
  assert.equal(document.comparability.retentionEligible, false);
  assert.deepEqual(document.comparability.reasons, [
    'noncanonical-scales',
    'noncanonical-configuration',
    'dirty-worktree',
  ]);
});

test('checkpoint identity must remain exact across processes', () => {
  const reports = [checkpointReport(1_000), checkpointReport(10_000)];
  for (const [key, replacement] of [
    ['host', {...reports[1].host, processorCount: 12}],
    ['semanticProfile', {...reports[1].semanticProfile, modelRevision: 2}],
    ['semanticAssets', {...reports[1].semanticAssets, availability: 'missing'}],
  ]) {
    const changed = structuredClone(reports);
    changed[1][key] = replacement;
    if (key === 'semanticProfile') {
      changed[1][key].fingerprint = manifest.semanticProfileFingerprint(changed[1][key]);
    }
    assert.throws(
      () => manifest.assembleManifest(identitySnapshot(), changed, '2026-08-13T08:00:00Z'),
      new RegExp(`changed ${key}`),
    );
  }
});

test('checkpoint must match wrapper host', () => {
  const report = checkpointReport(1_000);
  const snapshot = identitySnapshot();
  snapshot.host.hardwareModel = 'Mac16,5';
  snapshot.host.processorCount = 12;
  assert.throws(
    () => manifest.assembleManifest(snapshot, [report], '2026-08-13T08:00:00Z'),
    /host disagrees/,
  );
});

test('query top-k and raw bytes are fail closed', () => {
  for (const [key, value, message] of [
    ['resultCount', 11, /resultCount/],
    ['rawEmbeddingBytes', 10, /rawEmbeddingBytes/],
  ]) {
    const report = checkpointReport(1_000);
    report.checkpoint[key] = value;
    assert.throws(() => manifest.validateReport(report, 'report'), message);
  }

  for (const key of ['meetingCount', 'resultCount']) {
    const report = checkpointReport(1);
    report.checkpoint[key] = true;
    assert.throws(() => manifest.validateReport(report, 'report'), /integer/);
  }
});

test('query index and profile dimension are fail closed', () => {
  let report = checkpointReport(1_000);
  report.queryPack.firstQueryIndex = 9;
  assert.throws(() => manifest.validateReport(report, 'report'), /firstQueryIndex/);

  report = checkpointReport(1_000);
  report.semanticProfile.vectorDimension = 384;
  report.semanticProfile.fingerprint = manifest.semanticProfileFingerprint(report.semanticProfile);
  assert.throws(() => manifest.validateReport(report, 'report'), /dimensions differ/);

  report = checkpointReport(1_000);
  report.semanticProfile.fingerprint = 'f'.repeat(64);
  assert.throws(() => manifest.validateReport(report, 'report'), /fingerprint is inconsistent/);
});

test('distributions reject wrong count, nonfinite, and nonmonotonic values', () => {
  const cases = [
    [{...millisecondDistribution(20, 1), sampleCount: true}, /integer/],
    [{...millisecondDistribution(20, 1), p95Milliseconds: Number.POSITIVE_INFINITY}, /finite/],
    [{...millisecondDistribution(20, 1), p50Milliseconds: 5, p95Milliseconds: 4}, /monotonic/],
  ];
  for (const [distribution, pattern] of cases) {
    assert.throws(
      () => manifest.validateDistribution(distribution, 'timing', {expectedCount: 20}),
      pattern,
    );
  }
});

test('measured stage must equal legacy query distributions', () => {
  const report = checkpointReport(1_000);
  report.checkpoint.stageTimings.measuredQueries.wallTime = millisecondDistribution(20, 99);
  assert.throws(() => manifest.validateReport(report, 'report'), /disagrees/);
});

test('schema rejects extra fields and duplicate scales', () => {
  let report = checkpointReport(1_000);
  report.question = 'forbidden payload';
  assert.throws(() => manifest.validateReport(report, 'report'), /forbidden question/);

  report = checkpointReport(1_000);
  report.schemaVersion = 2.5;
  assert.throws(() => manifest.validateReport(report, 'report'), /integer/);

  const reports = [checkpointReport(1_000), checkpointReport(1_000)];
  assert.throws(
    () => manifest.assembleManifest(identitySnapshot(), reports, '2026-08-13T08:00:00Z'),
    /repeated/,
  );
});

test('assets disclose no download and synthetic vector boundary', () => {
  let report = checkpointReport(1_000);
  report.semanticAssets.downloadPolicy = 'if-needed';
  assert.throws(() => manifest.validateReport(report, 'report'), /must be never/);

  report = checkpointReport(1_000);
  report.semanticAssets.usedByMeasuredVectors = true;
  assert.throws(() => manifest.validateReport(report, 'report'), /synthetic/);
});

test('same identity manifests are comparable without declaring a winner', () => {
  const first = canonicalManifest({wall: 60});
  const second = canonicalManifest({wall: 62});
  const comparison = manifest.compareDocuments([first, second], '2026-08-13T08:00:00Z');

  assert.equal(comparison.outcome, 'comparable-retainable');
  assert.equal(comparison.decisionAuthority, 'none');
  assert.deepEqual(comparison.reasons, []);
  assert.equal(comparison.p95AcrossObservations.sampleCount, 2);
  assert.equal(JSON.stringify(comparison).toLowerCase().includes('winner'), false);
});

test('dirty identical manifests are development comparable only', () => {
  const first = canonicalManifest({clean: false, wall: 60});
  const second = canonicalManifest({clean: false, wall: 61});
  const comparison = manifest.compareDocuments([first, second], '2026-08-13T08:00:00Z');

  assert.equal(comparison.outcome, 'comparable-development');
  assert.deepEqual(comparison.reasons, ['dirty-worktree']);
});

test('binary or host identity mismatch blocks comparison', () => {
  const first = canonicalManifest({binary: 'a'.repeat(64)});
  const second = canonicalManifest({binary: 'b'.repeat(64)});
  const comparison = manifest.compareDocuments([first, second], '2026-08-13T08:00:00Z');

  assert.equal(comparison.outcome, 'not-comparable');
  assert.deepEqual(comparison.reasons, ['comparability-identity-mismatch']);
  assert.equal(comparison.p95AcrossObservations, null);
});

test('same identity but different measured scale blocks comparison', () => {
  const first = manifest.assembleManifest(
    identitySnapshot(),
    [checkpointReport(1_000, {runs: 3})],
    '2026-08-13T08:00:00Z',
  );
  const second = manifest.assembleManifest(
    identitySnapshot(),
    [checkpointReport(10_000, {runs: 3})],
    '2026-08-13T08:00:00Z',
  );
  const comparison = manifest.compareDocuments([first, second], '2026-08-13T08:00:00Z');
  assert.equal(comparison.outcome, 'not-comparable');
  assert.ok(comparison.reasons.includes('comparability-identity-mismatch'));
});

test('control baseline accepts three stable canonical observations', () => {
  const baseline = manifest.buildControlBaseline(repeatedManifests(), '2026-08-13T09:00:00Z');
  assert.equal(baseline.kind, 'semantic-scale-control-baseline');
  assert.equal(baseline.scope, 'canonical-current-control');
  assert.equal(baseline.outcome, 'current-control-budget-pass');
  assert.equal(baseline.authority.currentControlBudget, 'one-host-current-control');
  assert.equal(baseline.collection.observationSHA256.length, 3);
  assert.equal(baseline.collection.measurementSHA256.length, 3);
  assert.equal(baseline.receiptSHA256, manifest.controlReceiptSha256(baseline));
  assert.deepEqual(
    baseline.checkpoints.map(item => item.totalSegments),
    [1_000, 10_000, 50_000, 100_000],
  );
  assert.equal(baseline.checkpoints[baseline.checkpoints.length - 1].budget.status, 'pass');
  assert.deepEqual(baseline, manifest.validateControlBaseline(baseline, 'baseline'));
});

test('three query variants remain a separate diagnostic identity', () => {
  const baseline = manifest.buildControlBaseline(repeatedManifests({variants: 3}), '2026-08-13T09:00:00Z');
  assert.equal(baseline.scope, 'three-variant-diagnostic');
  assert.equal(baseline.outcome, 'stable-three-variant-diagnostic');
  assert.equal(baseline.authority.currentControlBudget, 'none');
  assert.equal(baseline.checkpoints[baseline.checkpoints.length - 1].budget.status, 'diagnostic-under-target');
  const canonical = manifest.buildControlBaseline(repeatedManifests(), '2026-08-13T09:00:00Z');
  assert.notEqual(baseline.identity.sha256, canonical.identity.sha256);
});

test('control baseline rejects incomplete, copied, or dirty evidence', () => {
  const documents = repeatedManifests();
  assert.throws(
    () => manifest.buildControlBaseline(documents.slice(0, 2), '2026-08-13T09:00:00Z'),
    /exactly 3/,
  );
  assert.throws(
    () => manifest.buildControlBaseline([documents[0], documents[0], documents[2]], '2026-08-13T09:00:00Z'),
    /unique observation timestamps/,
  );
  assert.throws(
    () => manifest.buildControlBaseline(repeatedManifests({clean: false}), '2026-08-13T09:00:00Z'),
    /clean source/,
  );
});

test('control baseline rejects timestamp-only copies and early receipts', () => {
  const documents = repeatedManifests();
  documents[1] = structuredClone(documents[0]);
  documents[1].generatedAt = '2026-08-13T08:01:00Z';
  documents[1].comparability = manifest.comparabilityFor(documents[1]);
  assert.throws(
    () => manifest.buildControlBaseline(documents, '2026-08-13T09:00:00Z'),
    /distinct measurement payloads/,
  );
  assert.throws(
    () => manifest.buildControlBaseline(repeatedManifests(), '2026-08-13T08:01:00Z'),
    /predates collection completion/,
  );
});

test('control baseline rejects identity or configuration drift', () => {
  const documents = repeatedManifests();
  documents[2] = canonicalManifest({
    binary: 'c'.repeat(64),
    wall: 62,
    generatedAt: '2026-08-13T08:02:00Z',
  });
  assert.throws(
    () => manifest.buildControlBaseline(documents, '2026-08-13T09:00:00Z'),
    /identity changed/,
  );
  assert.throws(
    () => manifest.buildControlBaseline(repeatedManifests({variants: 2}), '2026-08-13T09:00:00Z'),
    /unsupported/,
  );
});

test('control baseline blocks unstable measured queries but exposes stages', () => {
  let documents = repeatedManifests();
  const measured = documents[2].checkpoints[documents[2].checkpoints.length - 1].stageTimings.measuredQueries;
  measured.wallTime.p95Milliseconds = measured.wallTime.p50Milliseconds * 1.3;
  measured.wallTime.maximumMilliseconds = measured.wallTime.p95Milliseconds;
  documents[2].checkpoints[documents[2].checkpoints.length - 1].wallTime = structuredClone(measured.wallTime);
  documents[2].comparability = manifest.comparabilityFor(documents[2]);
  assert.throws(
    () => manifest.buildControlBaseline(documents, '2026-08-13T09:00:00Z'),
    /timing is unstable/,
  );

  documents = repeatedManifests();
  const seed = documents[2].checkpoints[documents[2].checkpoints.length - 1].stageTimings.corpusSeed;
  seed.wallTime = millisecondDistribution(1, 200);
  documents[2].checkpoints[documents[2].checkpoints.length - 1].seedMilliseconds = 200;
  const baseline = manifest.buildControlBaseline(documents, '2026-08-13T09:00:00Z');
  const diagnostic = baseline.checkpoints[baseline.checkpoints.length - 1].stageTimings.corpusSeed;
  assert.ok(diagnostic.wallTime.acrossObservationP95MaximumToMinimumRatio > 1.25);
  assert.equal(baseline.checkpoints[baseline.checkpoints.length - 1].measuredQueryStability.state, 'stable');
});

test('control baseline validator rejects identity, policy, and budget tampering', () => {
  const baseline = manifest.buildControlBaseline(repeatedManifests(), '2026-08-13T09:00:00Z');
  const mutations = [
    item => { item.identity.sha256 = 'f'.repeat(64); },
    item => { item.policy.maximumTimingRatio = 2.0; },
    item => { item.checkpoints[item.checkpoints.length - 1].budget.status = 'fail'; },
  ];
  for (const mutate of mutations) {
    const changed = structuredClone(baseline);
    mutate(changed);
    assert.throws(() => manifest.validateControlBaseline(changed, 'baseline'), manifest.ManifestError);
  }
});

test('control baseline validator recomputes retained observations', () => {
  const baseline = manifest.buildControlBaseline(repeatedManifests(), '2026-08-13T09:00:00Z');
  const mutations = [
    item => { item.checkpoints[0].stageTimings.measuredQueries.wallTime.observations[0].p95Milliseconds = 60.11; },
    item => { item.checkpoints[0].footprint.peakPhysicalFootprint.observations[0].p50Bytes = 16_000_001; },
    item => { item.checkpoints[0].databaseBytes.sampleCount = 3.5; },
  ];
  for (const mutate of mutations) {
    const changed = structuredClone(baseline);
    mutate(changed);
    changed.receiptSHA256 = manifest.controlReceiptSha256(changed);
    assert.throws(() => manifest.validateControlBaseline(changed, 'baseline'), manifest.ManifestError);
  }
});

test('tracked control receipts are valid, separate, and aggregate only', () => {
  const canonical = manifest.readJson(CONTROL_BASELINE, 'canonical receipt');
  const threeVariant = manifest.readJson(THREE_VARIANT_BASELINE, 'three-variant receipt');

  manifest.validateControlBaseline(canonical, 'canonical receipt');
  manifest.validateControlBaseline(threeVariant, 'three-variant receipt');
  assert.equal(canonical.outcome, 'current-control-budget-pass');
  assert.equal(canonical.identity.payload.source.commit, 'be3eb2614f194fbf58933e8dd81bcc056121e1ab');
  assert.deepEqual(canonical.checkpoints[canonical.checkpoints.length - 1].budget, {
    maximumMilliseconds: 100.0,
    wallP95Milliseconds: 73.921125,
    cpuP95Milliseconds: 74.503375,
    status: 'pass',
  });
  assert.equal(
    threeVariant.checkpoints[threeVariant.checkpoints.length - 1].budget.status,
    'diagnostic-under-target',
  );
  assert.notEqual(canonical.identity.sha256, threeVariant.identity.sha256);

  const evidenceDir = join(ROOT, 'docs', 'evidence');
  for (const name of readdirSync(evidenceDir)) {
    if (name.startsWith('semantic-scale') && name.endsWith('.json')) {
      const document = manifest.readJson(join(evidenceDir, name), name);
      assert.notEqual(document.kind, manifest.MANIFEST_KIND, `raw semantic manifest must not be retained: ${name}`);
    }
  }
});

test('cross-host matrix is incomplete for the only real receipt', () => {
  const receipt = manifest.readJson(CONTROL_BASELINE, 'canonical receipt');
  const matrix = manifest.buildCrossHostMatrix([receipt], '2026-08-19T00:00:00Z');

  assert.equal(matrix.outcome, 'incomplete-required-matrix');
  assert.equal(matrix.coverage.complete, false);
  assert.equal(matrix.coverage.observedReceiptCount, 1);
  assert.deepEqual(matrix.reasons, ['missing-profile:memory-8gb', 'missing-profile:memory-16gb']);
  assert.equal(matrix.authority.crossHostBudget, 'none');
  assert.deepEqual(matrix, manifest.validateCrossHostMatrix(matrix, 'matrix'));
  assert.throws(
    () => manifest.buildCrossHostMatrix([receipt], '2026-08-13T10:00:00Z'),
    /predates/,
  );
});

test('cross-host profiles match the shared resource contract', () => {
  const resource = manifest.readJson(RESOURCE_BASELINE_MATRIX, 'resource baseline matrix');
  assert.deepEqual(manifest.crossHostPolicy().requiredProfiles, resource.profiles);
});

test('cross-host matrix requires three Tahoe profiles', () => {
  assert.deepEqual(manifest.crossHostPolicy().requiredOperatingSystems, [
    {family: 'tahoe', majorVersion: 26},
  ]);
  const receipts = [
    currentControlReceipt('memory-8gb', 26),
    currentControlReceipt('memory-16gb', 26),
    currentControlReceipt('reference', 26),
  ];
  const matrix = manifest.buildCrossHostMatrix(receipts, '2026-08-19T00:00:00Z');

  assert.equal(matrix.outcome, 'complete-required-matrix-budget-pass');
  assert.equal(matrix.coverage.complete, true);
  assert.equal(matrix.coverage.observedReceiptCount, 3);
  assert.deepEqual(
    matrix.receipts.map(receipt => receipt.identity.payload.toolchain.target),
    ['arm64-apple-macosx26.0', 'arm64-apple-macosx26.0', 'arm64-apple-macosx26.0'],
  );
  assert.equal(new Set(matrix.receipts.map(receipt => receipt.identity.payload.binary.sha256)).size, 3);
  assert.equal(matrix.authority.crossHostBudget, 'required-profile-and-os-current-control');
});

test('cross-host complete budget miss is a fail not a pass', () => {
  const receipts = [
    currentControlReceipt('memory-8gb', 26),
    currentControlReceipt('memory-16gb', 26, {budgetPass: false}),
    currentControlReceipt('reference', 26),
  ];
  const matrix = manifest.buildCrossHostMatrix(receipts, '2026-08-19T00:00:00Z');

  assert.equal(matrix.outcome, 'complete-required-matrix-budget-fail');
  assert.deepEqual(matrix.reasons, ['budget-miss-profile:memory-16gb']);
  assert.equal(matrix.authority.crossHostBudget, 'required-profile-and-os-current-control');
});

test('cross-host rejects duplicate profile, diagnostic, and drift', () => {
  const first = currentControlReceipt('memory-8gb', 26);
  assert.throws(
    () => manifest.buildCrossHostMatrix([first, structuredClone(first)], '2026-08-19T00:00:00Z'),
    /repeats a control receipt/,
  );

  const duplicateProfile = currentControlReceipt('memory-8gb', 26, {generatedAt: '2026-08-13T09:30:00Z'});
  assert.throws(
    () => manifest.buildCrossHostMatrix([first, duplicateProfile], '2026-08-19T00:00:00Z'),
    /repeats profile/,
  );

  const diagnostic = manifest.buildControlBaseline(repeatedManifests({variants: 3}), '2026-08-13T09:00:00Z');
  assert.throws(
    () => manifest.buildCrossHostMatrix([diagnostic], '2026-08-19T00:00:00Z'),
    /not a canonical current control/,
  );

  const drift = currentControlReceipt('memory-16gb', 26);
  drift.identity.payload.source.commit = 'd'.repeat(40);
  drift.identity.sha256 = sha256Hex(manifest.canonicalJson(drift.identity.payload));
  drift.receiptSHA256 = manifest.controlReceiptSha256(drift);
  assert.throws(
    () => manifest.buildCrossHostMatrix([first, drift], '2026-08-19T00:00:00Z'),
    /workload identity changed/,
  );
});

test('cross-host rejects unsupported host and incoherent target', () => {
  assert.throws(
    () => manifest.buildCrossHostMatrix([currentControlReceipt('memory-8gb', 15)], '2026-08-19T00:00:00Z'),
    /operating-system major is unsupported/,
  );

  const receipt = currentControlReceipt('memory-8gb', 26);
  const cases = [
    [
      item => { item.identity.payload.host.physicalMemoryBytes = 24 * manifest.GIBIBYTE; },
      /required memory profile/,
    ],
    [
      item => {
        item.identity.payload.host.operatingSystem = 'Version 14.7.7 (Build 23H723)';
        item.identity.payload.host.operatingSystemBuild = '23H723';
      },
      /operating-system major is unsupported/,
    ],
    [
      item => { item.identity.payload.toolchain.target = 'arm64-apple-macosx15.0'; },
      /Swift target does not match/,
    ],
    [
      item => {
        item.identity.payload.host.architecture = 'x86_64';
        item.identity.payload.toolchain.target = 'x86_64-apple-macosx26.0';
      },
      /not an Apple-Silicon host/,
    ],
  ];
  for (const [mutate, pattern] of cases) {
    const changed = structuredClone(receipt);
    mutate(changed);
    changed.identity.sha256 = sha256Hex(manifest.canonicalJson(changed.identity.payload));
    changed.receiptSHA256 = manifest.controlReceiptSha256(changed);
    assert.throws(() => manifest.buildCrossHostMatrix([changed], '2026-08-19T00:00:00Z'), pattern);
  }
});

test('cross-host validator rejects tampered derived surfaces', () => {
  const matrix = manifest.buildCrossHostMatrix(
    [currentControlReceipt('reference', 26)],
    '2026-08-19T00:00:00Z',
  );
  const mutations = [
    item => { item.coverage.complete = true; },
    item => { item.coverage.observedReceiptCount = true; },
    item => { item.comparability.workloadIdentitySHA256 = 'f'.repeat(64); },
    item => { item.authority.crossHostBudget = 'required-profile-and-os-current-control'; },
    item => { item.outcome = 'complete-required-matrix-budget-pass'; },
    item => { item.matrixSHA256 = 'f'.repeat(64); },
  ];
  for (let index = 0; index < mutations.length; index += 1) {
    const changed = structuredClone(matrix);
    mutations[index](changed);
    if (index < mutations.length - 1) {
      changed.matrixSHA256 = manifest.crossHostMatrixSha256(changed);
    }
    assert.throws(() => manifest.validateCrossHostMatrix(changed, 'matrix'), manifest.ManifestError);
  }
});

test('tracked cross-host readiness is truthful and recomputable', () => {
  const matrix = manifest.readJson(CROSS_HOST_READINESS, 'cross-host readiness');
  manifest.validateCrossHostMatrix(matrix, 'cross-host readiness');
  assert.equal(matrix.outcome, 'incomplete-required-matrix');
  assert.equal(matrix.coverage.observedReceiptCount, 1);
  assert.equal(matrix.coverage.complete, false);
  assert.equal(matrix.authority.crossHostBudget, 'none');
  assert.equal(matrix.receipts.length, 1);
});

test('historical 90 and 92 ms reports are explicitly not comparable', () => {
  const documents = [
    manifest.readJson(join(ROOT, 'docs/evidence/semantic-scale-after-adapter-20260717.json'), '90 ms history'),
    manifest.readJson(join(ROOT, 'docs/evidence/semantic-scale-20260726.json'), '92 ms history'),
  ];
  const comparison = manifest.compareDocuments(documents, '2026-08-13T08:00:00Z');

  assert.equal(comparison.outcome, 'not-comparable');
  assert.deepEqual(comparison.reasons, ['legacy-schema-lacks-comparability-identity']);
  assert.ok(Math.abs(comparison.observations[0].wallP95Milliseconds - 90.218417) < 1e-6);
  assert.ok(Math.abs(comparison.observations[1].wallP95Milliseconds - 92.849542) < 1e-6);
  assert.ok(comparison.observations[0].missingComparabilityFields.includes('toolchain'));
  assert.equal(comparison.observations[1].missingComparabilityFields.includes('toolchain'), false);
});

test('tracked historical reconciliation is exactly recomputable', () => {
  const documents = [
    manifest.readJson(join(ROOT, 'docs/evidence/semantic-scale-after-adapter-20260717.json'), '90 ms history'),
    manifest.readJson(join(ROOT, 'docs/evidence/semantic-scale-20260726.json'), '92 ms history'),
  ];
  const tracked = manifest.readJson(
    join(ROOT, 'docs/evidence/semantic-scale-history-reconciliation-20260813.json'),
    'tracked reconciliation',
  );
  assert.deepEqual(tracked, manifest.compareDocuments(documents, tracked.generatedAt));
});

test('malformed legacy report does not produce a scorecard', () => {
  const malformed = {schemaVersion: 1, host: {}, configuration: {}, checkpoints: []};
  assert.throws(
    () => manifest.compareDocuments([malformed, structuredClone(malformed)], '2026-08-13T08:00:00Z'),
    /unique 100k/,
  );
});

test('json reader rejects duplicate keys and nonfinite constants', () => {
  withTempDir(dir => {
    const filePath = join(dir, 'input.json');
    for (const [payload, pattern] of [
      ['{"schemaVersion": 2, "schemaVersion": 2}', /duplicate/],
      ['{"value": NaN}', /non-finite/],
    ]) {
      writeFileSync(filePath, payload, 'utf8');
      assert.throws(() => manifest.readJson(filePath, 'input'), pattern);
    }
  });
});

test('snapshot rejects boolean and inconsistent OS build', () => {
  let snapshot = identitySnapshot();
  snapshot.binary.sizeBytes = true;
  assert.throws(() => manifest.validateSnapshot(snapshot, 'snapshot'), /integer/);

  snapshot = identitySnapshot();
  snapshot.host.operatingSystemBuild = '25F85';
  assert.throws(() => manifest.validateSnapshot(snapshot, 'snapshot'), /inconsistent/);

  snapshot = identitySnapshot();
  snapshot.schemaVersion = true;
  assert.throws(() => manifest.validateSnapshot(snapshot, 'snapshot'), /integer/);
});

test('source digest binds tracked and untracked file contents', () => {
  withTempDir(root => {
    const git = (...args) => execFileSync('/usr/bin/git', args, {
      cwd: root,
      stdio: 'pipe',
      env: {
        ...process.env,
        GIT_AUTHOR_NAME: 'Portavoz Tests',
        GIT_AUTHOR_EMAIL: 'tests@portavoz.local',
        GIT_COMMITTER_NAME: 'Portavoz Tests',
        GIT_COMMITTER_EMAIL: 'tests@portavoz.local',
      },
    });
    git('init', '-q');
    const tracked = join(root, 'tracked.txt');
    writeFileSync(tracked, 'baseline\n', 'utf8');
    git('add', 'tracked.txt');
    git('-c', 'commit.gpgsign=false', 'commit', '-qm', 'baseline');
    const clean = manifest.collectSource(root);
    assert.equal(clean.worktreeClean, true);
    assert.equal(clean.worktreeStateSHA256, manifest.EMPTY_SHA256);

    writeFileSync(tracked, 'first tracked contents\n', 'utf8');
    const firstTracked = manifest.collectSource(root);
    writeFileSync(tracked, 'second tracked contents\n', 'utf8');
    const secondTracked = manifest.collectSource(root);
    assert.notEqual(firstTracked.worktreeStateSHA256, secondTracked.worktreeStateSHA256);

    git('checkout', '--', 'tracked.txt');
    const untracked = join(root, 'untracked.txt');
    writeFileSync(untracked, 'first untracked contents\n', 'utf8');
    const firstUntracked = manifest.collectSource(root);
    writeFileSync(untracked, 'second untracked contents\n', 'utf8');
    const secondUntracked = manifest.collectSource(root);
    assert.notEqual(firstUntracked.worktreeStateSHA256, secondUntracked.worktreeStateSHA256);
  });
});

test('atomic output is owner only and round trips', () => {
  const document = canonicalManifest();
  withTempDir(dir => {
    const filePath = join(dir, 'manifest.json');
    manifest.writeJson(filePath, document);
    assert.deepEqual(JSON.parse(readFileSync(filePath, 'utf8')), document);
    assert.equal(statSync(filePath).mode & 0o777, 0o600);
  });
});

test('runner fences source before prebuilt measurement and after collection', () => {
  const source = readFileSync(RUNNER, 'utf8');
  const beforeBinary = source.indexOf('"$MANIFEST_TOOL" source');
  const prepareBinary = source.indexOf('portavoz_prepare_perf_binary');
  const snapshot = source.indexOf('"$MANIFEST_TOOL" snapshot');
  const measurement = source.indexOf('"$PORTAVOZ_PERF_BINARY" bench-semantic');
  const assemble = source.indexOf('"$MANIFEST_TOOL" assemble');
  assert.ok(beforeBinary >= 0 && beforeBinary < prepareBinary);
  assert.ok(prepareBinary < snapshot);
  assert.ok(snapshot < measurement);
  assert.ok(measurement < assemble);
  assert.equal(source.includes('swift build -c release --product portavoz-cli'), false);
  assert.ok(source.includes('--build-wall-ms "$PORTAVOZ_PERF_BUILD_WALL_MS"'));
  assert.ok(source.includes('--expected-source "$PARTS/source.snapshot"'));
  assert.ok(source.includes('--snapshot "$PARTS/run.snapshot"'));
  assert.ok(source.includes('VARIANTS="${PORTAVOZ_SEMANTIC_SCALE_VARIANTS:-1}"'));
  assert.ok(source.includes('--variants "$VARIANTS"'));
  assert.ok(source.includes('SOURCE_ROOT="${PORTAVOZ_SEMANTIC_SOURCE_ROOT:-$TOOL_ROOT}"'));
  assert.ok(source.includes('MANIFEST_TOOL="$TOOL_ROOT/scripts/semantic_scale_manifest.mjs"'));
  assert.ok(source.includes('TEMP_ROOT_CANDIDATE="${TMPDIR:-/tmp}"'));
  assert.ok(source.includes('exit 73'));
  assert.equal(source.includes('/private/tmp'), false);

  const controlSource = readFileSync(CONTROL_RUNNER, 'utf8');
  const sourceBefore = controlSource.indexOf('source-before.json');
  const canonical = controlSource.indexOf('PORTAVOZ_SEMANTIC_SCALE_VARIANTS=1');
  const diagnostic = controlSource.indexOf('PORTAVOZ_SEMANTIC_SCALE_VARIANTS=3');
  const baseline = controlSource.indexOf('"$MANIFEST_TOOL" baseline');
  const sourceAfter = controlSource.indexOf('source-after.json');
  const publish = controlSource.indexOf('module.validateControlBaseline');
  assert.ok(sourceBefore >= 0 && sourceBefore < canonical);
  assert.ok(canonical < diagnostic);
  assert.ok(diagnostic < baseline);
  assert.ok(baseline < sourceAfter);
  assert.ok(sourceAfter < publish);
  assert.ok(controlSource.includes('for observation in 1 2 3'));
  assert.ok(controlSource.includes('if (!source.worktreeClean)'));
  assert.ok(controlSource.includes('module.validateControlBaseline'));
  assert.ok(controlSource.includes('SOURCE_ROOT="${PORTAVOZ_SEMANTIC_SOURCE_ROOT:-$TOOL_ROOT}"'));
  assert.equal(controlSource.split('PORTAVOZ_SEMANTIC_SOURCE_ROOT="$ROOT"').length - 1, 2);
  assert.ok(controlSource.includes('TEMP_ROOT_CANDIDATE="${TMPDIR:-/tmp}"'));
  assert.ok(controlSource.includes('exit 73'));
  assert.equal(controlSource.includes('/private/tmp'), false);

  const perfSource = readFileSync(PERF_RUNNER, 'utf8');
  assert.ok(perfSource.includes('payload.get("kind") == "semantic-scale-run-manifest"'));
  assert.ok(perfSource.includes('semantic manifest toolchain changed'));
});

test('runner rejects invalid query variant before build', () => {
  withTempDir(dir => {
    const result = spawnSync(RUNNER, [join(dir, 'manifest.json')], {
      cwd: ROOT,
      encoding: 'utf8',
      env: {...process.env, PORTAVOZ_SEMANTIC_SCALE_VARIANTS: '0'},
    });
    assert.equal(result.status, 64);
    assert.ok(result.stderr.includes('PORTAVOZ_SEMANTIC_SCALE_VARIANTS must be between 1 and 8'));
    assert.equal(`${result.stdout}${result.stderr}`.includes('Building for production'), false);
  });
});

test('runner rejects unusable TMPDIR before build', () => {
  withTempDir(root => {
    const tools = join(root, 'tools');
    mkdirSync(tools);
    const buildMarker = join(root, 'swift-called');
    const swift = join(tools, 'swift');
    writeFileSync(swift, '#!/bin/sh\n: > "$SWIFT_CALLED_MARKER"\nexit 97\n', 'utf8');
    chmodSync(swift, 0o700);
    const result = spawnSync(RUNNER, [join(root, 'manifest.json')], {
      cwd: ROOT,
      encoding: 'utf8',
      env: {
        ...process.env,
        PATH: `${tools}:${process.env.PATH}`,
        SWIFT_CALLED_MARKER: buildMarker,
        TMPDIR: join(root, 'missing'),
      },
    });
    assert.equal(result.status, 64);
    assert.ok(result.stderr.includes('TMPDIR must be a writable directory'));
    assert.throws(() => statSync(buildMarker));
  });
});

test('runner reports workspace allocation failure before build', () => {
  withTempDir(root => {
    const tools = join(root, 'tools');
    mkdirSync(tools);
    const mktemp = join(tools, 'mktemp');
    writeFileSync(mktemp, '#!/bin/sh\nexit 1\n', 'utf8');
    chmodSync(mktemp, 0o700);
    const buildMarker = join(root, 'swift-called');
    const swift = join(tools, 'swift');
    writeFileSync(swift, '#!/bin/sh\n: > "$SWIFT_CALLED_MARKER"\nexit 97\n', 'utf8');
    chmodSync(swift, 0o700);
    const result = spawnSync(RUNNER, [join(root, 'manifest.json')], {
      cwd: ROOT,
      encoding: 'utf8',
      env: {
        ...process.env,
        PATH: `${tools}:${process.env.PATH}`,
        SWIFT_CALLED_MARKER: buildMarker,
        TMPDIR: root,
      },
    });
    assert.equal(result.status, 73);
    assert.ok(result.stderr.includes('unable to allocate semantic scale workspace'));
    assert.throws(() => statSync(buildMarker));
  });
});

test('control runner rejects unusable TMPDIR before collection', () => {
  withTempDir(root => {
    const result = spawnSync(CONTROL_RUNNER, [join(root, 'canonical.json'), join(root, 'diagnostic.json')], {
      cwd: ROOT,
      encoding: 'utf8',
      env: {...process.env, TMPDIR: join(root, 'missing')},
    });
    assert.equal(result.status, 64);
    assert.ok(result.stderr.includes('TMPDIR must be a writable directory'));
    assert.equal(result.stderr.includes('repeated semantic control requires a clean worktree'), false);
  });
});

test('runner rejects unreadable external source root before build', () => {
  withTempDir(dir => {
    const result = spawnSync(RUNNER, [join(dir, 'manifest.json')], {
      cwd: ROOT,
      encoding: 'utf8',
      env: {...process.env, PORTAVOZ_SEMANTIC_SOURCE_ROOT: join(dir, 'missing-source')},
    });
    assert.equal(result.status, 64);
    assert.ok(result.stderr.includes('PORTAVOZ_SEMANTIC_SOURCE_ROOT must be a readable directory'));
    assert.equal(`${result.stdout}${result.stderr}`.includes('Building for production'), false);
  });
});

test('swift probe is content free and measures all stage boundaries', () => {
  const source = readFileSync(SWIFT_PROBE, 'utf8');
  assert.ok(source.includes('schemaVersion: 2'));
  assert.ok(source.includes('semanticProfile: .init(input.profile)'));
  assert.ok(source.includes('downloadPolicy: "never"'));
  assert.ok(source.includes('usedByMeasuredVectors: false'));
  assert.ok(source.includes('let stageTimings: StageTimings'));
  for (const stageName of ['storeOpen', 'corpusSeed', 'warmupQueries', 'measuredQueries']) {
    assert.ok(source.includes(stageName));
  }
  assert.equal(source.includes('try await embedder.prepare'), false);
  assert.equal(source.includes('questionText'), false);
  assert.equal(source.includes('databasePath'), false);
  assert.ok(source.split('sampler.cancel()').length - 1 >= 2);
  assert.ok(source.includes('_ = await sampler.value'));
});
