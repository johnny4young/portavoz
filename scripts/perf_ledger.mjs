#!/usr/bin/env node
// Evaluate Portavoz's release performance ledger.
//
// Reads the declared threshold contract, resolves each metric out of the
// harness reports it was given, compares them against their budget and the
// committed baseline, and answers with one scorecard and one exit code.
//
// Exit codes: 0 when every measured journey is inside its budget; 1 on a budget
// miss, unresolved metric, unstable over-budget metric, or no report at all; 2
// when the only findings are regression candidates (or 1 under `--strict`).

import {readFileSync, writeFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

export const CONTRACT_SCHEMA_VERSION = 1;
export const LEDGER_SCHEMA_VERSION = 1;

export const PASS = 'pass';
export const FAIL = 'fail';
export const REGRESSION = 'regression-candidate';
export const DIAGNOSTIC = 'diagnostic';
export const NOT_MEASURED = 'not-measured';
export const UNRESOLVED = 'unresolved';
export const UNSTABLE = 'unstable';

// Units where a wide p95/p50 spread means the process was descheduled.
export const TIMED_UNITS = new Set(['ms', 's']);

// Upgrading macOS on the same Mac must not silently discard the baseline.
export const OS_KEYS = new Set(['operatingSystem', 'operatingSystemBuild']);

export const STATUS_MARK = Object.freeze({
  [PASS]: '✅ pass',
  [FAIL]: '❌ FAIL',
  [REGRESSION]: '⚠️ regression candidate',
  [DIAGNOSTIC]: '· diagnostic',
  [NOT_MEASURED]: '— not measured',
  [UNRESOLVED]: '? unresolved',
  [UNSTABLE]: '🎲 unstable — no verdict',
});

export class ContractError extends Error {}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function sortedJson(value) {
  if (Array.isArray(value)) {
    return value.map(sortedJson);
  }
  if (isPlainObject(value)) {
    const out = {};
    for (const key of Object.keys(value).sort()) {
      out[key] = sortedJson(value[key]);
    }
    return out;
  }
  return value;
}

export class MetricResult {
  constructor({
    identifier,
    journey,
    title,
    unit,
    status,
    harness,
    measured = null,
    budgetMaximum = null,
    budgetMinimum = null,
    baseline = null,
    changeFraction = null,
    dispersion = null,
    detail = '',
  }) {
    this.identifier = identifier;
    this.journey = journey;
    this.title = title;
    this.unit = unit;
    this.status = status;
    this.harness = harness;
    this.measured = measured;
    this.budgetMaximum = budgetMaximum;
    this.budgetMinimum = budgetMinimum;
    this.baseline = baseline;
    this.changeFraction = changeFraction;
    this.dispersion = dispersion;
    this.detail = detail;
  }

  asDict() {
    const payload = {
      id: this.identifier,
      journey: this.journey,
      title: this.title,
      unit: this.unit,
      harness: this.harness,
      status: this.status,
    };
    const optional = [
      ['measured', this.measured],
      ['budgetMaximum', this.budgetMaximum],
      ['budgetMinimum', this.budgetMinimum],
      ['baseline', this.baseline],
      ['changeFraction', this.changeFraction],
      ['dispersion', this.dispersion],
    ];
    for (const [key, value] of optional) {
      if (value !== null && value !== undefined) {
        payload[key] = value;
      }
    }
    if (this.detail) {
      payload.detail = this.detail;
    }
    return payload;
  }
}

export class Ledger {
  constructor() {
    this.results = [];
    this.authority = 'informational';
    this.authorityReason = '';
    this.hosts = {};
    this.toolchain = {};
    this.comparability = '';
  }

  get failures() {
    return this.results.filter(r => r.status === FAIL);
  }

  get regressions() {
    return this.results.filter(r => r.status === REGRESSION);
  }

  get unresolved() {
    return this.results.filter(r => r.status === UNRESOLVED);
  }

  get notMeasured() {
    return this.results.filter(r => r.status === NOT_MEASURED);
  }

  get unstable() {
    return this.results.filter(r => r.status === UNSTABLE);
  }

  get dispersed() {
    return this.results.filter(r => r.dispersion !== null && r.dispersion !== undefined);
  }
}

export function loadContract(filePath) {
  const contract = JSON.parse(readFileSync(filePath, 'utf8'));
  const version = contract.schemaVersion;
  if (version !== CONTRACT_SCHEMA_VERSION) {
    throw new ContractError(
      `threshold contract schemaVersion ${JSON.stringify(version)} is not ${CONTRACT_SCHEMA_VERSION}`,
    );
  }
  const metrics = contract.metrics;
  if (!Array.isArray(metrics) || metrics.length === 0) {
    throw new ContractError('threshold contract declares no metrics');
  }
  const seen = new Set();
  for (const metric of metrics) {
    for (const key of ['id', 'journey', 'title', 'unit', 'harness']) {
      if (!metric[key]) {
        throw new ContractError(`metric is missing '${key}': ${JSON.stringify(metric)}`);
      }
    }
    const identifier = metric.id;
    if (seen.has(identifier)) {
      throw new ContractError(`duplicate metric id '${identifier}'`);
    }
    seen.add(identifier);
    if (metric.select == null && metric.harness !== 'manual') {
      throw new ContractError(`metric '${identifier}' has no selector and is not manual`);
    }
  }
  return contract;
}

export function selectValue(report, selector) {
  let node = report;
  const listKey = selector.list;
  if (listKey !== undefined && listKey !== null) {
    const entries = isPlainObject(node) ? node[listKey] : null;
    if (!Array.isArray(entries)) {
      return null;
    }
    const where = selector.where ?? {};
    const whereEntries = Object.entries(where);
    node =
      entries.find(
        entry =>
          isPlainObject(entry) && whereEntries.every(([key, value]) => entry[key] === value),
      ) ?? null;
    if (node === null) {
      return null;
    }
  }
  for (const step of selector.path ?? []) {
    if (!isPlainObject(node) || !Object.prototype.hasOwnProperty.call(node, step)) {
      return null;
    }
    node = node[step];
  }
  if (typeof node === 'boolean' || typeof node !== 'number' || !Number.isFinite(node)) {
    return null;
  }
  return node;
}

export function medianSelector(selector) {
  const path = [...(selector.path ?? [])];
  if (path.length === 0 || !path[path.length - 1].includes('p95')) {
    return null;
  }
  path[path.length - 1] = path[path.length - 1].replaceAll('p95', 'p50');
  return {...selector, path};
}

function changeFraction(measured, baseline) {
  if (baseline === 0) {
    return null;
  }
  return (measured - baseline) / baseline;
}

function toleranceFor(unit, regression) {
  if (unit === 'bytes') {
    return Number(regression.footprintToleranceFraction ?? 0.2);
  }
  return Number(regression.latencyToleranceFraction ?? 0.15);
}

function dispersionFor(report, selector, measured, unit, stability) {
  if (!TIMED_UNITS.has(unit)) {
    return null;
  }
  const counterpart = medianSelector(selector);
  if (counterpart === null) {
    return null;
  }
  const samples = selectValue(report, {
    ...selector,
    path: [...selector.path.slice(0, -1), 'sampleCount'],
  });
  const minimum = Number(stability.minimumSamplesForDispersion ?? 10);
  if (samples === null || samples < minimum) {
    return null;
  }
  const median = selectValue(report, counterpart);
  const floor = Number(stability.minimumMedianForDispersion ?? 1.0);
  if (median === null || median <= 0 || median < floor) {
    return null;
  }
  const ratio = measured / median;
  const limit = Number(stability.maximumDispersionRatio ?? 1.25);
  return ratio > limit ? ratio : null;
}

function statusFor(result, regressionRules) {
  const measured = result.measured;
  const overBudget =
    (result.budgetMaximum !== null && result.budgetMaximum !== undefined && measured > result.budgetMaximum) ||
    (result.budgetMinimum !== null && result.budgetMinimum !== undefined && measured < result.budgetMinimum);
  if (overBudget) {
    return result.dispersion !== null && result.dispersion !== undefined ? UNSTABLE : FAIL;
  }
  if (result.changeFraction !== null && result.changeFraction !== undefined) {
    const tolerance = toleranceFor(result.unit, regressionRules);
    if (result.changeFraction > tolerance) {
      return REGRESSION;
    }
  }
  if (result.budgetMaximum == null && result.budgetMinimum == null) {
    return DIAGNOSTIC;
  }
  return PASS;
}

function hostsAgree(host, other, ignoring = new Set()) {
  for (const key of Object.keys(host)) {
    if (ignoring.has(key)) continue;
    if (Object.prototype.hasOwnProperty.call(other, key) && host[key] !== other[key]) {
      return false;
    }
  }
  return true;
}

function toolchainOf(reports) {
  const declared = Object.values(reports)
    .filter(isPlainObject)
    .map(report => report.toolchain)
    .filter(tc => isPlainObject(tc) && Object.keys(tc).length > 0);
  if (declared.length === 0) {
    return {};
  }
  return declared.reduce((best, item) =>
    Object.keys(item).length > Object.keys(best).length ? item : best,
  );
}

function applyAuthority(ledger, contract, reports, baselines) {
  const hosts = Object.values(reports)
    .filter(isPlainObject)
    .map(report => report.host)
    .filter(isPlainObject);
  if (hosts.length === 0) {
    ledger.authorityReason = 'no report carried host metadata';
    return;
  }
  const first = hosts.reduce((best, host) =>
    Object.keys(host).length > Object.keys(best).length ? host : best,
  );
  ledger.hosts = first;

  if (hosts.some(host => !hostsAgree(host, first, OS_KEYS))) {
    ledger.authorityReason = 'reports came from more than one host';
    return;
  }

  const required = contract.authority?.requiredArchitecture;
  if (required && first.architecture !== required) {
    ledger.authorityReason = `architecture '${first.architecture}' is not '${required}'`;
    return;
  }

  const configurations = new Set(
    Object.values(reports)
      .filter(report => isPlainObject(report) && report.buildConfiguration != null)
      .map(report => report.buildConfiguration),
  );
  if (configurations.size > 0 && !(configurations.size === 1 && configurations.has('release'))) {
    const sorted = [...configurations].sort().map(c => `'${c}'`).join(', ');
    ledger.authorityReason = `build configuration [${sorted}] is not release`;
    return;
  }

  const baselineHosts = Object.values(baselines)
    .filter(isPlainObject)
    .map(baseline => baseline.host)
    .filter(isPlainObject);
  for (const baselineHost of baselineHosts) {
    if (!hostsAgree(baselineHost, first, OS_KEYS)) {
      ledger.authorityReason = 'the baseline was measured on a different machine';
      return;
    }
  }

  if (ledger.dispersed.length > 0) {
    const worst = ledger.dispersed.reduce((best, r) =>
      (r.dispersion ?? 0) > (best.dispersion ?? 0) ? r : best,
    );
    ledger.authorityReason =
      `samples disagreed with themselves (worst: ${worst.title} at ` +
      `${worst.dispersion.toFixed(2)}x its median) — the machine was busy`;
    return;
  }

  ledger.authority = 'authoritative';
}

function applyComparability(ledger, reports, baselines) {
  ledger.toolchain = toolchainOf(reports);
  const current = ledger.toolchain.swift;
  const baseline = toolchainOf(baselines).swift;
  if (Object.keys(baselines).length === 0) {
    return;
  }
  if (baseline == null) {
    ledger.comparability =
      'the baseline predates toolchain recording, so a codegen difference cannot be ruled out';
  } else if (current && baseline !== current) {
    ledger.comparability =
      `built with Swift ${current}; the baseline used ${baseline}, so a ` +
      'difference may be codegen rather than product code';
  }
}

export function evaluate(contract, reports, baselines = null) {
  const resolvedBaselines = baselines ?? {};
  const regressionRules = contract.regression ?? {};
  const ledger = new Ledger();

  for (const metric of contract.metrics) {
    const harness = metric.harness;
    const result = new MetricResult({
      identifier: metric.id,
      journey: metric.journey,
      title: metric.title,
      unit: metric.unit,
      harness,
      status: NOT_MEASURED,
      budgetMaximum: metric.budgetMaximum ?? null,
      budgetMinimum: metric.budgetMinimum ?? null,
    });

    const report = reports[harness];
    const selector = metric.select;
    if (report == null || selector == null) {
      result.detail = metric.source ?? 'no report supplied for this harness in this run';
      ledger.results.push(result);
      continue;
    }

    const measured = selectValue(report, selector);
    if (measured === null) {
      result.status = UNRESOLVED;
      result.detail = 'the supplied report carries no such checkpoint';
      ledger.results.push(result);
      continue;
    }
    result.measured = measured;
    result.dispersion = dispersionFor(
      report,
      selector,
      measured,
      metric.unit,
      contract.stability ?? {},
    );

    const baselineReport = resolvedBaselines[harness];
    if (baselineReport != null) {
      result.baseline = selectValue(baselineReport, metric.select);
      if (result.baseline !== null) {
        result.changeFraction = changeFraction(measured, result.baseline);
      }
    }

    result.status = statusFor(result, regressionRules);
    ledger.results.push(result);
  }

  applyAuthority(ledger, contract, reports, resolvedBaselines);
  applyComparability(ledger, reports, resolvedBaselines);
  return ledger;
}

function formatGeneralNumber(value) {
  if (value === 0) return '0';
  const abs = Math.abs(value);
  if (abs < 1e-4 || abs >= 1e6) {
    return value.toExponential(5).replace(/\.?0+e/, 'e');
  }
  return Number(value.toPrecision(6)).toString();
}

function formatValue(value, unit) {
  if (value === null || value === undefined) {
    return '—';
  }
  if (unit === 'bytes') {
    return `${(value / (1024 * 1024)).toFixed(2)} MiB`;
  }
  if (unit === 'ms') {
    return `${value.toFixed(2)} ms`;
  }
  if (unit === 's') {
    return `${value.toFixed(2)} s`;
  }
  if (unit === 'fraction') {
    return `${(value * 100).toFixed(2)}%`;
  }
  if (unit === 'factor') {
    return `${value.toFixed(1)}x`;
  }
  return `${formatGeneralNumber(value)} ${unit}`;
}

function formatBudget(result) {
  if (result.budgetMaximum !== null && result.budgetMaximum !== undefined) {
    return `≤ ${formatValue(result.budgetMaximum, result.unit)}`;
  }
  if (result.budgetMinimum !== null && result.budgetMinimum !== undefined) {
    return `≥ ${formatValue(result.budgetMinimum, result.unit)}`;
  }
  return 'diagnostic';
}

function formatSignedPercent(fraction) {
  const pct = fraction * 100;
  const fixed = pct.toFixed(1);
  return `${pct >= 0 && !fixed.startsWith('-') ? '+' : ''}${fixed}%`;
}

export function renderMarkdown(ledger, generatedAt = null) {
  const lines = ['# Portavoz release performance ledger', ''];
  if (generatedAt) {
    lines.push(`Generated: ${generatedAt}`);
  }
  const host = ledger.hosts;
  if (host && Object.keys(host).length > 0) {
    const memGib = Math.floor(Number(host.physicalMemoryBytes ?? 0) / 1024 ** 3);
    lines.push(
      `Host: ${host.architecture ?? 'None'} · ` +
        `${host.processorCount ?? 'None'} cores · ` +
        `${memGib} GiB · ` +
        `${host.operatingSystem ?? 'None'}`,
    );
  }
  if (ledger.toolchain && Object.keys(ledger.toolchain).length > 0) {
    const chain = ledger.toolchain;
    const parts = chain.swift ? [`Swift ${chain.swift}`] : [];
    for (const key of ['target', 'xcode']) {
      if (chain[key]) {
        parts.push(String(chain[key]));
      }
    }
    if (parts.length > 0) {
      lines.push(`Toolchain: ${parts.join(' · ')}`);
    }
  }
  const authority =
    ledger.authority === 'authoritative'
      ? '**authoritative**'
      : `**informational** (${ledger.authorityReason})`;
  lines.push(`Authority: ${authority}`);
  if (ledger.comparability) {
    lines.push(`Comparability: ⚠️ ${ledger.comparability}`);
  }
  lines.push('');

  lines.push(
    '| Journey | Metric | Target | Measured | Baseline | Δ | Status |',
    '|---|---|---|---|---|---|---|',
  );
  for (const result of ledger.results) {
    const change =
      result.changeFraction !== null && result.changeFraction !== undefined
        ? formatSignedPercent(result.changeFraction)
        : '—';
    lines.push(
      `| ${result.journey} | ${result.title} | ${formatBudget(result)} ` +
        `| ${formatValue(result.measured, result.unit)} ` +
        `| ${formatValue(result.baseline, result.unit)} ` +
        `| ${change} | ${STATUS_MARK[result.status] ?? result.status} |`,
    );
  }

  lines.push('');
  if (ledger.failures.length > 0) {
    lines.push('## Budget failures');
    for (const result of ledger.failures) {
      lines.push(
        `- **${result.title}**: ${formatValue(result.measured, result.unit)} vs ${formatBudget(result)}`,
      );
    }
    lines.push('');
  }
  if (ledger.regressions.length > 0) {
    lines.push('## Regression candidates');
    lines.push(
      'PERF-008 needs three stable runs before a regression is real; ' +
        're-run before treating these as release blockers.',
    );
    for (const result of ledger.regressions) {
      lines.push(
        `- **${result.title}**: ${formatSignedPercent(result.changeFraction)} against the baseline`,
      );
    }
    lines.push('');
  }
  if (ledger.unstable.length > 0) {
    lines.push('## Verdict withheld — unstable samples');
    lines.push(
      'These metrics missed their budget, but their own 20 iterations ' +
        'disagreed with each other, so the run cannot convict them. ' +
        'Re-measure on a quiet machine.',
    );
    for (const result of ledger.unstable) {
      lines.push(
        `- **${result.title}**: ${formatValue(result.measured, result.unit)} vs ` +
          `${formatBudget(result)}, but p95 is ${result.dispersion.toFixed(2)}x its own median`,
      );
    }
    lines.push('');
  }
  const noisy = ledger.dispersed.filter(r => r.status !== UNSTABLE);
  if (noisy.length > 0) {
    lines.push('## Noisy but inside budget');
    for (const result of noisy) {
      lines.push(
        `- **${result.title}** — p95 is ${result.dispersion.toFixed(2)}x its own median; the budget held anyway`,
      );
    }
    lines.push('');
  }
  if (ledger.unresolved.length > 0) {
    lines.push('## Unresolved');
    lines.push(
      'These metrics fail the run: the harness reported, but the ' +
        'declared checkpoint was absent — usually a corpus smaller than ' +
        'the contract asks for.',
    );
    for (const result of ledger.unresolved) {
      lines.push(`- **${result.title}** — ${result.detail}`);
    }
    lines.push('');
  }
  if (ledger.notMeasured.length > 0) {
    lines.push('## Declared but not measured in this run');
    for (const result of ledger.notMeasured) {
      lines.push(`- **${result.title}** — ${result.detail}`);
    }
    lines.push('');
  }
  return `${lines.join('\n').trimEnd()}\n`;
}

export function buildDocument(ledger, generatedAt = null) {
  const document = {
    schemaVersion: LEDGER_SCHEMA_VERSION,
    authority: ledger.authority,
    metrics: ledger.results.map(r => r.asDict()),
    summary: {
      failures: ledger.failures.length,
      regressionCandidates: ledger.regressions.length,
      notMeasured: ledger.notMeasured.length,
      unresolved: ledger.unresolved.length,
      unstable: ledger.unstable.length,
      dispersed: ledger.dispersed.length,
    },
  };
  if (generatedAt) {
    document.generatedAt = generatedAt;
  }
  if (ledger.authorityReason) {
    document.authorityReason = ledger.authorityReason;
  }
  if (ledger.hosts && Object.keys(ledger.hosts).length > 0) {
    document.host = ledger.hosts;
  }
  if (ledger.toolchain && Object.keys(ledger.toolchain).length > 0) {
    document.toolchain = ledger.toolchain;
  }
  if (ledger.comparability) {
    document.comparability = ledger.comparability;
  }
  return document;
}

export function exitCode(ledger, {strict = false} = {}) {
  if (ledger.failures.length > 0 || ledger.unresolved.length > 0 || ledger.unstable.length > 0) {
    return 1;
  }
  if (ledger.regressions.length > 0) {
    return strict ? 1 : 2;
  }
  return 0;
}

function parseReportMappings(values) {
  const reports = {};
  for (const raw of values) {
    const separator = raw.indexOf('=');
    if (separator === -1) {
      throw new Error(`error: --report expects harness=path, got '${raw}'`);
    }
    const harness = raw.slice(0, separator);
    const filePath = raw.slice(separator + 1);
    reports[harness] = JSON.parse(readFileSync(filePath, 'utf8'));
  }
  return reports;
}

function parseArgs(argv) {
  const options = {
    thresholds: null,
    reports: [],
    baselines: [],
    jsonOutput: null,
    markdownOutput: null,
    generatedAt: null,
    strict: false,
  };
  const takeValue = (flag, index) => {
    if (index + 1 >= argv.length || argv[index + 1].startsWith('--')) {
      throw new Error(`missing value for ${flag}`);
    }
    return argv[index + 1];
  };
  for (let i = 0; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--thresholds') {
      options.thresholds = takeValue(token, i);
      i += 1;
    } else if (token.startsWith('--thresholds=')) {
      options.thresholds = token.slice('--thresholds='.length);
    } else if (token === '--report') {
      options.reports.push(takeValue(token, i));
      i += 1;
    } else if (token.startsWith('--report=')) {
      options.reports.push(token.slice('--report='.length));
    } else if (token === '--baseline') {
      options.baselines.push(takeValue(token, i));
      i += 1;
    } else if (token.startsWith('--baseline=')) {
      options.baselines.push(token.slice('--baseline='.length));
    } else if (token === '--json-output') {
      options.jsonOutput = takeValue(token, i);
      i += 1;
    } else if (token.startsWith('--json-output=')) {
      options.jsonOutput = token.slice('--json-output='.length);
    } else if (token === '--markdown-output') {
      options.markdownOutput = takeValue(token, i);
      i += 1;
    } else if (token.startsWith('--markdown-output=')) {
      options.markdownOutput = token.slice('--markdown-output='.length);
    } else if (token === '--generated-at') {
      options.generatedAt = takeValue(token, i);
      i += 1;
    } else if (token.startsWith('--generated-at=')) {
      options.generatedAt = token.slice('--generated-at='.length);
    } else if (token === '--strict') {
      options.strict = true;
    } else {
      throw new Error(`unexpected argument: ${token}`);
    }
  }
  if (!options.thresholds) {
    throw new Error('missing required option --thresholds');
  }
  return options;
}

export function main(argv = process.argv.slice(2)) {
  try {
    const options = parseArgs(argv);
    if (options.reports.length === 0) {
      throw new Error('no harness report was supplied, so there is nothing to evaluate');
    }
    const contract = loadContract(options.thresholds);
    const ledger = evaluate(
      contract,
      parseReportMappings(options.reports),
      parseReportMappings(options.baselines),
    );
    const markdown = renderMarkdown(ledger, options.generatedAt);
    const document = buildDocument(ledger, options.generatedAt);
    if (options.jsonOutput) {
      writeFileSync(options.jsonOutput, `${JSON.stringify(sortedJson(document), null, 2)}\n`, 'utf8');
    }
    if (options.markdownOutput) {
      writeFileSync(options.markdownOutput, markdown, 'utf8');
    }
    process.stdout.write(`${markdown}\n`);
    return exitCode(ledger, {strict: options.strict});
  } catch (error) {
    process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
    return 1;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  // process.exit would drop whatever a pipe has not taken yet.
  process.exitCode = main();
}
