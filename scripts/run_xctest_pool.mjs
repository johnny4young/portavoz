#!/usr/bin/env node
// Run every listed XCTest class in a bounded pool of xctest processes.
// Classes share a process in batches balanced by duration, which avoids one launch
// per class. Each class still accounts for itself: its suite must finish with
// exactly its listed cases. A crash or hang fails the class that was running, and
// the classes it never reached continue in a new process.

import {spawn} from 'node:child_process';
import {createHash} from 'node:crypto';
import {readdirSync, readFileSync, statSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const SUITE = /Test Suite '([^']+)' (started|passed|failed) at /;
export const EXECUTED = /Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures? \((\d+) unexpected\)(?: in [\d.]+ \(([\d.]+)\) seconds)?/;
const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
export const DURATIONS = join(SCRIPT_DIR, 'xctest_class_seconds.json');
export const NIGHTLY_ONLY = join(SCRIPT_DIR, 'xctest_nightly_only.txt');
export const TARGET_BATCH_SECONDS = 15.0;
// Classes under the table's one-second floor average this per case on the hosted runner.
export const ESTIMATED_CASE_SECONDS = 0.02;
export const CLASS_TIMEOUT_SECONDS = 300.0;
export const TERMINATION_GRACE_SECONDS = 5.0;

export function xctestCases(listing, deferred = new Set()) {
  // Swift Testing identifiers end in an argument list; XCTest methods never do.
  const cases = [];
  for (const raw of listing.split(/\r?\n/)) {
    const name = raw.trim();
    if (!name || name.includes('(')) continue;
    const dot = name.indexOf('.');
    const withoutModule = dot === -1 ? name : name.slice(dot + 1);
    if (!deferred.has(withoutModule)) {
      cases.push(name);
    }
  }
  return cases;
}

export function classCounts(cases) {
  const counts = {};
  for (const entry of cases) {
    const slash = entry.indexOf('/');
    const className = slash === -1 ? entry : entry.slice(0, slash);
    counts[className] = (counts[className] ?? 0) + 1;
  }
  return counts;
}

export function selectors(listed, kept) {
  const whole = classCounts(listed);
  const running = classCounts(kept);
  const out = {};
  for (const [name, count] of Object.entries(running)) {
    out[name] = count === whole[name]
      ? name
      : kept.filter(entry => entry.startsWith(`${name}/`)).join(',');
  }
  return out;
}

export function nightlyOnly(filePath) {
  const result = new Set();
  for (const raw of readFileSync(filePath, 'utf8').split(/\r?\n/)) {
    const line = raw.trim();
    if (line && !line.startsWith('#')) {
      result.add(line);
    }
  }
  return result;
}

function isDirectory(filePath) {
  try {
    return statSync(filePath).isDirectory();
  } catch {
    return false;
  }
}

function isFile(filePath) {
  try {
    return statSync(filePath).isFile();
  } catch {
    return false;
  }
}

export function bundleFor(name, products) {
  // SwiftBuild gives each test target its own bundle; the native build system joins them in one.
  const dot = name.indexOf('.');
  const moduleName = dot === -1 ? name : name.slice(0, dot);
  const own = join(products, `${moduleName}.xctest`);
  if (isDirectory(own)) {
    return own;
  }
  let entries;
  try {
    entries = readdirSync(products);
  } catch {
    return null;
  }
  const joined = entries
    .filter(entry => entry.endsWith('PackageTests.xctest'))
    .sort()
    .map(entry => join(products, entry));
  return joined.length === 1 ? joined[0] : null;
}

export function bare(name) {
  // xctest names a class's suite without its module.
  const dot = name.lastIndexOf('.');
  return dot === -1 ? name : name.slice(dot + 1);
}

export function estimatedSeconds(classes, whole, recorded) {
  // A recorded duration covers the whole class, so it says nothing once cases are deferred.
  const out = {};
  for (const [name, cases] of Object.entries(classes)) {
    const shortName = bare(name);
    out[name] = Object.hasOwn(recorded, shortName) && cases === whole[name]
      ? recorded[shortName]
      : cases * ESTIMATED_CASE_SECONDS;
  }
  return out;
}

function seededRandom(seed) {
  let state = createHash('sha256').update(String(seed)).digest().readUInt32BE(0) || 1;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export function partition(seconds, {target = TARGET_BATCH_SECONDS, seed = null} = {}) {
  const order = Object.keys(seconds).sort((a, b) => {
    if (seconds[b] !== seconds[a]) return seconds[b] - seconds[a];
    return a < b ? -1 : a > b ? 1 : 0;
  });
  if (seed !== null) {
    const nextRand = seededRandom(seed);
    for (let i = order.length - 1; i > 0; i -= 1) {
      const j = Math.floor(nextRand() * (i + 1));
      [order[i], order[j]] = [order[j], order[i]];
    }
  }
  const batches = [];
  const loads = [];
  for (const name of order) {
    let index = loads.findIndex(load => load + seconds[name] <= target);
    if (index === -1) {
      batches.push([]);
      loads.push(0.0);
      index = batches.length - 1;
    }
    batches[index].push(name);
    loads[index] += seconds[name];
  }
  return batches
    .map((batch, i) => ({batch, load: loads[i]}))
    .sort((a, b) => b.load - a.load)
    .map(entry => entry.batch);
}

export class SuiteTracker {
  constructor(names) {
    this.bySuite = new Map(names.map(name => [bare(name), name]));
    this.finished = new Map();
    this.started = new Set();
    this.lastFinished = null;
    this.lastBoundary = performance.now();
    this.awaitingSummary = null;
  }

  feed(line) {
    const suite = SUITE.exec(line);
    if (suite) {
      this.awaitingSummary = null;
      const name = this.bySuite.get(suite[1]);
      if (name === undefined) return;
      this.lastBoundary = performance.now();
      if (suite[2] === 'started') {
        this.started.add(name);
        return;
      }
      this.finished.set(name, {passed: suite[2] === 'passed', counts: null});
      this.lastFinished = name;
      this.awaitingSummary = name;
      return;
    }
    const counts = EXECUTED.exec(line);
    if (counts && this.awaitingSummary) {
      const name = this.awaitingSummary;
      const prev = this.finished.get(name);
      const failures = Number(counts[3]) + Number(counts[4]);
      this.finished.set(name, {
        passed: prev.passed,
        counts: [Number(counts[1]), Number(counts[2] || 0), failures],
      });
      this.awaitingSummary = null;
    }
  }

  timedOut(limitSeconds) {
    return (performance.now() - this.lastBoundary) / 1000 > limitSeconds;
  }
}

export function runProcess(bundle, names, selected, timeoutSeconds, {env = process.env} = {}) {
  return new Promise((resolveRun, rejectRun) => {
    const tracker = new SuiteTracker(names);
    const transcript = [];
    let partial = '';
    const child = spawn(
      'xcrun',
      ['xctest', '-XCTest', names.map(name => selected[name]).join(','), bundle],
      {env, stdio: ['ignore', 'pipe', 'pipe']},
    );

    const onChunk = chunk => {
      const text = chunk.toString('utf8');
      transcript.push(text);
      partial += text;
      const lines = partial.split('\n');
      partial = lines.pop();
      for (const line of lines) {
        tracker.feed(line);
      }
    };
    child.stdout.on('data', onChunk);
    child.stderr.on('data', onChunk);

    let hung = false;
    let settled = false;
    let killTimer = null;
    let pipeDrainTimer = null;

    const finish = status => {
      if (settled) return;
      settled = true;
      clearInterval(watchdog);
      if (killTimer) clearTimeout(killTimer);
      if (pipeDrainTimer) clearTimeout(pipeDrainTimer);
      if (partial) {
        tracker.feed(partial);
        partial = '';
      }
      resolveRun({tracker, status, hung, transcript: transcript.join('')});
    };

    const watchdog = setInterval(() => {
      if (!hung && tracker.timedOut(timeoutSeconds)) {
        hung = true;
        try { child.kill('SIGTERM'); } catch {}
        killTimer = setTimeout(() => {
          try { child.kill('SIGKILL'); } catch {}
        }, TERMINATION_GRACE_SECONDS * 1000);
        killTimer.unref();
      }
    }, 200);
    watchdog.unref();

    child.on('error', error => {
      clearInterval(watchdog);
      if (killTimer) clearTimeout(killTimer);
      if (!settled) {
        settled = true;
        rejectRun(error);
      }
    });

    child.on('exit', (code, signal) => {
      const status = code ?? (signal ? 128 : 0);
      // A helper a test left running can hold the pipe open; never wait on it for long.
      pipeDrainTimer = setTimeout(() => finish(status), TERMINATION_GRACE_SECONDS * 1000);
      pipeDrainTimer.unref();
    });

    child.on('close', (code, signal) => {
      const status = code ?? (signal ? 128 : 0);
      finish(status);
    });
  });
}

export async function runBatch(bundle, names, listed, selected, timeoutSeconds, options = {}) {
  const results = {};
  const transcripts = [];
  let pending = [...names];
  while (pending.length > 0) {
    const {tracker, status, hung, transcript} = await runProcess(bundle, pending, selected, timeoutSeconds, options);
    transcripts.push(transcript);
    const cause = hung ? `no summary after ${Math.round(timeoutSeconds)} s` : `no summary, exit ${status}`;
    if (tracker.started.size === 0) {
      for (const name of pending) {
        results[name] = {executed: 0, skipped: 0, failure: `never started, ${cause}`};
      }
      break;
    }
    let attributed = false;
    for (const name of pending) {
      if (!tracker.started.has(name)) continue;
      const entry = tracker.finished.get(name) ?? {passed: false, counts: null};
      if (entry.counts === null) {
        results[name] = {executed: 0, skipped: 0, failure: cause};
        attributed = true;
        continue;
      }
      const [executed, skipped, failures] = entry.counts;
      const result = {executed, skipped, failure: null};
      results[name] = result;
      if (failures > 0 || !entry.passed) {
        result.failure = `${failures} failures`;
        attributed = true;
      } else if (executed !== listed[name]) {
        result.failure = `executed ${executed} of ${listed[name]} listed cases`;
        attributed = true;
      }
    }
    // A process that failed after its suites finished still fails; the last class ran closest to it.
    if (status !== 0 && !attributed && tracker.lastFinished && results[tracker.lastFinished]) {
      results[tracker.lastFinished].failure = `process exited ${status} after this suite`;
    }
    pending = pending.filter(name => !tracker.started.has(name));
  }
  return {results, output: transcripts.join('')};
}

export function planBatches(seconds, products, seed = null, {stderr = process.stderr} = {}) {
  const byBundle = new Map();
  for (const [name, estimate] of Object.entries(seconds)) {
    const bundle = bundleFor(name, products);
    if (bundle === null) {
      stderr.write(`No XCTest bundle for ${name} in ${products}\n`);
      return null;
    }
    const group = byBundle.get(bundle) ?? {};
    group[name] = estimate;
    byBundle.set(bundle, group);
  }
  const batches = [];
  for (const [bundle, group] of byBundle.entries()) {
    for (const batch of partition(group, {seed})) {
      batches.push([bundle, batch]);
    }
  }
  return batches.sort((a, b) => {
    const sumA = a[1].reduce((acc, name) => acc + seconds[name], 0);
    const sumB = b[1].reduce((acc, name) => acc + seconds[name], 0);
    return sumB - sumA;
  });
}

export function recordedSeconds(log) {
  const seconds = {};
  let suite = null;
  for (const line of log.split(/\r?\n/)) {
    const match = SUITE.exec(line);
    if (match) {
      suite = match[2] !== 'started' ? match[1] : null;
      continue;
    }
    const counts = EXECUTED.exec(line);
    if (counts && suite && counts[5]) {
      const value = Number(counts[5]);
      if (!suite.endsWith('.xctest') && suite !== 'Selected tests' && value >= 1) {
        seconds[suite] = Math.round(value * 10) / 10;
      }
      suite = null;
    }
  }
  return Object.fromEntries(Object.keys(seconds).sort().map(key => [key, seconds[key]]));
}

function parseArgs(argv) {
  const args = {
    products: null,
    listing: null,
    workers: null,
    durations: DURATIONS,
    nightlyOnly: NIGHTLY_ONLY,
    includeNightlyOnly: false,
    classTimeout: CLASS_TIMEOUT_SECONDS,
    batchSeed: null,
    recordFrom: null,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const flag = argv[i];
    if (flag === '--include-nightly-only') {
      args.includeNightlyOnly = true;
      continue;
    }
    const value = argv[i + 1];
    if (value === undefined) throw new Error(`Missing value for ${flag}`);
    i += 1;
    if (flag === '--products') args.products = value;
    else if (flag === '--listing') args.listing = value;
    else if (flag === '--workers') args.workers = Number.parseInt(value, 10);
    else if (flag === '--durations') args.durations = value;
    else if (flag === '--nightly-only') args.nightlyOnly = value;
    else if (flag === '--class-timeout') args.classTimeout = Number.parseFloat(value);
    else if (flag === '--batch-seed') args.batchSeed = value;
    else if (flag === '--record-from') args.recordFrom = value;
    else throw new Error(`Unknown flag: ${flag}`);
  }
  return args;
}

export async function main(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr, env = process.env} = {}) {
  const args = parseArgs(argv);
  if (args.recordFrom) {
    const log = readFileSync(args.recordFrom, 'utf8');
    stdout.write(`${JSON.stringify(recordedSeconds(log), null, 2)}\n`);
    return 0;
  }
  if (!args.products || !args.listing || !Number.isInteger(args.workers) || args.workers < 1) {
    stderr.write('--products, --listing and --workers are required\n');
    return 2;
  }
  const listing = readFileSync(args.listing, 'utf8');
  const deferred = args.includeNightlyOnly ? new Set() : nightlyOnly(args.nightlyOnly);
  const listed = xctestCases(listing);
  const kept = xctestCases(listing, deferred);
  const classes = classCounts(kept);
  const classNames = Object.keys(classes);
  if (classNames.length === 0) {
    stderr.write('No XCTest classes were listed.\n');
    return 2;
  }
  const bareCounts = new Map();
  for (const name of classNames) {
    const shortName = bare(name);
    bareCounts.set(shortName, (bareCounts.get(shortName) ?? 0) + 1);
  }
  const ambiguous = [...bareCounts.entries()].filter(([, count]) => count > 1).map(([name]) => name).sort();
  if (ambiguous.length > 0) {
    stderr.write(`XCTest suites cannot be told apart across modules: ${JSON.stringify(ambiguous)}\n`);
    return 2;
  }
  const recorded = isFile(args.durations) ? JSON.parse(readFileSync(args.durations, 'utf8')) : {};
  const seconds = estimatedSeconds(classes, classCounts(listed), recorded);
  const batches = planBatches(seconds, args.products, args.batchSeed, {stderr});
  if (batches === null) {
    return 2;
  }
  const selected = selectors(listed, kept);
  const expected = Object.values(classes).reduce((acc, n) => acc + n, 0);
  const results = {};

  let nextIndex = 0;
  async function worker() {
    while (true) {
      const idx = nextIndex++;
      if (idx >= batches.length) return;
      const [bundle, batch] = batches[idx];
      const {results: finished, output} = await runBatch(bundle, batch, classes, selected, args.classTimeout, {env});
      if (output) {
        stdout.write(output.endsWith('\n') ? output : `${output}\n`);
      }
      Object.assign(results, finished);
    }
  }
  const concurrency = Math.min(args.workers, batches.length);
  await Promise.all(Array.from({length: concurrency}, () => worker()));

  const executed = Object.values(results).reduce((acc, r) => acc + r.executed, 0);
  const skipped = Object.values(results).reduce((acc, r) => acc + r.skipped, 0);
  const failed = Object.entries(results).filter(([, r]) => r.failure).map(([name]) => name).sort();
  const seed = args.batchSeed !== null ? `, seed ${args.batchSeed}` : '';
  stdout.write(`XCTest batches: ${batches.length}${seed}; deferred to the nightly run: ${listed.length - kept.length} cases\n`);
  stdout.write(`XCTest classes: ${classNames.length}; cases: ${executed} of ${expected} listed (${skipped} skipped); failed classes: ${failed.length}\n`);
  for (const name of failed) {
    stdout.write(`FAILED XCTest class: ${name} (${results[name].failure})\n`);
  }
  if (executed !== expected) {
    stderr.write(`XCTest executed ${executed} cases but ${expected} were listed.\n`);
    return 1;
  }
  return failed.length > 0 ? 1 : 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = await main();
}
