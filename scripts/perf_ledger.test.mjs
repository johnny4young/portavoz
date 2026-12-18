import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  ContractError,
  DIAGNOSTIC,
  FAIL,
  NOT_MEASURED,
  PASS,
  REGRESSION,
  UNRESOLVED,
  UNSTABLE,
  buildDocument,
  evaluate,
  exitCode,
  loadContract,
  medianSelector,
  renderMarkdown,
  selectValue,
} from './perf_ledger.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'perf_ledger.mjs');

const HOST = {
  architecture: 'arm64',
  operatingSystem: 'Version 26.5.2 (Build 25F84)',
  physicalMemoryBytes: 38654705664,
  processorCount: 14,
};

function contract(...metrics) {
  return {
    schemaVersion: 1,
    authority: {requiredArchitecture: 'arm64'},
    regression: {
      latencyToleranceFraction: 0.15,
      footprintToleranceFraction: 0.2,
    },
    metrics,
  };
}

function latencyMetric(overrides = {}) {
  return {
    id: 'search.exact.p95',
    journey: 'Search',
    title: 'Exact search',
    harness: 'scale',
    unit: 'ms',
    budgetMaximum: 50,
    select: {
      list: 'library',
      where: {totalSegments: 100000},
      path: ['exactSearch', 'p95Milliseconds'],
    },
    ...overrides,
  };
}

function scaleReport(p95, host = null) {
  return {
    buildConfiguration: 'release',
    host: {...(host ?? HOST)},
    library: [
      {totalSegments: 1000, exactSearch: {p95Milliseconds: 0.5}},
      {totalSegments: 100000, exactSearch: {p95Milliseconds: p95}},
    ],
  };
}

function dispersedReport(p50, p95, samples = 20) {
  const report = scaleReport(p95);
  report.library[1].exactSearch.p50Milliseconds = p50;
  report.library[1].exactSearch.sampleCount = samples;
  return report;
}

function toolchainReport(swift) {
  const report = scaleReport(30.0);
  if (swift !== null) {
    report.toolchain = {swift, target: 'arm64-apple-macosx26.0'};
  }
  return report;
}

// Budget rules

test('value within its budget passes', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: scaleReport(30.0)});
  assert.equal(ledger.results[0].status, PASS);
  assert.equal(exitCode(ledger), 0);
});

test('value over its budget fails the run', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: scaleReport(50.01)});
  assert.equal(ledger.results[0].status, FAIL);
  assert.equal(exitCode(ledger), 1);
});

test('budget is inclusive', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: scaleReport(50.0)});
  assert.equal(ledger.results[0].status, PASS);
});

test('minimum budget fails below the floor', () => {
  const metric = latencyMetric({id: 'refine.speed', unit: 'factor', budgetMinimum: 15});
  delete metric.budgetMaximum;
  const ledger = evaluate(contract(metric), {scale: scaleReport(9.0)});
  assert.equal(ledger.results[0].status, FAIL);
});

test('metric without a budget is diagnostic and never fails', () => {
  const metric = latencyMetric();
  delete metric.budgetMaximum;
  const ledger = evaluate(contract(metric), {scale: scaleReport(9999.0)});
  assert.equal(ledger.results[0].status, DIAGNOSTIC);
  assert.equal(exitCode(ledger), 0);
});

// Regression rules

test('latency beyond tolerance is a candidate not a failure', () => {
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: scaleReport(24.0)},
    {scale: scaleReport(20.0)},
  );
  const result = ledger.results[0];
  assert.equal(result.status, REGRESSION);
  assert.ok(Math.abs(result.changeFraction - 0.2) < 1e-6);
  assert.equal(exitCode(ledger), 2);
  assert.equal(exitCode(ledger, {strict: true}), 1);
});

test('tolerance is exclusive for latency regression rules', () => {
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: scaleReport(23.0)},
    {scale: scaleReport(20.0)},
  );
  assert.ok(Math.abs(ledger.results[0].changeFraction - 0.15) < 1e-12);
  assert.equal(ledger.results[0].status, PASS);
});

test('latency inside tolerance still passes', () => {
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: scaleReport(22.9)},
    {scale: scaleReport(20.0)},
  );
  assert.equal(ledger.results[0].status, PASS);
});

test('improvement is never a regression', () => {
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: scaleReport(5.0)},
    {scale: scaleReport(40.0)},
  );
  assert.equal(ledger.results[0].status, PASS);
  assert.ok(ledger.results[0].changeFraction < 0);
});

test('footprint uses the wider memory tolerance', () => {
  const metric = latencyMetric({unit: 'bytes', budgetMaximum: 10 ** 9});
  const ledger = evaluate(
    contract(metric),
    {scale: scaleReport(1_180_000)},
    {scale: scaleReport(1_000_000)},
  );
  assert.equal(ledger.results[0].status, PASS);
});

test('budget failure outranks a regression', () => {
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: scaleReport(80.0)},
    {scale: scaleReport(20.0)},
  );
  assert.equal(ledger.results[0].status, FAIL);
});

// Honesty rules

test('missing harness is reported not dropped', () => {
  const declared = latencyMetric({harness: 'manual', source: 'portavoz-cli bench-m2'});
  delete declared.select;
  const ledger = evaluate(contract(declared), {});
  const result = ledger.results[0];
  assert.equal(result.status, NOT_MEASURED);
  assert.match(result.detail, /bench-m2/);
  assert.match(renderMarkdown(ledger), /not measured/);
  assert.equal(exitCode(ledger), 0);
});

test('report without the declared checkpoint is unresolved', () => {
  const report = scaleReport(30.0);
  report.library = [report.library[0]];
  const ledger = evaluate(contract(latencyMetric()), {scale: report});
  assert.equal(ledger.results[0].status, UNRESOLVED);
  assert.equal(exitCode(ledger), 1);
});

test('unresolved metrics are explained in the scorecard', () => {
  const report = scaleReport(30.0);
  report.library = [report.library[0]];
  const ledger = evaluate(contract(latencyMetric()), {scale: report});
  const markdown = renderMarkdown(ledger);
  assert.ok(markdown.includes('## Unresolved'));
  assert.ok(markdown.split('## Unresolved')[1].includes('Exact search'));
  assert.ok(markdown.includes('no such checkpoint'));
});

test('a report handed to a manual metric does not crash', () => {
  const manual = latencyMetric({harness: 'manual', source: 'portavoz-cli der'});
  delete manual.select;
  const ledger = evaluate(contract(manual), {manual: scaleReport(30.0)});
  assert.equal(ledger.results[0].status, NOT_MEASURED);
  assert.match(ledger.results[0].detail, /der/);
});

test('every declared metric appears in the scorecard', () => {
  const manual = latencyMetric({id: 'manual.metric', harness: 'manual'});
  delete manual.select;
  const ledger = evaluate(contract(latencyMetric(), manual), {scale: scaleReport(10.0)});
  assert.ok(renderMarkdown(ledger).includes('Exact search'));
  assert.equal(ledger.results.length, 2);
});

// Authority rules

test('single release host is authoritative', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: scaleReport(10.0)});
  assert.equal(ledger.authority, 'authoritative');
});

test('mixed machines are only informational', () => {
  const other = {...HOST, processorCount: 8, physicalMemoryBytes: 8 * 1024 ** 3};
  const second = latencyMetric({id: 'second', harness: 'semantic'});
  const ledger = evaluate(contract(latencyMetric(), second), {
    scale: scaleReport(10.0),
    semantic: scaleReport(10.0, other),
  });
  assert.equal(ledger.authority, 'informational');
  assert.match(ledger.authorityReason, /more than one host/);
});

test('differently spelled OS on one machine keeps authority', () => {
  const terse = {architecture: 'arm64', operatingSystem: '26.5.2'};
  const second = latencyMetric({id: 'second', harness: 'detail-ui'});
  const ledger = evaluate(contract(latencyMetric(), second), {
    scale: scaleReport(10.0),
    'detail-ui': scaleReport(10.0, terse),
  });
  assert.equal(ledger.authority, 'authoritative');
});

test('non-Apple Silicon is informational', () => {
  const intel = {...HOST, architecture: 'x86_64'};
  const ledger = evaluate(contract(latencyMetric()), {scale: scaleReport(10.0, intel)});
  assert.equal(ledger.authority, 'informational');
});

test('debug build is informational', () => {
  const report = scaleReport(10.0);
  report.buildConfiguration = 'debug';
  const ledger = evaluate(contract(latencyMetric()), {scale: report});
  assert.equal(ledger.authority, 'informational');
  assert.match(ledger.authorityReason, /release/);
});

test('baseline from another machine is informational', () => {
  const other = {...HOST, processorCount: 8};
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: scaleReport(10.0)},
    {scale: scaleReport(10.0, other)},
  );
  assert.equal(ledger.authority, 'informational');
  assert.match(ledger.authorityReason, /different machine/);
});

test('OS upgrade on the same Mac keeps the baseline', () => {
  const upgraded = {...HOST, operatingSystem: 'Version 27.0 (Build 27A1)'};
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: scaleReport(10.0, upgraded)},
    {scale: scaleReport(10.0)},
  );
  assert.equal(ledger.authority, 'authoritative');
});

// Stability rules

test('a dispersed over-budget metric withholds the verdict', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: dispersedReport(40.0, 60.0)});
  const result = ledger.results[0];
  assert.equal(result.status, UNSTABLE);
  assert.ok(Math.abs(result.dispersion - 1.5) < 1e-12);
  assert.equal(exitCode(ledger), 1);
  const markdown = renderMarkdown(ledger);
  assert.ok(markdown.includes('Verdict withheld'));
  assert.ok(markdown.includes('1.50x its own median'));
});

test('a tight over-budget metric still fails', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: dispersedReport(58.0, 60.0)});
  assert.equal(ledger.results[0].status, FAIL);
  assert.equal(ledger.results[0].dispersion, null);
});

test('dispersion inside budget passes but is reported', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: dispersedReport(20.0, 40.0)});
  const result = ledger.results[0];
  assert.equal(result.status, PASS);
  assert.ok(Math.abs(result.dispersion - 2.0) < 1e-12);
  assert.ok(renderMarkdown(ledger).includes('Noisy but inside budget'));
});

test('any dispersion costs the run its authority', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: dispersedReport(20.0, 40.0)});
  assert.equal(ledger.authority, 'informational');
  assert.match(ledger.authorityReason, /machine was busy/);
});

test('a tight distribution keeps authority', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: dispersedReport(29.0, 30.0)});
  assert.equal(ledger.authority, 'authoritative');
  assert.equal(ledger.results[0].dispersion, null);
});

test('tiny measurements are exempt', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: dispersedReport(0.4, 0.6)});
  assert.equal(ledger.results[0].dispersion, null);
  assert.equal(ledger.authority, 'authoritative');
});

test('a scalar metric carries no dispersion', () => {
  const metric = latencyMetric({select: {path: ['firstGeneration', 'wallMs']}});
  const ledger = evaluate(contract(metric), {scale: {firstGeneration: {wallMs: 10.0}}});
  assert.equal(ledger.results[0].dispersion, null);
  assert.equal(ledger.results[0].status, PASS);
});

test('medianSelector mirrors only percentile paths', () => {
  assert.deepEqual(medianSelector({list: 'x', path: ['wallTime', 'p95Milliseconds']}), {
    list: 'x',
    path: ['wallTime', 'p50Milliseconds'],
  });
  assert.equal(medianSelector({path: ['firstGeneration', 'wallMs']}), null);
});

test('too few samples cannot prove a busy machine', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: dispersedReport(40.0, 60.0, 3)});
  assert.equal(ledger.results[0].dispersion, null);
  assert.equal(ledger.results[0].status, FAIL);
});

test('byte metrics are exempt from the contention rule', () => {
  const metric = latencyMetric({unit: 'bytes', budgetMaximum: 10});
  const ledger = evaluate(contract(metric), {scale: dispersedReport(40.0, 60.0)});
  assert.equal(ledger.results[0].dispersion, null);
  assert.equal(ledger.results[0].status, FAIL);
});

// Toolchain rules

test('toolchain is recorded and shown', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: toolchainReport('6.3.3')});
  assert.equal(ledger.toolchain.swift, '6.3.3');
  assert.ok(renderMarkdown(ledger).includes('Swift 6.3.3'));
  assert.equal(buildDocument(ledger).toolchain.swift, '6.3.3');
});

test('a baseline without a toolchain says so', () => {
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: toolchainReport('6.3.3')},
    {scale: toolchainReport(null)},
  );
  assert.match(ledger.comparability, /predates toolchain recording/);
  assert.ok(renderMarkdown(ledger).includes('Comparability'));
});

test('a different toolchain is flagged as an attribution caveat', () => {
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: toolchainReport('6.3.3')},
    {scale: toolchainReport('6.2.0')},
  );
  assert.match(ledger.comparability, /6\.2\.0/);
  assert.match(ledger.comparability, /codegen/);
  assert.equal(ledger.authority, 'authoritative');
});

test('the same toolchain leaves the comparison clean', () => {
  const ledger = evaluate(
    contract(latencyMetric()),
    {scale: toolchainReport('6.3.3')},
    {scale: toolchainReport('6.3.3')},
  );
  assert.equal(ledger.comparability, '');
  assert.equal(renderMarkdown(ledger).includes('Comparability'), false);
});

test('a run without a baseline raises no caveat', () => {
  const ledger = evaluate(contract(latencyMetric()), {scale: toolchainReport('6.3.3')});
  assert.equal(ledger.comparability, '');
});

// Selector rules

test('where clause picks the declared checkpoint', () => {
  const value = selectValue(scaleReport(42.0), {
    list: 'library',
    where: {totalSegments: 100000},
    path: ['exactSearch', 'p95Milliseconds'],
  });
  assert.equal(value, 42.0);
});

test('absent path resolves to null rather than throwing', () => {
  assert.equal(
    selectValue(scaleReport(1.0), {
      list: 'library',
      where: {totalSegments: 100000},
      path: ['nope', 'p95Milliseconds'],
    }),
    null,
  );
});

test('booleans are not measurements', () => {
  assert.equal(selectValue({ok: true}, {path: ['ok']}), null);
});

// Contract rules and CLI

test('contract validation refuses bad schema, duplicates, and missing selectors', () => {
  const dir = mkdtempSync(join(tmpdir(), 'perf-ledger-contract-'));
  try {
    const write = (name, payload) => {
      const file = join(dir, name);
      writeFileSync(file, JSON.stringify(payload), 'utf8');
      return file;
    };
    assert.throws(
      () => loadContract(write('bad-ver.json', {...contract(latencyMetric()), schemaVersion: 99})),
      ContractError,
    );
    assert.throws(
      () => loadContract(write('dup.json', contract(latencyMetric(), latencyMetric()))),
      ContractError,
    );
    const missing = latencyMetric();
    delete missing.select;
    assert.throws(() => loadContract(write('no-sel.json', contract(missing))), ContractError);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('the shipped contract is valid and covers every journey', () => {
  const shipped = loadContract(join(ROOT, 'docs', 'evidence', 'perf-thresholds.json'));
  const journeys = new Set(shipped.metrics.map(m => m.journey));
  for (const required of ['Search', 'Meeting Detail', 'Recording', 'Capture']) {
    assert.ok(journeys.has(required), `missing journey ${required}`);
  }
  const allowed = new Set(['scale', 'semantic', 'spotlight', 'waveform', 'detail-ui', 'manual']);
  for (const metric of shipped.metrics) {
    assert.ok(allowed.has(metric.harness), metric.id);
  }
});

test('CLI writes JSON and Markdown outputs and honors --strict exit codes', () => {
  const dir = mkdtempSync(join(tmpdir(), 'perf-ledger-cli-'));
  try {
    const thresholds = join(dir, 'thresholds.json');
    const reportPath = join(dir, 'scale.json');
    const baselinePath = join(dir, 'baseline.json');
    const jsonOut = join(dir, 'ledger.json');
    const mdOut = join(dir, 'ledger.md');
    writeFileSync(thresholds, JSON.stringify(contract(latencyMetric())), 'utf8');
    writeFileSync(reportPath, JSON.stringify(scaleReport(24.0)), 'utf8');
    writeFileSync(baselinePath, JSON.stringify(scaleReport(20.0)), 'utf8');

    const candidate = spawnSync(
      process.execPath,
      [
        SCRIPT,
        '--thresholds',
        thresholds,
        '--report',
        `scale=${reportPath}`,
        '--baseline',
        `scale=${baselinePath}`,
        '--generated-at',
        '2026-12-14T00:00:00Z',
        '--json-output',
        jsonOut,
        '--markdown-output',
        mdOut,
      ],
      {encoding: 'utf8'},
    );
    assert.equal(candidate.status, 2, candidate.stderr);
    const parsed = JSON.parse(readFileSync(jsonOut, 'utf8'));
    assert.equal(parsed.authority, 'authoritative');
    assert.equal(parsed.summary.regressionCandidates, 1);
    assert.match(readFileSync(mdOut, 'utf8'), /Regression candidates/);

    const strict = spawnSync(
      process.execPath,
      [
        SCRIPT,
        '--thresholds',
        thresholds,
        '--report',
        `scale=${reportPath}`,
        '--baseline',
        `scale=${baselinePath}`,
        '--strict',
      ],
      {encoding: 'utf8'},
    );
    assert.equal(strict.status, 1);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI refuses a run without any harness report and writes no scorecard', () => {
  const dir = mkdtempSync(join(tmpdir(), 'perf-ledger-empty-'));
  try {
    const jsonOut = join(dir, 'ledger.json');
    const mdOut = join(dir, 'ledger.md');
    const empty = spawnSync(
      process.execPath,
      [
        SCRIPT,
        '--thresholds',
        join(ROOT, 'docs', 'evidence', 'perf-thresholds.json'),
        '--json-output',
        jsonOut,
        '--markdown-output',
        mdOut,
      ],
      {encoding: 'utf8'},
    );
    assert.equal(empty.status, 1);
    assert.match(empty.stderr, /no harness report/);
    assert.deepEqual([existsSync(jsonOut), existsSync(mdOut)], [false, false]);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI delivers a scorecard larger than the pipe buffer whole', () => {
  const dir = mkdtempSync(join(tmpdir(), 'perf-ledger-pipe-'));
  try {
    const thresholds = join(dir, 'thresholds.json');
    const reportPath = join(dir, 'scale.json');
    const mdOut = join(dir, 'ledger.md');
    const metrics = Array.from({length: 3000}, (_, i) => latencyMetric({id: `metric-${i}`}));
    writeFileSync(thresholds, JSON.stringify(contract(...metrics)), 'utf8');
    writeFileSync(reportPath, JSON.stringify(scaleReport(24.0)), 'utf8');
    const args = [SCRIPT, '--thresholds', thresholds, '--report', `scale=${reportPath}`, '--markdown-output', mdOut];
    const large = spawnSync('/bin/sh', ['-c', '"$0" "$@" | { sleep 0.5; cat; }', process.execPath, ...args], {
      encoding: 'utf8',
    });
    assert.equal(large.stdout, `${readFileSync(mdOut, 'utf8')}\n`);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI refuses a flag whose value is missing instead of taking the next flag', () => {
  const dir = mkdtempSync(join(tmpdir(), 'perf-ledger-flag-'));
  try {
    writeFileSync(join(dir, 'thresholds.json'), JSON.stringify(contract(latencyMetric())), 'utf8');
    writeFileSync(join(dir, 'scale.json'), JSON.stringify(scaleReport(24.0)), 'utf8');
    writeFileSync(join(dir, 'baseline.json'), JSON.stringify(scaleReport(20.0)), 'utf8');
    const inputs = ['--thresholds', 'thresholds.json', '--report', 'scale=scale.json', '--baseline', 'scale=baseline.json'];
    const before = readdirSync(dir);
    const result = spawnSync(process.execPath, [SCRIPT, ...inputs, '--json-output', '--strict'], {
      cwd: dir,
      encoding: 'utf8',
    });
    assert.equal(result.status, 1);
    assert.match(result.stderr, /missing value for --json-output/);
    assert.deepEqual(readdirSync(dir), before);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
