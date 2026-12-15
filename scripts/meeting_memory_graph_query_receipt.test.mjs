import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson} from './strict_json.mjs';
import {
  JOBS,
  GraphQueryReceiptError,
  assemble,
  main,
  readFragment,
  validateFragment,
  writePrivateJson,
} from './meeting_memory_graph_query_receipt.mjs';

const REPOSITORY = fileURLToPath(new URL('../', import.meta.url));
const RUNNER = join(REPOSITORY, 'scripts', 'run-meeting-memory-graph-query-receipt.sh');

function makeFragment(run) {
  const summary = {
    p50Milliseconds: 1.0,
    p95Milliseconds: 2.0,
    maximumMilliseconds: 3.0,
  };
  return {
    schemaVersion: 1,
    run,
    fixtureGeneration: 'public-synthetic-graph-product-v1',
    iterationsPerJob: 31,
    host: {
      architecture: 'arm64',
      hardwareModel: 'Mac16,6',
      operatingSystem: '26.5.2',
      operatingSystemBuild: '25F84',
      physicalMemoryBytes: 36_000_000_000,
      powerSource: 'ac',
      thermalState: 'nominal',
      lowPowerModeEnabled: false,
    },
    jobs: JOBS.map(job => ({
      job,
      outcome: 'facts',
      sampleCount: 31,
      wall: {...summary},
      cpu: {...summary},
    })),
  };
}

function writeFragments(root, prefix = 'run') {
  const paths = [];
  for (let run = 1; run <= 3; run += 1) {
    const target = join(root, `${prefix}-${run}.json`);
    writeFileSync(target, JSON.stringify(makeFragment(run)));
    paths.push(target);
  }
  return paths;
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'graph-query-receipt-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('three strict fragments form a content-free exact receipt', () => {
  const document = withTempDir(dir => {
    const paths = writeFragments(dir);
    return assemble(paths, '1.2.3', '456', 'a'.repeat(40));
  });

  assert.equal(document.schemaVersion, 1);
  assert.equal(document.build.commit, 'a'.repeat(40));
  assert.deepEqual(document.runs.map(run => run.run), [1, 2, 3]);
  assert.deepEqual(document.runs[0].jobs.map(job => job.job), JOBS);
  const encoded = canonicalJson(document);
  for (const forbidden of [
    'meetingID',
    'segmentID',
    'trace',
    'transcript',
    'Ana',
    'Planning baseline',
    'databasePath',
    'rawError',
  ]) {
    assert.ok(!encoded.includes(forbidden), `receipt must not include ${forbidden}`);
  }
});

test('requires contiguous runs and matching host', () => {
  withTempDir(dir => {
    const paths = writeFragments(dir);
    writeFileSync(paths[2], JSON.stringify(makeFragment(4)));
    assert.throws(
      () => assemble(paths, '1.0', '2', 'a'.repeat(40)),
      error => error instanceof GraphQueryReceiptError && /contiguous/.test(error.message),
    );

    const hostPaths = writeFragments(dir, 'host');
    const changedHost = makeFragment(3);
    changedHost.host.hardwareModel = 'Mac99,1';
    writeFileSync(hostPaths[2], JSON.stringify(changedHost));
    assert.throws(
      () => assemble(hostPaths, '1.0', '2', 'a'.repeat(40)),
      error => error instanceof GraphQueryReceiptError && /hosts/.test(error.message),
    );
  });
});

test('rejects schema drift, duplicates, and non-finite values', () => {
  const drifted = makeFragment(1);
  drifted.meetingID = 'private';
  assert.throws(
    () => validateFragment(drifted, 'extra'),
    error => error instanceof GraphQueryReceiptError && /schema/.test(error.message),
  );

  withTempDir(dir => {
    const dupPath = join(dir, 'duplicate.json');
    writeFileSync(dupPath, '{"schemaVersion":1,"schemaVersion":1}');
    assert.throws(
      () => readFragment(dupPath),
      error => error instanceof GraphQueryReceiptError && /duplicate/.test(error.message),
    );
  });

  const nonFinite = makeFragment(1);
  nonFinite.jobs[0].wall.p95Milliseconds = Number.POSITIVE_INFINITY;
  assert.throws(
    () => validateFragment(nonFinite, 'nonfinite'),
    error => error instanceof GraphQueryReceiptError && /finite/.test(error.message),
  );
});

test('rejects missing, non-factful, or inconsistent job samples', () => {
  const missing = makeFragment(1);
  missing.jobs.pop();
  assert.throws(
    () => validateFragment(missing, 'missing'),
    error => error instanceof GraphQueryReceiptError && /job matrix/.test(error.message),
  );

  const failed = makeFragment(1);
  failed.jobs[2].outcome = 'failed';
  assert.throws(
    () => validateFragment(failed, 'failed'),
    error => error instanceof GraphQueryReceiptError && /factful/.test(error.message),
  );

  const inconsistent = makeFragment(1);
  inconsistent.jobs[4].sampleCount = 30;
  assert.throws(
    () => validateFragment(inconsistent, 'inconsistent'),
    error => error instanceof GraphQueryReceiptError && /inconsistent/.test(error.message),
  );
});

test('rejects unready host, invalid provenance, or too few runs', () => {
  const battery = makeFragment(1);
  battery.host.powerSource = 'battery';
  assert.throws(
    () => validateFragment(battery, 'battery'),
    error => error instanceof GraphQueryReceiptError && /measurement-ready/.test(error.message),
  );
  assert.throws(
    () => assemble([], '1.0', '2', 'a'.repeat(40)),
    error => error instanceof GraphQueryReceiptError && /three/.test(error.message),
  );

  withTempDir(dir => {
    const paths = writeFragments(dir);
    assert.throws(
      () => assemble(paths, '1.0', '2', 'A'.repeat(40)),
      error => error instanceof GraphQueryReceiptError && /commit/.test(error.message),
    );
    assert.throws(
      () => assemble(paths, 'private', '2', 'a'.repeat(40)),
      error => error instanceof GraphQueryReceiptError && /version/.test(error.message),
    );
    assert.throws(
      () => assemble(paths, '1.2.3', 'secret', 'a'.repeat(40)),
      error => error instanceof GraphQueryReceiptError && /build/.test(error.message),
    );
  });
});

test('private writer is mode 0600 and never replaces', () => {
  withTempDir(dir => {
    const output = join(dir, 'nested', 'receipt.json');
    writePrivateJson(output, {schemaVersion: 1});
    assert.equal(statSync(output).mode & 0o777, 0o600);
    assert.deepEqual(JSON.parse(readFileSync(output, 'utf8')), {schemaVersion: 1});
    assert.throws(
      () => writePrivateJson(output, {schemaVersion: 2}),
      error => error instanceof GraphQueryReceiptError && /exists/.test(error.message),
    );
    assert.deepEqual(JSON.parse(readFileSync(output, 'utf8')), {schemaVersion: 1});
  });
});

test('cli assembles a receipt and returns 64 on invalid arguments', () => {
  withTempDir(dir => {
    const paths = writeFragments(dir);
    const output = join(dir, 'out.json');
    const code = main([
      ...paths.flatMap(path => ['--fragment', path]),
      '--version', '1.2.3',
      '--build', '456',
      '--commit', 'a'.repeat(40),
      '--output', output,
    ]);
    assert.equal(code, 0);
    const parsed = JSON.parse(readFileSync(output, 'utf8'));
    assert.equal(parsed.kind, 'meeting-memory-graph-query-product-timing');
  });
});

test('runner rejects invalid arguments and ad-hoc signing before build', () => {
  const helpResult = spawnSync(RUNNER, ['--help'], {encoding: 'utf8'});
  assert.equal(helpResult.status, 0);
  assert.ok(helpResult.stderr.includes('--iterations <5...1000>'));

  const cases = [
    [[], '--version is required'],
    [['--version', '1.0', '--build', '1', '--runs', '2'], '--runs'],
    [['--version', '1.0', '--build', '1', '--iterations', '1001'], '--iterations'],
  ];
  for (const [args, expected] of cases) {
    const result = spawnSync(RUNNER, args, {encoding: 'utf8'});
    assert.equal(result.status, 64);
    assert.ok(result.stderr.includes(expected), `expected ${expected} in ${result.stderr}`);
  }

  const adHocResult = spawnSync(RUNNER, ['--version', '1.0', '--build', '1'], {
    encoding: 'utf8',
    env: {...process.env, PORTAVOZ_SIGN_IDENTITY: '-'},
  });
  assert.equal(adHocResult.status, 64);
  assert.ok(adHocResult.stderr.includes('real Developer ID identity'));

  const makeResult = spawnSync(
    'make',
    [
      '-n',
      'meeting-memory-graph-query-receipt',
      'PORTAVOZ_GRAPH_QUERY_VERSION=1.0',
      'PORTAVOZ_GRAPH_QUERY_BUILD=1',
      'PORTAVOZ_SIGN_IDENTITY=TEST-SIGNING-IDENTITY',
    ],
    {cwd: REPOSITORY, encoding: 'utf8'},
  );
  assert.equal(makeResult.status, 0, makeResult.stderr);
  assert.ok(makeResult.stdout.includes('PORTAVOZ_SIGN_IDENTITY=TEST-SIGNING-IDENTITY'));
});
