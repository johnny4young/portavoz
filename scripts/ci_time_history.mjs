#!/usr/bin/env node
// Report hosted CI time per head, attempt, cohort, and critical path.
//
// Reads GitHub run metadata and job logs through `gh api`; it never checks out
// or runs anything from the heads it measures. `--until` pins the window, so the
// same command reproduces a recorded baseline while GitHub retains the logs.

import {execFile} from 'node:child_process';
import {createHash} from 'node:crypto';
import {chmodSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync} from 'node:fs';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

export const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));

export const REPOSITORY = 'johnny4young/portavoz';
export const WORKFLOWS = Object.freeze(['ci.yml', 'ui-tests.yml']);
export const WORKFLOW_FILES = Object.freeze([join(ROOT, '.github/workflows/ci.yml')]);
// Jobs that no longer exist still have recorded runs, which keep a limit to be judged against.
export const RETIRED_TIMEOUTS = Object.freeze({
  'swift-scope': 5,
  'interruption-controls': 30,
  'build-ui-products': 30,
  'scoped-ui-tests': 22,
  'ui-test-gate': 5,
});
export const EVENTS = Object.freeze(['pull_request', 'push']);
export const BLOCKING = Object.freeze({
  pull_request: new Set([
    'repository-hygiene', 'lint', 'scope', 'swift-scope', 'build-and-test',
    'ios-portability', 'build-ui-products', 'scoped-ui-tests',
    'interruption-controls', 'ui-test-gate', 'ui-tests', 'interruption', 'gate',
  ]),
  push: new Set(['repository-hygiene', 'lint', 'build-and-test', 'ios-portability']),
});
export const NOT_BLOCKING = new Set(['alert', 'meeting-review-comparison']);
export const SLO_EXECUTION_SECONDS = 600;
export const SLO_TOTAL_SECONDS = 1200;
export const ACCEPTANCE_HEADS = 30;
export const ACCEPTANCE_DAYS = 7;
export const COHORTS = Object.freeze([
  'ordinary', 'cache-exact', 'cache-fallback', 'cache-miss', 'cache-rejected', 'cache-cold-policy',
  'toolchain-deps', 'xcode-pin', 'interruption', 'docs-only', 'core-change', 'app-change',
  'ui-selected', 'files-unknown',
]);
export const SLO_EXEMPT = new Set(['xcode-pin', 'interruption']);
export const DOCS_ONLY_PREFIXES = Object.freeze([
  'docs/', 'site/', 'Tests/Tooling/', '.github/ISSUE_TEMPLATE/',
]);
export const DEPENDENCY_FILES = new Set(['Package.swift', 'Package.resolved']);
export const XCODE_PIN_FILE = 'scripts/verify-ci-toolchain.sh';
export const XCODE_PIN = /^[-+].*Xcode_\d/m;
export const INFRASTRUCTURE_STEP =
  /^(Set up job|Complete job|Post |Run actions\/|Verify fixed|Cache checksum|Install checksum|Identify compatible|Restore|Verify cached|Unpack|Archive|Publish|Preserve|Upload|Collect|Resolve the last|Explain the selection|Check Swift cache|Save successful|Save local|Record |Create content-free)/;
export const GATE_JOBS = new Set(['ui-test-gate', 'gate']);
export const RERUN_REFUSED_STEP = 'Refuse to manufacture evidence on a rerun';
export const UI_LANE_FAILED_STEP = 'Fail the lane when its evidence is not complete';
export const UI_RECEIPTS_STEP = "Collect the UI lane's receipts";
export const CAPACITY_ANNOTATION = 'was not acquired by Runner';
const LOG_TIMESTAMP = '^\\S+Z ';
const EXACT_HIT = new RegExp(`${LOG_TIMESTAMP}Cache hit for: `, 'm');
const FALLBACK_HIT = new RegExp(`${LOG_TIMESTAMP}Cache hit for restore-key: `, 'm');
const CACHE_MISS = new RegExp(`${LOG_TIMESTAMP}Cache not found for input keys`, 'm');
const LOOKUP_ONLY = new RegExp(`${LOG_TIMESTAMP}\\s*lookup-only: true\\s*$`, 'm');
const CACHE_REJECTED = new RegExp(
  `${LOG_TIMESTAMP}##\\[warning\\]Cached Swift build state failed freshness`,
  'm',
);
const BUILD_COMPLETE = /Build complete! \((\d+(?:\.\d+)?)s\)/;
const SWIFT_SCOPE = new RegExp(`${LOG_TIMESTAMP}\\s*PORTAVOZ_SWIFT_TEST_SCOPE: ?(.*)$`, 'm');
const UI_SUMMARY = new RegExp(`${LOG_TIMESTAMP}\\s*SUMMARY: ?(.*)$`, 'm');
const UI_TESTS = new RegExp(`${LOG_TIMESTAMP}\\s*TESTS: ?(.*)$`, 'm');
const GATE_ADVISORY = new RegExp(
  `${LOG_TIMESTAMP}##\\[warning\\](?:Known hosted UI infrastructure was unavailable|.*functional evidence remains unverified)`,
  'm',
);
export const SUMMARY_LIMIT = 240;
export const CACHE_VERSION = 4;
export const MISSING_BUILD_LOG = Object.freeze({cache: 'log-unavailable', compile_s: null, swift_scope: null});
export const MISSING_SCOPE_LOG = Object.freeze({summary: null, selectors: null});
export const MISSING_GATE_LOG = Object.freeze({advisory: false});
export const WORKERS = 8;

const NON_PR_LIMIT = /^\$\{\{ github\.event_name != 'pull_request' && (\d+) \|\|/;

export class ReportError extends Error {}
export class NotFound extends ReportError {}
export class ArgumentError extends Error {}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function assertFiniteJson(value) {
  if (typeof value === 'number' && !Number.isFinite(value)) {
    throw new TypeError(`Cannot serialize non-finite number: ${value}`);
  }
  if (Array.isArray(value)) {
    for (const item of value) assertFiniteJson(item);
  } else if (isPlainObject(value)) {
    for (const item of Object.values(value)) assertFiniteJson(item);
  }
}

function sortedJson(value) {
  if (Array.isArray(value)) return value.map(sortedJson);
  if (isPlainObject(value)) {
    const out = {};
    for (const key of Object.keys(value).sort()) {
      out[key] = sortedJson(value[key]);
    }
    return out;
  }
  return value;
}

export function percentile(values, fraction) {
  if (!values.length) {
    return 0;
  }
  const ordered = [...values].sort((a, b) => a - b);
  const index = Math.ceil(fraction * ordered.length) - 1;
  return ordered[Math.max(0, Math.min(index, ordered.length - 1))];
}

export function writeReceipt(filePath, receipt, {rename = renameSync} = {}) {
  assertFiniteJson(receipt);
  const parent = dirname(filePath);
  mkdirSync(parent, {recursive: true, mode: 0o700});
  chmodSync(parent, 0o700);
  const temporary = join(parent, `.${basename(filePath)}.${process.pid}.tmp`);
  try {
    writeFileSync(temporary, `${JSON.stringify(sortedJson(receipt), null, 2)}\n`, 'utf8');
    chmodSync(temporary, 0o600);
    rename(temporary, filePath);
  } finally {
    rmSync(temporary, {force: true});
  }
}

const ISO_TIME =
  /^(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2})(?::(\d{2})(?:\.(\d+))?)?(?:(Z)|([+-])(\d{2}):?(\d{2}))?$/;

export function parseTime(value) {
  if (!value) return null;
  const [iso, date, minutes, seconds = '00', fraction = '', utc, sign, offsetHours = '00', offsetMinutes = '00'] =
    ISO_TIME.exec(value) ?? [];
  const local = iso ? `${date}T${minutes}:${seconds}.${fraction.slice(0, 3).padEnd(3, '0')}Z` : '';
  const localMs = Date.parse(local);
  // Date.parse rolls a day that does not exist into the next month, so it must print back the same.
  if (
    !Number.isFinite(localMs) ||
    new Date(localMs).toISOString() !== local ||
    Number(offsetHours) > 23 ||
    Number(offsetMinutes) > 59
  ) {
    throw new RangeError(`not an ISO time: ${value}`);
  }
  const offsetMs = (Number(offsetHours) * 60 + Number(offsetMinutes)) * 60_000;
  return {ms: sign === '-' ? localMs + offsetMs : localMs - offsetMs, hasTimezone: Boolean(utc || sign)};
}

function roundHalfToEven(value) {
  const floor = Math.floor(value);
  const diff = value - floor;
  if (diff < 0.5) return floor;
  if (diff > 0.5) return floor + 1;
  return floor % 2 === 0 ? floor : floor + 1;
}

export function secondsBetween(start, end) {
  const first = parseTime(start);
  const last = parseTime(end);
  if (first === null || last === null) {
    return null;
  }
  return Math.max(0, roundHalfToEven((last.ms - first.ms) / 1000));
}

export function baseName(jobName) {
  const idx = jobName.indexOf(' (');
  return idx === -1 ? jobName : jobName.slice(0, idx);
}

export function distribution(values) {
  const present = [];
  for (const value of values) {
    if (value !== null && value !== undefined) {
      present.push(value);
    }
  }
  if (present.length === 0) {
    return null;
  }
  return {
    n: present.length,
    p50: percentile(present, 0.5),
    p90: percentile(present, 0.9),
    p95: percentile(present, 0.95),
    max: Math.max(...present),
  };
}

export function declaredTimeouts(paths = WORKFLOW_FILES, event = 'pull_request') {
  const timeouts = {};
  for (const filePath of paths) {
    let job = null;
    for (const line of readFileSync(filePath, 'utf8').split(/\r?\n/)) {
      const declared = /^  ([A-Za-z0-9_-]+):\s*$/.exec(line);
      if (declared) {
        job = declared[1];
        continue;
      }
      if (!job) continue;
      const limit = /^    timeout-minutes: ((?:\$\{\{.*\|\| )?(\d+)(?: \}\})?)\s*$/.exec(line);
      if (limit) {
        const other = NON_PR_LIMIT.exec(limit[1]);
        timeouts[job] = Number.parseInt(
          other && event !== 'pull_request' ? other[1] : limit[2],
          10,
        );
      }
    }
  }
  return timeouts;
}

export function buildLogDigest(log) {
  let cache = 'unknown';
  if (LOOKUP_ONLY.test(log)) cache = 'cold-policy';
  else if (CACHE_REJECTED.test(log)) cache = 'rejected';
  else if (FALLBACK_HIT.test(log)) cache = 'fallback';
  else if (EXACT_HIT.test(log)) cache = 'exact';
  else if (CACHE_MISS.test(log)) cache = 'miss';

  const compileMatch = BUILD_COMPLETE.exec(log);
  const scopeMatch = SWIFT_SCOPE.exec(log);
  const scopeValue = scopeMatch ? scopeMatch[1].trim() : null;
  let swiftScope = null;
  if (scopeValue === null) {
    swiftScope = null;
  } else if (!scopeValue) {
    swiftScope = 'full';
  } else if (scopeValue.startsWith('^(PortavozAppTests\\.')) {
    swiftScope = 'app-only';
  } else {
    swiftScope = 'contract-only';
  }
  return {
    cache,
    compile_s: compileMatch ? roundHalfToEven(Number.parseFloat(compileMatch[1])) : null,
    swift_scope: swiftScope,
  };
}

export function scopeLogDigest(log) {
  const summary = UI_SUMMARY.exec(log);
  const tests = UI_TESTS.exec(log);
  return {
    summary: summary ? summary[1].trim().slice(0, SUMMARY_LIMIT) : null,
    selectors: tests ? tests[1].trim().split(/\s+/).filter(Boolean).length : 0,
  };
}

export function gateLogDigest(log) {
  return {advisory: GATE_ADVISORY.test(log)};
}

export function ranInAttempt(job, attemptStart) {
  const start = parseTime(attemptStart);
  const completed = parseTime(job.completed_at);
  return start === null || completed === null || completed.ms >= start.ms;
}

export function jobRow(job, {workflow, carried}) {
  const labels = job.labels ?? [];
  const started = job.runner_name !== null && job.runner_name !== undefined;
  const runnerLabel = labels.find(label => label.startsWith('macos') || label.startsWith('ubuntu'));
  return {
    name: job.name,
    workflow,
    id: job.id,
    conclusion: job.conclusion ?? null,
    created_at: job.created_at ?? null,
    started_at: job.started_at ?? null,
    completed_at: job.completed_at ?? null,
    queue_s: started ? secondsBetween(job.created_at, job.started_at) : null,
    duration_s: started ? secondsBetween(job.started_at, job.completed_at) : null,
    runner: runnerLabel ? runnerLabel.split('-')[0] : null,
    failed_steps: (job.steps ?? [])
      .filter(step => step.conclusion === 'failure')
      .map(step => step.name),
    carried,
  };
}

export function criticalPath(jobs) {
  const finished = jobs.filter(job => job.duration_s !== null && job.duration_s !== undefined);
  if (finished.length === 0) {
    return [];
  }
  let current = finished.reduce((best, job) =>
    parseTime(job.completed_at).ms > parseTime(best.completed_at).ms ? job : best,
  );
  const pending = finished.filter(job => job.workflow === current.workflow);
  const path = [current.name];
  while (true) {
    const released = parseTime(current.created_at).ms;
    let previous = null;
    for (const candidate of pending) {
      if (candidate === current) continue;
      const done = parseTime(candidate.completed_at).ms;
      if (done <= released && (previous === null || done > parseTime(previous.completed_at).ms)) {
        previous = candidate;
      }
    }
    if (previous === null || (released - parseTime(previous.completed_at).ms) / 1000 > 5) {
      return path.reverse();
    }
    path.push(previous.name);
    current = previous;
  }
}

export function classifyOutcome(
  jobs,
  {timeouts, superseded, runCancelled, advisory, capacity},
) {
  let failed = [];
  const cancelled = [];
  for (const job of jobs) {
    const conclusion = job.conclusion;
    const name = baseName(job.name);
    const limit = timeouts[name];
    const starved = capacity instanceof Set ? capacity.has(name) : Boolean(capacity);
    if (
      conclusion === 'timed_out' ||
      (conclusion === 'cancelled' &&
        !superseded &&
        !starved &&
        limit &&
        job.duration_s !== null &&
        job.duration_s !== undefined &&
        job.duration_s >= limit * 60 - 60)
    ) {
      return 'timeout';
    }
    if (conclusion === 'failure') {
      failed.push(job);
    } else if (conclusion === 'cancelled') {
      cancelled.push(job);
    }
  }
  const causes = failed.filter(job => !GATE_JOBS.has(baseName(job.name)));
  if (causes.length > 0 || cancelled.length > 0) {
    failed = causes;
  }
  if (failed.length > 0) {
    const steps = new Set(failed.flatMap(job => job.failed_steps));
    if (steps.size === 1 && steps.has(RERUN_REFUSED_STEP)) {
      return 'rerun-refused';
    }
    if (
      steps.has(UI_RECEIPTS_STEP) ||
      (advisory && [...steps].every(step => step === UI_LANE_FAILED_STEP))
    ) {
      return 'infrastructure';
    }
    if (steps.size > 0 && ![...steps].every(step => INFRASTRUCTURE_STEP.test(step))) {
      return 'product';
    }
    return 'infrastructure';
  }
  if (capacity instanceof Set ? capacity.size > 0 : Boolean(capacity)) {
    return 'infrastructure';
  }
  if (cancelled.length > 0 || runCancelled) {
    return superseded ? 'superseded' : 'cancelled';
  }
  return advisory ? 'infrastructure' : 'passed';
}

export function docsOnly(filePath) {
  return (
    filePath === 'LICENSE' ||
    DOCS_ONLY_PREFIXES.some(prefix => filePath.startsWith(prefix)) ||
    (!filePath.includes('/') && filePath.endsWith('.md'))
  );
}

export function changeCohorts(changes) {
  if (changes.files === null || changes.files === undefined) {
    return new Set(['files-unknown']);
  }
  const cohorts = new Set();
  if (changes.xcode_pin || changes.files.includes(XCODE_PIN_FILE)) {
    cohorts.add('xcode-pin');
    cohorts.add('toolchain-deps');
  }
  if (changes.files.some(file => DEPENDENCY_FILES.has(file))) {
    cohorts.add('toolchain-deps');
  }
  if (changes.files.length > 0 && changes.files.every(docsOnly)) {
    cohorts.add('docs-only');
  }
  if (changes.files.some(file => file.startsWith('Sources/PortavozCore/'))) {
    cohorts.add('core-change');
  }
  if (changes.files.some(file => file.startsWith('Sources/portavoz-app/'))) {
    cohorts.add('app-change');
  }
  return cohorts;
}

export class RunAttempt {
  constructor(workflow, run, attempt, jobs, number = 1) {
    this.workflow = workflow;
    this.run = run;
    this.attempt = attempt;
    this.jobs = jobs;
    this.number = number;
  }

  get start() {
    return this.attempt.run_started_at || this.run.created_at || null;
  }
}

export class HeadAttempt {
  constructor(event, headSha, branch, number, runs = []) {
    this.event = event;
    this.head_sha = headSha;
    this.branch = branch;
    this.number = number;
    this.runs = runs;
  }

  freshJobs() {
    return this.runs.flatMap(run => run.jobs.filter(job => ranInAttempt(job, run.start)));
  }
}

export function attemptCohorts(head, changes, cache, fresh) {
  const ran = (...names) =>
    fresh.some(
      row => names.includes(baseName(row.name)) && row.duration_s !== null && row.duration_s !== undefined,
    );

  const cohorts = changeCohorts(changes);
  if (['exact', 'fallback', 'miss', 'rejected', 'cold-policy'].includes(cache)) {
    cohorts.add(`cache-${cache}`);
  }
  if (ran('interruption-controls', 'interruption')) {
    cohorts.add('interruption');
  }
  if (ran('build-ui-products', 'scoped-ui-tests', 'ui-tests')) {
    cohorts.add('ui-selected');
  }
  if (head.event === 'pull_request' && ![...cohorts].some(name => SLO_EXEMPT.has(name))) {
    cohorts.add('ordinary');
  }
  return [...cohorts].sort();
}

export function suiteSeconds(head) {
  for (const job of head.freshJobs()) {
    if (baseName(job.name) !== 'build-and-test') continue;
    for (const step of job.steps ?? []) {
      if (step.name.startsWith('Current-SDK build')) {
        return secondsBetween(step.started_at, step.completed_at);
      }
    }
  }
  return null;
}

export function attemptRow(
  head,
  {changes, build = null, scope = null, timeouts = {}, superseded = false, advisory = false, capacity = false},
) {
  const resolvedBuild = build ?? {};
  const rows = head.runs.flatMap(run =>
    run.jobs.map(job => jobRow(job, {workflow: run.workflow, carried: !ranInAttempt(job, run.start)})),
  );
  const fresh = rows.filter(row => !row.carried);
  const blocking = fresh.filter(row => BLOCKING[head.event].has(baseName(row.name)));
  const timed = blocking.filter(row => row.duration_s !== null && row.duration_s !== undefined);
  const longest = timed.reduce(
    (best, row) => (!best || row.duration_s > best.duration_s ? row : best),
    null,
  );
  const starts = head.runs.map(run => run.start).filter(Boolean);
  const start =
    starts.length > 0
      ? starts.reduce((best, value) => (parseTime(value).ms < parseTime(best).ms ? value : best))
      : null;
  const ends = timed.map(row => row.completed_at).filter(Boolean);
  const end =
    ends.length > 0
      ? ends.reduce((best, value) => (parseTime(value).ms > parseTime(best).ms ? value : best))
      : null;
  const suite = suiteSeconds(head);
  const compileS = resolvedBuild.compile_s ?? null;
  return {
    event: head.event,
    head_sha: head.head_sha,
    branch: head.branch,
    attempt: head.number,
    runs: head.runs.map(run => ({
      workflow: run.workflow,
      run_id: run.run.id,
      run_attempt: run.number,
      conclusion: run.attempt.conclusion ?? null,
    })),
    start,
    t_execution_s: longest ? longest.duration_s : null,
    t_total_s: secondsBetween(start, end),
    longest_job: longest ? longest.name : null,
    critical_path: criticalPath(blocking),
    outcome: classifyOutcome(blocking, {
      timeouts,
      superseded,
      advisory,
      capacity,
      runCancelled: head.runs.some(run => run.attempt.conclusion === 'cancelled'),
    }),
    cache: resolvedBuild.cache ?? null,
    compile_s: compileS,
    test_s: suite !== null && compileS !== null ? Math.max(0, suite - compileS) : null,
    swift_scope: resolvedBuild.swift_scope ?? null,
    ui_selection: scope,
    cohorts: attemptCohorts(head, changes, resolvedBuild.cache ?? null, fresh),
    jobs: rows,
  };
}

export function wasSuperseded(head, branchRuns) {
  if (head.event !== 'pull_request') {
    return false;
  }
  const starts = head.runs.map(run => parseTime(run.start)?.ms).filter(v => v !== undefined);
  let ends = head.runs
    .flatMap(run => run.jobs)
    .filter(job => job.completed_at)
    .map(job => parseTime(job.completed_at).ms);
  if (ends.length === 0) {
    ends = head.runs
      .filter(run => run.attempt.updated_at)
      .map(run => parseTime(run.attempt.updated_at).ms);
  }
  if (starts.length === 0 || ends.length === 0) {
    return false;
  }
  const start = Math.min(...starts);
  const end = Math.max(...ends);
  return branchRuns.some(created => {
    const ms = parseTime(created).ms;
    return ms > start && ms <= end;
  });
}

export function metricBlock(rows) {
  if (rows.length === 0) {
    return null;
  }
  return {
    attempts: rows.length,
    t_execution: distribution(rows.map(row => row.t_execution_s)),
    t_total: distribution(rows.map(row => row.t_total_s)),
  };
}

export function sloStatus(block) {
  if (!block || !block.t_execution || !block.t_total) {
    return {execution_met: null, total_met: null};
  }
  return {
    execution_met: block.t_execution.p95 <= SLO_EXECUTION_SECONDS,
    total_met: block.t_total.p95 <= SLO_TOTAL_SECONDS,
  };
}

function countMap(values) {
  const counts = new Map();
  for (const value of values) {
    counts.set(value, (counts.get(value) ?? 0) + 1);
  }
  return Object.fromEntries([...counts.entries()].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
}

export function eventSummary(event, scoped) {
  const included = scoped.filter(row => row.outcome !== 'superseded');
  const byCritical = new Map();
  const byJob = new Map();
  const byRunner = new Map();
  for (const row of included) {
    if (row.critical_path.length > 0) {
      const key = row.critical_path.map(baseName).join(' > ');
      if (!byCritical.has(key)) byCritical.set(key, []);
      byCritical.get(key).push(row);
    }
    for (const job of row.jobs) {
      if (job.carried) continue;
      if (job.duration_s !== null && job.duration_s !== undefined && BLOCKING[event].has(baseName(job.name))) {
        const key = baseName(job.name);
        if (!byJob.has(key)) byJob.set(key, []);
        byJob.get(key).push(job.duration_s);
      }
      if (job.queue_s !== null && job.queue_s !== undefined && job.runner) {
        if (!byRunner.has(job.runner)) byRunner.set(job.runner, []);
        byRunner.get(job.runner).push(job.queue_s);
      }
    }
  }
  const starts = included.filter(row => row.start).map(row => parseTime(row.start).ms);
  const ordinary = included.filter(row => row.cohorts.includes('ordinary'));
  const ordinaryHeads = new Set(ordinary.map(row => row.head_sha));
  const spanDays =
    starts.length > 0
      ? Number(((Math.max(...starts) - Math.min(...starts)) / (86400 * 1000)).toFixed(1))
      : 0;
  const overall = metricBlock(included);

  const cohorts = {};
  for (const name of COHORTS) {
    cohorts[name] = metricBlock(included.filter(row => row.cohorts.includes(name)));
  }
  const criticalPaths = {};
  for (const key of [...byCritical.keys()].sort()) {
    criticalPaths[key] = metricBlock(byCritical.get(key));
  }
  const jobs = {};
  for (const key of [...byJob.keys()].sort()) {
    jobs[key] = distribution(byJob.get(key));
  }
  const queue = {};
  for (const key of [...byRunner.keys()].sort()) {
    queue[key] = distribution(byRunner.get(key));
  }

  return {
    heads: new Set(scoped.map(row => row.head_sha)).size,
    attempts: scoped.length,
    span_days: spanDays,
    outcomes: countMap(scoped.map(row => row.outcome)),
    cache_states: countMap(included.map(row => row.cache || 'not-run')),
    overall,
    cohorts,
    critical_paths: criticalPaths,
    jobs,
    queue,
    ui_selectors: distribution(
      included
        .filter(row => row.cohorts.includes('ui-selected'))
        .map(row => row.ui_selection?.selectors ?? null),
    ),
    compile_s: distribution(included.map(row => row.compile_s)),
    test_s: distribution(included.map(row => row.test_s)),
    slo: sloStatus(event === 'pull_request' ? metricBlock(ordinary) : overall),
    acceptance: {
      ordinary_heads: ordinaryHeads.size,
      required_heads: ACCEPTANCE_HEADS,
      span_days: spanDays,
      required_days: ACCEPTANCE_DAYS,
      met: ordinaryHeads.size >= ACCEPTANCE_HEADS && spanDays >= ACCEPTANCE_DAYS,
    },
  };
}

export function summarize(rows) {
  const out = {};
  for (const event of EVENTS) {
    out[event] = eventSummary(event, rows.filter(row => row.event === event));
  }
  return out;
}

export function clock(seconds) {
  if (seconds === null || seconds === undefined) return '-';
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`;
}

function distributionCells(values) {
  if (!values) return '- | - | - | -';
  return ['p50', 'p90', 'p95', 'max'].map(key => clock(values[key])).join(' | ');
}

function metricTable(title, blocks) {
  const lines = [
    `### ${title}`,
    '',
    '| Group | N | Exec p50 | p90 | p95 | max | Total p50 | p90 | p95 | max |',
    '|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|',
  ];
  for (const [name, block] of Object.entries(blocks)) {
    if (block === null) {
      lines.push(`| ${name} | 0 | no evidence | | | | | | | |`);
    } else {
      lines.push(
        `| ${name} | ${block.attempts} | ${distributionCells(block.t_execution)} | ` +
          `${distributionCells(block.t_total)} |`,
      );
    }
  }
  return [...lines, ''];
}

function distributionTable(title, label, values) {
  const lines = [
    `### ${title}`,
    '',
    `| ${label} | N | p50 | p90 | p95 | max |`,
    '|---|--:|--:|--:|--:|--:|',
  ];
  for (const [name, entry] of Object.entries(values)) {
    lines.push(`| ${name} | ${entry ? entry.n : 0} | ${distributionCells(entry)} |`);
  }
  return [...lines, ''];
}

function metLabel(value) {
  if (value === null || value === undefined) return 'no evidence';
  return value ? 'met' : 'missed';
}

function eventSection(event, data) {
  if (!data.attempts) {
    return ['no evidence', ''];
  }
  const lines = [
    `${data.heads} heads, ${data.attempts} attempts over ${data.span_days} days.`,
    `SLO on ${event === 'pull_request' ? 'ordinary heads' : 'all heads'}: execution p95 ` +
      `${metLabel(data.slo.execution_met)} (limit ${clock(SLO_EXECUTION_SECONDS)}), total p95 ` +
      `${metLabel(data.slo.total_met)} (limit ${clock(SLO_TOTAL_SECONDS)}).`,
  ];
  if (event === 'pull_request') {
    const acceptance = data.acceptance;
    lines.push(
      `Acceptance window: ${acceptance.ordinary_heads} of ${ACCEPTANCE_HEADS} ordinary heads, ` +
        `${acceptance.span_days} of ${ACCEPTANCE_DAYS} days: ${acceptance.met ? 'met' : 'not met'}.`,
    );
  }
  lines.push('', '### Outcomes', '');
  for (const [name, count] of Object.entries(data.outcomes)) {
    lines.push(`- ${name}: ${count}`);
  }
  lines.push('', '### Cache states', '');
  for (const [name, count] of Object.entries(data.cache_states)) {
    lines.push(`- ${name}: ${count}`);
  }
  lines.push('');
  lines.push(...metricTable('Cohorts', {all: data.overall, ...data.cohorts}));
  lines.push(...metricTable('Critical paths', data.critical_paths));
  lines.push(...distributionTable('Blocking jobs', 'Job', data.jobs));
  lines.push(...distributionTable('Queue by runner', 'Runner', data.queue));
  lines.push(
    ...distributionTable('build-and-test phases', 'Phase', {
      compile: data.compile_s,
      test: data.test_s,
    }),
  );
  const selectors = data.ui_selectors;
  lines.push(
    selectors
      ? `UI candidates per selected attempt: p50 ${selectors.p50}, p90 ${selectors.p90}, max ${selectors.max} (N ${selectors.n}).`
      : 'UI candidates: no evidence.',
    '',
  );
  return lines;
}

export function renderMarkdown(report) {
  const window = report.window;
  const lines = [
    '# CI time report',
    '',
    `Repository \`${window.repository}\`; last ${window.heads} heads per event` +
      `${window.until ? `; until ${window.until}` : ''}.`,
    'Execution is the longest blocking job of an attempt; total runs from attempt start to the last blocking ' +
      'job. Cohorts overlap. Superseded attempts are counted but not measured.',
    '',
  ];
  for (const event of EVENTS) {
    lines.push(`## ${event}`, '', ...eventSection(event, report.summary[event]));
  }
  return lines.join('\n');
}

function defaultRunGh(apiPath) {
  return new Promise((done, reject) => {
    execFile(
      'gh',
      ['api', '--allow-escape-sequences', apiPath],
      {encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 180_000},
      (error, stdout, stderr) => {
        if (!error) {
          done({status: 0, stdout, stderr});
          return;
        }
        if (typeof error.code === 'number') {
          done({status: error.code, stdout: stdout ?? '', stderr: stderr ?? error.message});
          return;
        }
        reject(error);
      },
    );
  });
}

const defaultSleep = seconds =>
  new Promise(done => setTimeout(done, Math.max(0, Math.round(seconds * 1000))));

export class GitHub {
  constructor(
    repository,
    cacheDir,
    {runGh = defaultRunGh, sleep = defaultSleep, cacheVersion = () => CACHE_VERSION, rename} = {},
  ) {
    this.repository = repository;
    this.cacheDir = cacheDir;
    this._runGh = runGh;
    this._sleep = sleep;
    this._cacheVersion = cacheVersion;
    this._rename = rename;
  }

  async _run(apiPath) {
    let lastStderr = '';
    for (const delay of [2, 4, 8, 0]) {
      const result = await this._runGh(apiPath);
      if (result.status === 0) {
        return result.stdout;
      }
      lastStderr = String(result.stderr ?? '').trim();
      if ([404, 410, 422].some(code => lastStderr.includes(`HTTP ${code}`))) {
        throw new NotFound(`gh api ${apiPath}: ${lastStderr}`);
      }
      if (delay > 0) {
        await this._sleep(delay);
      }
    }
    throw new ReportError(`gh api ${apiPath}: ${lastStderr}`);
  }

  async get(apiPath) {
    return JSON.parse(await this._run(`repos/${this.repository}/${apiPath}`));
  }

  async cached(name, produce) {
    if (!this.cacheDir) {
      return await produce();
    }
    const version = typeof this._cacheVersion === 'function' ? this._cacheVersion() : this._cacheVersion;
    const digest = createHash('sha256').update(`${version}-${name}`).digest('hex');
    const filePath = join(this.cacheDir, `${digest}.json`);
    if (existsSync(filePath)) {
      return JSON.parse(readFileSync(filePath, 'utf8'));
    }
    const value = await produce();
    writeReceipt(filePath, value, this._rename ? {rename: this._rename} : undefined);
    return value;
  }

  async log(jobId) {
    try {
      return await this._run(`repos/${this.repository}/actions/jobs/${jobId}/logs`);
    } catch (error) {
      if (error instanceof NotFound) return null;
      throw error;
    }
  }

  async annotations(jobId) {
    const entry = await this.cached(`annotations-${jobId}`, async () => {
      try {
        const items = await this.get(`check-runs/${jobId}/annotations`);
        return {messages: items.map(item => item.message || '')};
      } catch (error) {
        if (error instanceof NotFound) return {messages: []};
        throw error;
      }
    });
    return entry.messages;
  }

  async workflowRuns(workflow, event, page) {
    return (await this.get(`actions/workflows/${workflow}/runs?event=${event}&per_page=100&page=${page}`))
      .workflow_runs;
  }

  async headRuns(sha) {
    return (await this.get(`actions/runs?head_sha=${sha}&per_page=100`)).workflow_runs;
  }

  async attempt(run, number) {
    return this.cached(`attempt-${run.id}-${number}`, () => this._attempt(run, number));
  }

  async _attempt(run, number) {
    const attempt =
      number === run.run_attempt
        ? run
        : await this.get(`actions/runs/${run.id}/attempts/${number}`);
    const jobs = (
      await this.get(`actions/runs/${run.id}/attempts/${number}/jobs?per_page=100`)
    ).jobs;
    return {
      attempt: {
        run_started_at: attempt.run_started_at ?? null,
        updated_at: attempt.updated_at ?? null,
        conclusion: attempt.conclusion ?? null,
      },
      jobs,
    };
  }

  async changes(event, sha, branch) {
    return this.cached(`changes-${event}-${sha}`, () => this._changes(event, sha, branch));
  }

  async _changes(event, sha, branch) {
    const candidates =
      event === 'push'
        ? [`commits/${sha}`]
        : [...new Set(await this._pullBases(sha, branch))].map(base => `compare/${base}...${sha}`);
    for (const apiPath of candidates) {
      let response;
      try {
        response = await this.get(apiPath);
      } catch (error) {
        if (error instanceof NotFound) continue;
        throw error;
      }
      const files = response.files ?? [];
      const workflowPatches = files
        .filter(entry => entry.filename.startsWith('.github/workflows/'))
        .map(entry => entry.patch || '')
        .join('');
      return {
        files: files.map(entry => entry.filename),
        xcode_pin: XCODE_PIN.test(workflowPatches),
      };
    }
    return {files: null, xcode_pin: false};
  }

  async _pullBases(sha, branch) {
    let pulls;
    try {
      pulls = await this.get(`commits/${sha}/pulls`);
    } catch (error) {
      if (error instanceof NotFound) pulls = [];
      else throw error;
    }
    return [...pulls.filter(pull => pull.head.ref === branch).map(pull => pull.base.ref), 'main'];
  }
}

export function pastTime(value, nowMs = Date.now()) {
  let moment;
  try {
    moment = parseTime(value);
  } catch {
    throw new ArgumentError(`not an ISO time: ${value}`);
  }
  if (moment === null || !moment.hasTimezone) {
    throw new ArgumentError(`needs a timezone: ${value}`);
  }
  if (moment.ms > nowMs) {
    throw new ArgumentError(`must be in the past: ${value}`);
  }
  return value;
}

export function within(moment, until) {
  return until === null || until === undefined || moment === null || moment === undefined
    ? true
    : parseTime(moment).ms <= parseTime(until).ms;
}

export async function latestHeads(client, event, count, until) {
  const heads = new Map();
  const branchRuns = {};
  for (let page = 1; page <= 20; page += 1) {
    const runs = await client.workflowRuns('ci.yml', event, page);
    for (const run of runs) {
      if (!branchRuns[run.head_branch]) branchRuns[run.head_branch] = [];
      branchRuns[run.head_branch].push(run.created_at);
      if (
        run.status === 'completed' &&
        within(run.created_at, until) &&
        !heads.has(run.head_sha) &&
        heads.size < count
      ) {
        heads.set(run.head_sha, run);
      }
    }
    if (heads.size >= count || runs.length < 100) {
      break;
    }
  }
  return [[...heads.values()], branchRuns];
}

export async function groupAttempts(client, event, head, runs, wanted, until) {
  const attempts = new Map();
  const ordinals = new Map();
  const ordered = [...runs].sort((a, b) => parseTime(a.created_at).ms - parseTime(b.created_at).ms);
  for (const run of ordered) {
    const workflow = wanted[run.path];
    for (let number = 1; number <= run.run_attempt; number += 1) {
      const data = await client.attempt(run, number);
      if (!within(data.attempt.run_started_at, until)) {
        continue;
      }
      const ordinal = (ordinals.get(workflow) ?? 0) + 1;
      ordinals.set(workflow, ordinal);
      if (!attempts.has(ordinal)) {
        attempts.set(ordinal, new HeadAttempt(event, head.head_sha, head.head_branch, ordinal));
      }
      attempts.get(ordinal).runs.push(new RunAttempt(workflow, run, data.attempt, data.jobs, number));
    }
  }
  return [...attempts.keys()].sort((a, b) => a - b).map(key => attempts.get(key));
}

async function lackedCapacity(client, attempt, event) {
  const starved = new Set();
  for (const job of attempt.freshJobs()) {
    if (job.conclusion === 'cancelled' && BLOCKING[event].has(baseName(job.name))) {
      const messages = await client.annotations(job.id);
      if (messages.some(message => message.includes(CAPACITY_ANNOTATION))) {
        starved.add(baseName(job.name));
      }
    }
  }
  return starved;
}

async function digestJob(client, attempt, jobName, digest, missing) {
  const job = attempt.freshJobs().find(item => item.name === jobName && item.runner_name);
  if (!job) {
    return null;
  }
  return client.cached(`${jobName}-${job.id}`, async () => {
    const log = await client.log(job.id);
    return log === null ? missing : digest(log);
  });
}

export async function headRows(client, event, head, branchRuns, timeouts, until) {
  const sha = head.head_sha;
  const branch = head.head_branch;
  const wanted = Object.fromEntries(WORKFLOWS.map(name => [`.github/workflows/${name}`, name]));
  const runs = (await client.headRuns(sha)).filter(
    run => run.event === event && Object.prototype.hasOwnProperty.call(wanted, run.path) && within(run.created_at, until),
  );
  if (runs.some(run => run.status !== 'completed')) {
    return [];
  }
  const changes = await client.changes(event, sha, branch);
  const rows = [];
  for (const attempt of await groupAttempts(client, event, head, runs, wanted, until)) {
    const gate =
      (await digestJob(client, attempt, 'gate', gateLogDigest, MISSING_GATE_LOG)) ||
      (await digestJob(client, attempt, 'ui-test-gate', gateLogDigest, MISSING_GATE_LOG));
    rows.push(
      attemptRow(attempt, {
        changes,
        timeouts,
        build: await digestJob(client, attempt, 'build-and-test', buildLogDigest, MISSING_BUILD_LOG),
        scope: await digestJob(client, attempt, 'scope', scopeLogDigest, MISSING_SCOPE_LOG),
        superseded: wasSuperseded(attempt, branchRuns[branch] ?? []),
        advisory: Boolean(gate && gate.advisory),
        capacity: await lackedCapacity(client, attempt, event),
      }),
    );
  }
  return rows;
}

async function mapPool(items, concurrency, fn) {
  const results = new Array(items.length);
  let next = 0;
  let failed = false;
  async function worker() {
    while (!failed && next < items.length) {
      const index = next;
      next += 1;
      try {
        results[index] = await fn(items[index]);
      } catch (error) {
        failed = true;
        throw error;
      }
    }
  }
  await Promise.all(Array.from({length: Math.min(concurrency, items.length)}, () => worker()));
  return results;
}

export async function collect(client, count, until) {
  const rows = [];
  for (const event of EVENTS) {
    const timeouts = {...RETIRED_TIMEOUTS, ...declaredTimeouts(WORKFLOW_FILES, event)};
    const [heads, branchRuns] = await latestHeads(client, event, count, until);
    const results = await mapPool(heads, WORKERS, head =>
      headRows(client, event, head, branchRuns, timeouts, until),
    );
    for (const chunk of results) {
      rows.push(...chunk);
    }
  }
  return rows;
}

export function buildReport(rows, {repository, heads, until}) {
  return {
    window: {repository, heads, until},
    summary: summarize(rows),
    attempts: [...rows],
  };
}

function parseArgs(argv) {
  const options = {
    repository: REPOSITORY,
    heads: 50,
    until: null,
    cacheDir: join(ROOT, 'dist/ci-time-report-cache'),
    jsonPath: null,
    summaryJson: null,
  };
  const take = (flag, index) => {
    if (index + 1 >= argv.length || argv[index + 1].startsWith('--')) throw new ArgumentError(`missing value for ${flag}`);
    return argv[index + 1];
  };
  for (let i = 0; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--repository') {
      options.repository = take(token, i);
      i += 1;
    } else if (token.startsWith('--repository=')) {
      options.repository = token.slice('--repository='.length);
    } else if (token === '--heads') {
      const raw = take(token, i);
      i += 1;
      if (!/^\d+$/.test(raw)) throw new ArgumentError(`invalid --heads: ${raw}`);
      options.heads = Number.parseInt(raw, 10);
    } else if (token.startsWith('--heads=')) {
      const raw = token.slice('--heads='.length);
      if (!/^\d+$/.test(raw)) throw new ArgumentError(`invalid --heads: ${raw}`);
      options.heads = Number.parseInt(raw, 10);
    } else if (token === '--until') {
      options.until = pastTime(take(token, i));
      i += 1;
    } else if (token.startsWith('--until=')) {
      options.until = pastTime(token.slice('--until='.length));
    } else if (token === '--cache-dir') {
      options.cacheDir = take(token, i);
      i += 1;
    } else if (token.startsWith('--cache-dir=')) {
      options.cacheDir = token.slice('--cache-dir='.length);
    } else if (token === '--json') {
      options.jsonPath = take(token, i);
      i += 1;
    } else if (token.startsWith('--json=')) {
      options.jsonPath = token.slice('--json='.length);
    } else if (token === '--summary-json') {
      options.summaryJson = take(token, i);
      i += 1;
    } else if (token.startsWith('--summary-json=')) {
      options.summaryJson = token.slice('--summary-json='.length);
    } else {
      throw new ArgumentError(`unexpected argument: ${token}`);
    }
  }
  return options;
}

export async function main(argv = process.argv.slice(2)) {
  let options;
  try {
    options = parseArgs(argv);
  } catch (error) {
    process.stderr.write(`ci_time_history: ${error instanceof Error ? error.message : String(error)}\n`);
    return 2;
  }
  let rows;
  try {
    const client = new GitHub(options.repository, options.cacheDir);
    rows = await collect(client, options.heads, options.until);
    if (rows.length === 0) {
      throw new ReportError('no finished head in the window, so there is nothing to report');
    }
  } catch (error) {
    process.stderr.write(`ci_time_history: ${error instanceof Error ? error.message : String(error)}\n`);
    return 1;
  }
  const report = buildReport(rows, {
    repository: options.repository,
    heads: options.heads,
    until: options.until,
  });
  if (options.jsonPath) {
    writeFileSync(options.jsonPath, `${JSON.stringify(report, null, 2)}\n`, 'utf8');
  }
  if (options.summaryJson) {
    const compact = {window: report.window, summary: report.summary};
    writeFileSync(options.summaryJson, `${JSON.stringify(compact, null, 2)}\n`, 'utf8');
  }
  process.stdout.write(`${renderMarkdown(report)}\n`);
  return 0;
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  // process.exit would drop whatever a pipe has not taken yet.
  process.exitCode = await main();
}
