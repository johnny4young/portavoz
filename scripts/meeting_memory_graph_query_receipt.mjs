#!/usr/bin/env node
// Assemble strict, content-free graph-query product timing receipts.

import {randomUUID} from 'node:crypto';
import {
  closeSync,
  constants,
  existsSync,
  fchmodSync,
  fsyncSync,
  linkSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import {basename, dirname, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export const JOBS = [
  'commitmentBlockers',
  'topicFirstDiscussion',
  'personCommitments',
  'decisionConflicts',
  'changeSince',
  'decisionHistory',
];
export const FRAGMENT_KEYS = new Set([
  'schemaVersion',
  'run',
  'fixtureGeneration',
  'iterationsPerJob',
  'host',
  'jobs',
]);
export const HOST_KEYS = new Set([
  'architecture',
  'hardwareModel',
  'operatingSystem',
  'operatingSystemBuild',
  'physicalMemoryBytes',
  'powerSource',
  'thermalState',
  'lowPowerModeEnabled',
]);
export const JOB_KEYS = new Set(['job', 'outcome', 'sampleCount', 'wall', 'cpu']);
export const SUMMARY_KEYS = new Set(['p50Milliseconds', 'p95Milliseconds', 'maximumMilliseconds']);
export const COMMIT_PATTERN = /^[0-9a-f]{40}$/;
export const VERSION_PATTERN = /^[0-9]+(?:\.[0-9]+){1,3}$/;
export const BUILD_PATTERN = /^[0-9]{1,18}$/;

export class GraphQueryReceiptError extends Error {
  constructor(message) {
    super(message);
    this.name = 'GraphQueryReceiptError';
  }
}

function exactObject(value, keys, label) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new GraphQueryReceiptError(`${label} does not match its schema`);
  }
  const actual = Object.keys(value);
  if (actual.length !== keys.size || actual.some(key => !keys.has(key))) {
    throw new GraphQueryReceiptError(`${label} does not match its schema`);
  }
  return value;
}

function integer(value, label, minimum, maximum) {
  if (typeof value !== 'number' || !Number.isInteger(value)) {
    throw new GraphQueryReceiptError(`${label} must be an integer`);
  }
  if (value < minimum || value > maximum) {
    throw new GraphQueryReceiptError(`${label} is outside its bounds`);
  }
  return value;
}

function text(value, label) {
  if (typeof value !== 'string' || !value.trim()) {
    throw new GraphQueryReceiptError(`${label} must be non-empty text`);
  }
  return value;
}

function durationSummary(value, label) {
  const raw = exactObject(value, SUMMARY_KEYS, label);
  const numbers = {};
  for (const key of SUMMARY_KEYS) {
    const number = raw[key];
    if (typeof number !== 'number') {
      throw new GraphQueryReceiptError(`${label}.${key} must be numeric`);
    }
    if (!Number.isFinite(number) || number < 0) {
      throw new GraphQueryReceiptError(`${label}.${key} must be finite and non-negative`);
    }
    numbers[key] = number;
  }
  if (!(numbers.p50Milliseconds <= numbers.p95Milliseconds
      && numbers.p95Milliseconds <= numbers.maximumMilliseconds)) {
    throw new GraphQueryReceiptError(`${label} percentiles are not monotonic`);
  }
  return numbers;
}

export function readFragment(path) {
  let source;
  try {
    source = readFileSync(path, 'utf8');
  } catch (error) {
    throw new GraphQueryReceiptError(`cannot read fragment: ${path}`, {cause: error});
  }
  let raw;
  try {
    raw = parseStrictJson(source);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new GraphQueryReceiptError(error.message, {cause: error});
    }
    if (error instanceof SyntaxError && error.message.startsWith('Non-finite JSON')) {
      throw new GraphQueryReceiptError(error.message, {cause: error});
    }
    throw new GraphQueryReceiptError(`fragment is not valid JSON: ${path}`, {cause: error});
  }
  return validateFragment(raw, basename(String(path)));
}

export function validateFragment(value, label) {
  const fragment = exactObject(value, FRAGMENT_KEYS, label);
  integer(fragment.schemaVersion, `${label}.schemaVersion`, 1, 1);
  const run = integer(fragment.run, `${label}.run`, 1, 100);
  const iterations = integer(fragment.iterationsPerJob, `${label}.iterationsPerJob`, 5, 1_000);
  if (fragment.fixtureGeneration !== 'public-synthetic-graph-product-v1') {
    throw new GraphQueryReceiptError(`${label} uses an unsupported fixture`);
  }

  const host = exactObject(fragment.host, HOST_KEYS, `${label}.host`);
  if (host.architecture !== 'arm64') {
    throw new GraphQueryReceiptError(`${label} host architecture is unsupported`);
  }
  for (const key of ['hardwareModel', 'operatingSystem', 'operatingSystemBuild']) {
    text(host[key], `${label}.host.${key}`);
  }
  integer(host.physicalMemoryBytes, `${label}.host.physicalMemoryBytes`, 1, Number.MAX_SAFE_INTEGER);
  if (host.powerSource !== 'ac' || host.thermalState !== 'nominal') {
    throw new GraphQueryReceiptError(`${label} host was not measurement-ready`);
  }
  if (host.lowPowerModeEnabled !== false) {
    throw new GraphQueryReceiptError(`${label} used Low Power Mode`);
  }

  const jobs = fragment.jobs;
  if (!Array.isArray(jobs) || jobs.length !== JOBS.length) {
    throw new GraphQueryReceiptError(`${label} has an invalid job matrix`);
  }
  const validatedJobs = [];
  for (let index = 0; index < JOBS.length; index += 1) {
    const expected = JOBS[index];
    const job = exactObject(jobs[index], JOB_KEYS, `${label}.${expected}`);
    if (job.job !== expected || job.outcome !== 'facts') {
      throw new GraphQueryReceiptError(`${label}.${expected} is not a factful exact job`);
    }
    if (integer(job.sampleCount, `${label}.${expected}.sampleCount`, 5, 1_000) !== iterations) {
      throw new GraphQueryReceiptError(`${label}.${expected} sample count is inconsistent`);
    }
    validatedJobs.push({
      job: expected,
      outcome: 'facts',
      sampleCount: iterations,
      wall: durationSummary(job.wall, `${label}.${expected}.wall`),
      cpu: durationSummary(job.cpu, `${label}.${expected}.cpu`),
    });
  }

  return {
    run,
    iterationsPerJob: iterations,
    host,
    jobs: validatedJobs,
  };
}

export function assemble(fragmentPaths, version, build, commit) {
  if (fragmentPaths.length < 3 || fragmentPaths.length > 100) {
    throw new GraphQueryReceiptError('three to one hundred fragments are required');
  }
  if (!VERSION_PATTERN.test(version)) {
    throw new GraphQueryReceiptError('version must be a numeric dotted app version');
  }
  if (!BUILD_PATTERN.test(build)) {
    throw new GraphQueryReceiptError('build must be a numeric app build');
  }
  if (!COMMIT_PATTERN.test(commit)) {
    throw new GraphQueryReceiptError('commit must be one lowercase 40-character SHA');
  }

  const runs = fragmentPaths.map(path => readFragment(path)).sort((a, b) => a.run - b.run);
  for (let index = 0; index < runs.length; index += 1) {
    if (runs[index].run !== index + 1) {
      throw new GraphQueryReceiptError('fragment runs must be unique and contiguous from one');
    }
  }
  const first = runs[0];
  const firstHost = canonicalJson(first.host);
  if (runs.slice(1).some(item => canonicalJson(item.host) !== firstHost)) {
    throw new GraphQueryReceiptError('fragment hosts are inconsistent');
  }
  if (runs.slice(1).some(item => item.iterationsPerJob !== first.iterationsPerJob)) {
    throw new GraphQueryReceiptError('fragment iteration counts are inconsistent');
  }

  return {
    schemaVersion: 1,
    kind: 'meeting-memory-graph-query-product-timing',
    fixtureGeneration: 'public-synthetic-graph-product-v1',
    build: {version, number: build, commit},
    host: first.host,
    iterationsPerJob: first.iterationsPerJob,
    runs: runs.map(item => ({run: item.run, jobs: item.jobs})),
  };
}

export function writePrivateJson(output, document) {
  const target = String(output);
  const parent = dirname(target);
  mkdirSync(parent, {recursive: true, mode: 0o700});
  if (existsSync(target)) {
    throw new GraphQueryReceiptError(`output already exists: ${target}`);
  }
  const temporary = join(parent, `.${basename(target)}.${randomUUID().replaceAll('-', '')}.tmp`);
  const data = `${canonicalJson(document, 2)}\n`;
  let descriptor = openSync(
    temporary,
    constants.O_CREAT | constants.O_EXCL | constants.O_WRONLY,
    0o600,
  );
  try {
    fchmodSync(descriptor, 0o600);
    writeFileSync(descriptor, data, 'utf8');
    fsyncSync(descriptor);
    closeSync(descriptor);
    descriptor = null;
    try {
      linkSync(temporary, target);
    } catch (error) {
      if (error?.code === 'EEXIST') {
        throw new GraphQueryReceiptError(`output already exists: ${target}`, {cause: error});
      }
      throw error;
    }
  } finally {
    if (descriptor !== null) {
      closeSync(descriptor);
    }
    rmSync(temporary, {force: true});
  }
}

function parseCli(argv) {
  const fragments = [];
  let version = null;
  let build = null;
  let commit = null;
  let output = null;
  for (let index = 0; index < argv.length; index += 1) {
    const flag = argv[index];
    const next = () => {
      if (index + 1 >= argv.length) {
        throw new GraphQueryReceiptError(`${flag} requires a value`);
      }
      index += 1;
      return argv[index];
    };
    if (flag === '--fragment') {
      fragments.push(next());
    } else if (flag === '--version') {
      version = next();
    } else if (flag === '--build') {
      build = next();
    } else if (flag === '--commit') {
      commit = next();
    } else if (flag === '--output') {
      output = next();
    } else {
      throw new GraphQueryReceiptError(`unknown argument: ${flag}`);
    }
  }
  if (fragments.length === 0 || version === null || build === null || commit === null || output === null) {
    throw new GraphQueryReceiptError('--fragment, --version, --build, --commit, and --output are required');
  }
  return {fragments, version, build, commit, output};
}

export function main(argv = process.argv.slice(2)) {
  try {
    const args = parseCli(argv);
    const receipt = assemble(args.fragments, args.version, args.build, args.commit);
    writePrivateJson(args.output, receipt);
  } catch (error) {
    if (error instanceof GraphQueryReceiptError) {
      process.stderr.write(`graph query receipt error: ${error.message}\n`);
      return 64;
    }
    throw error;
  }
  return 0;
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
