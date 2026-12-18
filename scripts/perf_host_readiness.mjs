#!/usr/bin/env node
/** Wait for a content-free, bounded performance-measurement host predicate. */

import {createHash, randomUUID} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {
  accessSync,
  closeSync,
  constants,
  fsyncSync,
  linkSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {compareCodePoints} from './strict_json.mjs';

export const SCHEMA_VERSION = 5;
export const POLICY_VERSION = 'prebuilt-release-host-readiness-v5';
export const CALIBRATION_VERSION = 'sha256-zero-block-512mib-v1';
export const DEFAULT_MAXIMUM_WAIT_SECONDS = 300.0;
export const DEFAULT_SAMPLE_INTERVAL_SECONDS = 0.5;
export const DEFAULT_REQUIRED_CONSECUTIVE_SAMPLES = 10;
export const DEFAULT_MAXIMUM_CPU_CAPACITY_FRACTION = 0.25;
export const DEFAULT_MAXIMUM_LOAD_PER_PROCESSOR = 0.50;
export const DEFAULT_MAXIMUM_INTERFERENCE_CPU_PERCENT = 2.0;
export const DEFAULT_CALIBRATION_SAMPLE_COUNT = 5;
export const DEFAULT_CALIBRATION_BYTES_PER_SAMPLE = 512 * 1024 * 1024;
export const DEFAULT_MAXIMUM_CALIBRATION_WALL_MILLISECONDS = 200.0;
export const DEFAULT_MAXIMUM_CALIBRATION_CPU_MILLISECONDS = 200.0;
export const DEFAULT_MAXIMUM_CALIBRATION_DISPERSION_RATIO = 1.15;
export const CALIBRATION_BLOCK_BYTES = 1024 * 1024;
export const MAXIMUM_RETAINED_CALIBRATION_SAMPLE_MILLISECONDS = 60_000.0;
export const THERMAL_PROBE_SOURCE = join(
  dirname(fileURLToPath(import.meta.url)),
  'perf-thermal-probe.swift',
);
export const THERMAL_PROBE_BUILD_TIMEOUT_SECONDS = 60.0;
export const CALIBRATION_EXPECTED_SHA256 =
  '9acca8e8c22201155389f65abbf6bc9723edc7384ead80503839f49dcc56d767';
export const HEX_40 = /^[0-9a-f]{40}$/;
export const HEX_64 = /^[0-9a-f]{64}$/;

export const INTERFERENCE_CLASSES = Object.freeze([
  'browser-automation',
  'build-driver',
  'clang-compiler',
  'container-virtualization',
  'external-build-runtime',
  'javascript-runtime',
  'linker',
  'media-processing',
  'source-analysis',
  'swift-compiler',
  'symbolication',
]);
const INTERFERENCE_CLASS_SET = new Set(INTERFERENCE_CLASSES);

export const INTERFERENCE_CLASS_BY_EXECUTABLE = Object.freeze({
  bun: 'javascript-runtime',
  cargo: 'external-build-runtime',
  'com.apple.virtualization.virtualmachine': 'container-virtualization',
  'com.docker.backend': 'container-virtualization',
  'com.docker.build': 'container-virtualization',
  'com.docker.virtualization': 'container-virtualization',
  deno: 'javascript-runtime',
  dsymutil: 'symbolication',
  go: 'external-build-runtime',
  gradle: 'external-build-runtime',
  java: 'external-build-runtime',
  javac: 'external-build-runtime',
  kotlinc: 'external-build-runtime',
  ld: 'linker',
  node: 'javascript-runtime',
  node_repl: 'javascript-runtime',
  nodejs: 'javascript-runtime',
  npm: 'javascript-runtime',
  pnpm: 'javascript-runtime',
  rustc: 'external-build-runtime',
  swift: 'build-driver',
  'swift-build': 'build-driver',
  'swift-package': 'build-driver',
  symbolicatecrash: 'symbolication',
  xcodebuild: 'build-driver',
});

export const INTERFERENCE_CLASS_PREFIXES = Object.freeze([
  ['chrome-headless', 'browser-automation'],
  ['chromedriver', 'browser-automation'],
  ['chromium', 'browser-automation'],
  ['clang', 'clang-compiler'],
  ['coresymbolication', 'symbolication'],
  ['ffmpeg', 'media-processing'],
  ['ffprobe', 'media-processing'],
  ['geckodriver', 'browser-automation'],
  ['playwright', 'browser-automation'],
  ['qemu', 'container-virtualization'],
  ['sourcekit', 'source-analysis'],
  ['swift', 'swift-compiler'],
]);

export const PORTAVOZ_APP_EXECUTABLES = new Set(['portavoz-app']);

export const REASONS = Object.freeze([
  'load-average',
  'portavoz-app-active',
  'power-mode',
  'power-source',
  'recognized-interference',
  'thermal-state',
  'total-cpu',
]);
const REASON_SET = new Set(REASONS);

export const CALIBRATION_REASONS = Object.freeze([
  'cpu-ceiling',
  'dispersion',
  'wall-ceiling',
]);
const CALIBRATION_REASON_SET = new Set(CALIBRATION_REASONS);

export class ReadinessError extends Error {
  constructor(message, options) {
    super(message, options);
    this.name = 'ReadinessError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function deepEqual(left, right) {
  if (Object.is(left, right)) {
    return true;
  }
  if (Array.isArray(left) && Array.isArray(right)) {
    if (left.length !== right.length) {
      return false;
    }
    for (let index = 0; index < left.length; index += 1) {
      if (!deepEqual(left[index], right[index])) {
        return false;
      }
    }
    return true;
  }
  if (isPlainObject(left) && isPlainObject(right)) {
    const leftKeys = Object.keys(left);
    const rightKeys = Object.keys(right);
    if (leftKeys.length !== rightKeys.length) {
      return false;
    }
    for (const key of leftKeys) {
      if (!Object.prototype.hasOwnProperty.call(right, key)) {
        return false;
      }
      if (!deepEqual(left[key], right[key])) {
        return false;
      }
    }
    return true;
  }
  return false;
}

function roundTo(value, decimals) {
  const factor = 10 ** decimals;
  return Math.round((value + Number.EPSILON) * factor) / factor;
}

function sortKeysDeep(value) {
  if (value === null || typeof value === 'boolean' || typeof value === 'string') {
    return value;
  }
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) {
      throw new ReadinessError('document contains non-finite number');
    }
    return value;
  }
  if (Array.isArray(value)) {
    return value.map((item) => sortKeysDeep(item));
  }
  if (isPlainObject(value)) {
    const sorted = {};
    for (const key of Object.keys(value).sort(compareCodePoints)) {
      sorted[key] = sortKeysDeep(value[key]);
    }
    return sorted;
  }
  throw new ReadinessError('document is not valid JSON');
}

function pathLstat(targetPath) {
  try {
    return lstatSync(targetPath);
  } catch (error) {
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      return null;
    }
    throw error;
  }
}

export function defaultCommandRunner(command, {timeout = 5} = {}) {
  const result = spawnSync(command[0], command.slice(1), {
    encoding: 'utf8',
    timeout: timeout * 1000,
    maxBuffer: 16 * 1024 * 1024,
  });
  if (result.error) {
    throw result.error;
  }
  return {
    returncode: result.status ?? (result.signal ? 128 : 1),
    stdout: result.stdout ?? '',
    stderr: result.stderr ?? '',
  };
}

export function exactInteger(value, label, {minimum, maximum}) {
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new ReadinessError(`${label} must be an integer`);
  }
  if (value < minimum || value > maximum) {
    throw new ReadinessError(`${label} is outside its bounds`);
  }
  return value;
}

export function finiteBetween(value, label, {minimum, maximum}) {
  if (typeof value !== 'number') {
    throw new ReadinessError(`${label} must be numeric`);
  }
  if (!Number.isFinite(value) || value < minimum || value > maximum) {
    throw new ReadinessError(`${label} is outside its bounds`);
  }
  return value;
}

export class ReadinessPolicy {
  constructor({
    maximumWaitSeconds = DEFAULT_MAXIMUM_WAIT_SECONDS,
    sampleIntervalSeconds = DEFAULT_SAMPLE_INTERVAL_SECONDS,
    requiredConsecutiveSamples = DEFAULT_REQUIRED_CONSECUTIVE_SAMPLES,
    maximumCpuCapacityFraction = DEFAULT_MAXIMUM_CPU_CAPACITY_FRACTION,
    maximumLoadPerProcessor = DEFAULT_MAXIMUM_LOAD_PER_PROCESSOR,
    maximumInterferenceCpuPercent = DEFAULT_MAXIMUM_INTERFERENCE_CPU_PERCENT,
    calibrationSampleCount = DEFAULT_CALIBRATION_SAMPLE_COUNT,
    calibrationBytesPerSample = DEFAULT_CALIBRATION_BYTES_PER_SAMPLE,
    maximumCalibrationWallMilliseconds = DEFAULT_MAXIMUM_CALIBRATION_WALL_MILLISECONDS,
    maximumCalibrationCpuMilliseconds = DEFAULT_MAXIMUM_CALIBRATION_CPU_MILLISECONDS,
    maximumCalibrationDispersionRatio = DEFAULT_MAXIMUM_CALIBRATION_DISPERSION_RATIO,
  } = {}) {
    this.maximumWaitSeconds = maximumWaitSeconds;
    this.sampleIntervalSeconds = sampleIntervalSeconds;
    this.requiredConsecutiveSamples = requiredConsecutiveSamples;
    this.maximumCpuCapacityFraction = maximumCpuCapacityFraction;
    this.maximumLoadPerProcessor = maximumLoadPerProcessor;
    this.maximumInterferenceCpuPercent = maximumInterferenceCpuPercent;
    this.calibrationSampleCount = calibrationSampleCount;
    this.calibrationBytesPerSample = calibrationBytesPerSample;
    this.maximumCalibrationWallMilliseconds = maximumCalibrationWallMilliseconds;
    this.maximumCalibrationCpuMilliseconds = maximumCalibrationCpuMilliseconds;
    this.maximumCalibrationDispersionRatio = maximumCalibrationDispersionRatio;
    Object.freeze(this);
  }

  validate() {
    finiteBetween(this.maximumWaitSeconds, 'maximumWaitSeconds', {minimum: 1, maximum: 900});
    finiteBetween(this.sampleIntervalSeconds, 'sampleIntervalSeconds', {minimum: 0.1, maximum: 30});
    exactInteger(this.requiredConsecutiveSamples, 'requiredConsecutiveSamples', {
      minimum: 2,
      maximum: 10,
    });
    finiteBetween(this.maximumCpuCapacityFraction, 'maximumCPUCapacityFraction', {
      minimum: 0.05,
      maximum: 0.50,
    });
    finiteBetween(this.maximumLoadPerProcessor, 'maximumLoadPerProcessor', {
      minimum: 0.05,
      maximum: 1.0,
    });
    finiteBetween(this.maximumInterferenceCpuPercent, 'maximumInterferenceCPUPercent', {
      minimum: 0,
      maximum: 25,
    });
    exactInteger(this.calibrationSampleCount, 'throughputCalibration.sampleCount', {
      minimum: DEFAULT_CALIBRATION_SAMPLE_COUNT,
      maximum: DEFAULT_CALIBRATION_SAMPLE_COUNT,
    });
    exactInteger(this.calibrationBytesPerSample, 'throughputCalibration.bytesPerSample', {
      minimum: DEFAULT_CALIBRATION_BYTES_PER_SAMPLE,
      maximum: DEFAULT_CALIBRATION_BYTES_PER_SAMPLE,
    });
    finiteBetween(
      this.maximumCalibrationWallMilliseconds,
      'throughputCalibration.maximumWallMilliseconds',
      {minimum: 100, maximum: 1_000},
    );
    finiteBetween(
      this.maximumCalibrationCpuMilliseconds,
      'throughputCalibration.maximumCPUMilliseconds',
      {minimum: 100, maximum: 1_000},
    );
    finiteBetween(
      this.maximumCalibrationDispersionRatio,
      'throughputCalibration.maximumDispersionRatio',
      {minimum: 1, maximum: 1.5},
    );
    return this;
  }

  document() {
    this.validate();
    return {
      version: POLICY_VERSION,
      maximumWaitSeconds: this.maximumWaitSeconds,
      sampleIntervalSeconds: this.sampleIntervalSeconds,
      requiredConsecutiveSamples: this.requiredConsecutiveSamples,
      maximumCPUCapacityFraction: this.maximumCpuCapacityFraction,
      maximumLoadPerProcessor: this.maximumLoadPerProcessor,
      maximumInterferenceCPUPercent: this.maximumInterferenceCpuPercent,
      recognizedInterferenceClasses: [...INTERFERENCE_CLASSES],
      requiresNoPortavozApp: true,
      throughputCalibration: {
        version: CALIBRATION_VERSION,
        sampleCount: this.calibrationSampleCount,
        bytesPerSample: this.calibrationBytesPerSample,
        maximumWallMilliseconds: this.maximumCalibrationWallMilliseconds,
        maximumCPUMilliseconds: this.maximumCalibrationCpuMilliseconds,
        maximumDispersionRatio: this.maximumCalibrationDispersionRatio,
      },
    };
  }
}

export class HostObservation {
  constructor({
    processorCount,
    totalCpuPercent,
    loadAverageOneMinute,
    interferenceCpuPercent,
    powerSource,
    powerMode,
    thermalState,
    activePortavozAppCount = 0,
    interferenceContributors = [],
  }) {
    this.processorCount = processorCount;
    this.totalCpuPercent = totalCpuPercent;
    this.loadAverageOneMinute = loadAverageOneMinute;
    this.interferenceCpuPercent = interferenceCpuPercent;
    this.powerSource = powerSource;
    this.powerMode = powerMode;
    this.thermalState = thermalState;
    this.activePortavozAppCount = activePortavozAppCount;
    this.interferenceContributors = Object.freeze(
      interferenceContributors.map(([cls, cpu]) => Object.freeze([cls, cpu])),
    );
    Object.freeze(this);
  }
}

export class ThroughputCalibration {
  constructor({wallMilliseconds, cpuMilliseconds}) {
    this.wallMilliseconds = Object.freeze([...wallMilliseconds]);
    this.cpuMilliseconds = Object.freeze([...cpuMilliseconds]);
    Object.freeze(this);
  }
}

/** Build once before admission; never start a compiler in the sample loop. */
export function buildThermalProbe(workspace, {commandRunner = defaultCommandRunner} = {}) {
  const binary = join(String(workspace), 'perf-thermal-probe');
  let result;
  try {
    result = commandRunner(
      [
        'xcrun',
        'swiftc',
        '-swift-version',
        '6',
        '-warnings-as-errors',
        THERMAL_PROBE_SOURCE,
        '-o',
        binary,
      ],
      {timeout: THERMAL_PROBE_BUILD_TIMEOUT_SECONDS},
    );
  } catch (error) {
    throw new ReadinessError('thermal probe build unavailable', {cause: error});
  }
  const st = pathLstat(binary);
  let executable = false;
  if (st && !st.isSymbolicLink() && st.isFile()) {
    try {
      accessSync(binary, constants.X_OK);
      executable = true;
    } catch {
      executable = false;
    }
  }
  if (result.returncode !== 0 || !executable) {
    throw new ReadinessError('thermal probe build unavailable');
  }
  return binary;
}

export class SystemProbe {
  constructor({thermalProbe, commandRunner = defaultCommandRunner}) {
    this.commandRunner = commandRunner;
    this.thermalProbe = String(thermalProbe);
    const rawCount = this._run(['/usr/sbin/sysctl', '-n', 'hw.logicalcpu'], 'processor count').trim();
    if (!/^[+-]?\d+$/.test(rawCount)) {
      throw new ReadinessError('processor count output is malformed');
    }
    this.processorCount = Number.parseInt(rawCount, 10);
    exactInteger(this.processorCount, 'processorCount', {minimum: 1, maximum: 1024});
  }

  _run(command, label) {
    let completed;
    try {
      completed = this.commandRunner([...command], {timeout: 5});
    } catch (error) {
      throw new ReadinessError(`${label} probe unavailable`, {cause: error});
    }
    if (completed.returncode !== 0) {
      throw new ReadinessError(`${label} probe unavailable`);
    }
    return completed.stdout;
  }

  sample() {
    const [totalCpu, interferenceCpu, contributors, activePortavozAppCount] = parseProcessCpu(
      this._run(['/bin/ps', '-A', '-o', 'pcpu=,comm='], 'process CPU'),
    );
    const load = parseLoadAverage(
      this._run(['/usr/sbin/sysctl', '-n', 'vm.loadavg'], 'load average'),
    );
    const powerSource = parsePowerSource(
      this._run(['/usr/bin/pmset', '-g', 'batt'], 'power source'),
    );
    const powerMode = parsePowerMode(
      this._run(['/usr/bin/pmset', '-g', 'custom'], 'power mode'),
      powerSource,
    );
    const thermalState = parseThermalState(this._run([this.thermalProbe], 'thermal state'));
    return new HostObservation({
      processorCount: this.processorCount,
      totalCpuPercent: totalCpu,
      loadAverageOneMinute: load,
      interferenceCpuPercent: interferenceCpu,
      powerSource,
      powerMode,
      thermalState,
      activePortavozAppCount,
      interferenceContributors: contributors,
    });
  }
}

export function nearestRank(samples, percentile) {
  if (!samples || samples.length === 0) {
    throw new ReadinessError('throughput calibration samples are empty');
  }
  const ordered = [...samples].sort((a, b) => a - b);
  const index = Math.min(
    ordered.length - 1,
    Math.max(0, Math.ceil(ordered.length * percentile) - 1),
  );
  return ordered[index];
}

/** Measure source-independent CPU throughput without retaining payload. */
export function sampleThroughputCalibration(policy) {
  policy.validate();
  const block = Buffer.alloc(CALIBRATION_BLOCK_BYTES);
  const iterations = Math.floor(policy.calibrationBytesPerSample / CALIBRATION_BLOCK_BYTES);
  const wallSamples = [];
  const cpuSamples = [];
  for (let sampleIndex = 0; sampleIndex < policy.calibrationSampleCount; sampleIndex += 1) {
    const wallStarted = process.hrtime.bigint();
    const cpuStarted = process.cpuUsage();
    const digest = createHash('sha256');
    for (let iter = 0; iter < iterations; iter += 1) {
      digest.update(block);
    }
    const cpuDelta = process.cpuUsage(cpuStarted);
    const wallElapsed = Number(process.hrtime.bigint() - wallStarted) / 1_000_000;
    const cpuElapsed = (cpuDelta.user + cpuDelta.system) / 1_000;
    if (digest.digest('hex') !== CALIBRATION_EXPECTED_SHA256) {
      throw new ReadinessError('throughput calibration digest is invalid');
    }
    wallSamples.push(wallElapsed);
    cpuSamples.push(cpuElapsed);
  }
  return new ThroughputCalibration({
    wallMilliseconds: wallSamples,
    cpuMilliseconds: cpuSamples,
  });
}

export function calibrationDocument(observation, policy) {
  const rawWall = [...observation.wallMilliseconds];
  const rawCpu = [...observation.cpuMilliseconds];
  if (rawWall.length !== policy.calibrationSampleCount || rawCpu.length !== rawWall.length) {
    throw new ReadinessError('throughput calibration sample count is invalid');
  }
  for (let index = 0; index < rawWall.length; index += 1) {
    finiteBetween(rawWall[index], `throughput calibration wall sample ${index}`, {
      minimum: 0.001,
      maximum: MAXIMUM_RETAINED_CALIBRATION_SAMPLE_MILLISECONDS,
    });
  }
  for (let index = 0; index < rawCpu.length; index += 1) {
    finiteBetween(rawCpu[index], `throughput calibration CPU sample ${index}`, {
      minimum: 0.001,
      maximum: MAXIMUM_RETAINED_CALIBRATION_SAMPLE_MILLISECONDS,
    });
  }
  const wall = rawWall.map((value) => roundTo(value, 6));
  const cpu = rawCpu.map((value) => roundTo(value, 6));
  const wallP50 = nearestRank(wall, 0.50);
  const wallP95 = nearestRank(wall, 0.95);
  const cpuP50 = nearestRank(cpu, 0.50);
  const cpuP95 = nearestRank(cpu, 0.95);
  const dispersion = Math.max(wallP95 / wallP50, cpuP95 / cpuP50);
  const reasons = [];
  if (wallP95 > policy.maximumCalibrationWallMilliseconds) {
    reasons.push('wall-ceiling');
  }
  if (cpuP95 > policy.maximumCalibrationCpuMilliseconds) {
    reasons.push('cpu-ceiling');
  }
  if (dispersion > policy.maximumCalibrationDispersionRatio) {
    reasons.push('dispersion');
  }
  reasons.sort(compareCodePoints);
  return {
    version: CALIBRATION_VERSION,
    sampleCount: wall.length,
    bytesPerSample: policy.calibrationBytesPerSample,
    wallMilliseconds: wall,
    cpuMilliseconds: cpu,
    wallP50Milliseconds: roundTo(wallP50, 6),
    wallP95Milliseconds: roundTo(wallP95, 6),
    cpuP50Milliseconds: roundTo(cpuP50, 6),
    cpuP95Milliseconds: roundTo(cpuP95, 6),
    dispersionRatio: roundTo(dispersion, 6),
    reasons,
  };
}

export function normalizedExecutableName(executable) {
  const name = basename(String(executable)).toLowerCase();
  if (name.length > 2 && name.startsWith('(') && name.endsWith(')')) {
    return name.slice(1, -1);
  }
  return name;
}

export function interferenceClass(executable) {
  const name = normalizedExecutableName(executable);
  if (Object.prototype.hasOwnProperty.call(INTERFERENCE_CLASS_BY_EXECUTABLE, name)) {
    return INTERFERENCE_CLASS_BY_EXECUTABLE[name];
  }
  for (const [prefix, contributorClass] of INTERFERENCE_CLASS_PREFIXES) {
    if (name.startsWith(prefix)) {
      return contributorClass;
    }
  }
  return null;
}

export function isPortavozAppExecutable(executable) {
  return PORTAVOZ_APP_EXECUTABLES.has(normalizedExecutableName(executable));
}

export function parseActivePortavozAppCount(output) {
  let observed = 0;
  let active = 0;
  for (const line of output.split(/\r?\n/)) {
    const executable = line.trim();
    if (!executable) {
      continue;
    }
    observed += 1;
    if (isPortavozAppExecutable(executable)) {
      active += 1;
    }
  }
  if (observed === 0) {
    throw new ReadinessError('process executable inventory is empty');
  }
  return active;
}

export function probeActivePortavozAppCount({commandRunner = defaultCommandRunner} = {}) {
  let completed;
  try {
    completed = commandRunner(['/bin/ps', '-A', '-o', 'comm='], {timeout: 5});
  } catch (error) {
    throw new ReadinessError('process executable probe unavailable', {cause: error});
  }
  if (completed.returncode !== 0) {
    throw new ReadinessError('process executable probe unavailable');
  }
  return parseActivePortavozAppCount(completed.stdout);
}

export function parseProcessCpu(output) {
  let total = 0.0;
  const contributions = new Map();
  let observed = 0;
  let activePortavozAppCount = 0;
  for (const line of output.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed) {
      continue;
    }
    const match = trimmed.match(/^(\S+)\s+(.+)$/);
    if (!match) {
      continue;
    }
    const cpuToken = match[1];
    const executable = match[2];
    if (!/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$|^[+-]?(?:inf|infinity|nan)$/i.test(cpuToken)) {
      continue;
    }
    const cpu = Number(cpuToken);
    if (!Number.isFinite(cpu) || cpu < 0) {
      throw new ReadinessError('process CPU inventory is invalid');
    }
    observed += 1;
    total += cpu;
    if (isPortavozAppExecutable(executable)) {
      activePortavozAppCount += 1;
    }
    const contributorClass = interferenceClass(executable);
    if (contributorClass !== null && cpu > 0) {
      contributions.set(contributorClass, (contributions.get(contributorClass) ?? 0.0) + cpu);
    }
  }
  if (observed === 0) {
    throw new ReadinessError('process CPU inventory is empty');
  }
  const contributors = [...contributions.entries()].sort((a, b) => compareCodePoints(a[0], b[0]));
  const interferenceTotal = contributors.reduce((sum, [, cpu]) => sum + cpu, 0.0);
  return [total, interferenceTotal, contributors, activePortavozAppCount];
}

export function parseLoadAverage(output) {
  const match = output.match(
    /^\s*\{\s*([0-9]+(?:\.[0-9]+)?)\s+[0-9]+(?:\.[0-9]+)?\s+[0-9]+(?:\.[0-9]+)?\s*\}\s*$/,
  );
  if (!match) {
    throw new ReadinessError('load average output is malformed');
  }
  const value = Number(match[1]);
  if (!Number.isFinite(value)) {
    throw new ReadinessError('load average output is invalid');
  }
  return value;
}

export function parsePowerSource(output) {
  const match = output.match(/Now drawing from '([^']+)'/);
  if (!match) {
    throw new ReadinessError('power source output is malformed');
  }
  if (match[1] === 'AC Power') {
    return 'ac';
  }
  if (match[1] === 'Battery Power') {
    return 'battery';
  }
  throw new ReadinessError('power source is unsupported');
}

export function parsePowerMode(output, powerSource) {
  const sectionName = powerSource === 'ac' ? 'AC Power:' : 'Battery Power:';
  let active = false;
  let mode = null;
  for (const line of output.split(/\r?\n/)) {
    const stripped = line.trim();
    if (stripped.endsWith('Power:')) {
      active = stripped === sectionName;
      continue;
    }
    if (active) {
      const match = stripped.match(/^powermode\s+([0-9]+)$/);
      if (match) {
        mode = Number.parseInt(match[1], 10);
        break;
      }
    }
  }
  if (mode === null) {
    throw new ReadinessError('power mode output is malformed');
  }
  if (mode === 0) {
    return 'automatic';
  }
  if (mode === 1) {
    return 'low-power';
  }
  if (mode === 2) {
    return 'high-power';
  }
  return 'unsupported';
}

export function parseThermalState(output) {
  const state = output.trim();
  if (state === 'nominal') {
    return 'nominal';
  }
  if (state === 'fair' || state === 'serious' || state === 'critical') {
    return 'pressured';
  }
  throw new ReadinessError('thermal state output is unavailable or malformed');
}

export function reasonsFor(observation, policy) {
  const reasons = [];
  if (
    observation.totalCpuPercent
    > observation.processorCount * 100 * policy.maximumCpuCapacityFraction
  ) {
    reasons.push('total-cpu');
  }
  if (
    observation.loadAverageOneMinute
    > observation.processorCount * policy.maximumLoadPerProcessor
  ) {
    reasons.push('load-average');
  }
  if (observation.interferenceCpuPercent > policy.maximumInterferenceCpuPercent) {
    reasons.push('recognized-interference');
  }
  if (observation.activePortavozAppCount > 0) {
    reasons.push('portavoz-app-active');
  }
  if (observation.powerSource !== 'ac') {
    reasons.push('power-source');
  }
  if (observation.powerMode !== 'automatic') {
    reasons.push('power-mode');
  }
  if (observation.thermalState !== 'nominal') {
    reasons.push('thermal-state');
  }
  return reasons.sort(compareCodePoints);
}

export function sampleDocument(sequence, offset, observation, reasons) {
  return {
    sequence,
    offsetSeconds: roundTo(offset, 6),
    processorCount: observation.processorCount,
    totalCPUPercent: roundTo(observation.totalCpuPercent, 3),
    loadAverageOneMinute: roundTo(observation.loadAverageOneMinute, 3),
    interferenceCPUPercent: roundTo(observation.interferenceCpuPercent, 3),
    interferenceContributors: observation.interferenceContributors.map(
      ([contributorClass, cpu]) => ({
        class: contributorClass,
        cpuPercent: roundTo(cpu, 3),
      }),
    ),
    activePortavozAppCount: observation.activePortavozAppCount,
    powerSource: observation.powerSource,
    powerMode: observation.powerMode,
    thermalState: observation.thermalState,
    reasons: [...reasons],
  };
}

function defaultMonotonicClock() {
  return Number(process.hrtime.bigint()) / 1_000_000_000;
}

const SLEEP_BUFFER = new Int32Array(new SharedArrayBuffer(4));

function defaultSyncSleep(seconds) {
  const ms = Math.round(seconds * 1000);
  if (ms > 0) {
    Atomics.wait(SLEEP_BUFFER, 0, 0, ms);
  }
}

export function waitForReadiness({
  policy,
  sourceCommit,
  binarySha256,
  sampler,
  calibrator,
  clock = defaultMonotonicClock,
  sleeper = defaultSyncSleep,
  generatedAt = null,
}) {
  policy.validate();
  if (typeof sourceCommit !== 'string' || !HEX_40.test(sourceCommit)) {
    throw new ReadinessError('source commit is invalid');
  }
  if (typeof binarySha256 !== 'string' || !HEX_64.test(binarySha256)) {
    throw new ReadinessError('binary SHA-256 is invalid');
  }
  const started = clock();
  let consecutive = [];
  let recent = [];
  let sequence = 0;
  let calibrationAttemptCount = 0;
  let throughputCalibration = null;
  let outcome;
  let retained;

  while (true) {
    sequence += 1;
    const observation = sampler();
    const offset = clock() - started;
    if (!Number.isFinite(offset) || offset < 0) {
      throw new ReadinessError('readiness clock is non-monotonic');
    }
    const reasons = reasonsFor(observation, policy);
    const sample = sampleDocument(sequence, offset, observation, reasons);
    recent = [...recent, sample].slice(-policy.requiredConsecutiveSamples);
    if (reasons.length > 0) {
      consecutive = [];
    } else {
      consecutive.push(sample);
    }
    if (offset >= policy.maximumWaitSeconds) {
      outcome = 'blocked';
      retained = recent;
      break;
    }
    if (consecutive.length === policy.requiredConsecutiveSamples) {
      calibrationAttemptCount += 1;
      throughputCalibration = calibrationDocument(calibrator(), policy);
      const calibrationCompletedOffset = clock() - started;
      if (!Number.isFinite(calibrationCompletedOffset) || calibrationCompletedOffset < offset) {
        throw new ReadinessError('readiness clock is non-monotonic');
      }
      if (
        throughputCalibration.reasons.length === 0
        && calibrationCompletedOffset <= policy.maximumWaitSeconds
      ) {
        outcome = 'ready';
        retained = consecutive;
        break;
      }
      consecutive = [];
      if (calibrationCompletedOffset >= policy.maximumWaitSeconds) {
        outcome = 'blocked';
        retained = recent;
        break;
      }
      sleeper(
        Math.min(
          policy.sampleIntervalSeconds,
          policy.maximumWaitSeconds - calibrationCompletedOffset,
        ),
      );
      continue;
    }
    sleeper(Math.min(policy.sampleIntervalSeconds, policy.maximumWaitSeconds - offset));
  }

  const timestamp = generatedAt ?? new Date().toISOString();
  const receipt = {
    schemaVersion: SCHEMA_VERSION,
    kind: 'performance-host-readiness',
    generatedAt: timestamp,
    sourceCommit,
    binarySHA256: binarySha256,
    policy: policy.document(),
    outcome,
    elapsedSeconds: roundTo(clock() - started, 6),
    observedSampleCount: sequence,
    samples: retained,
    calibrationAttemptCount,
    throughputCalibration,
  };
  validateReceipt(receipt, {
    policy,
    expectedCommit: sourceCommit,
    expectedBinarySha256: binarySha256,
    requireReady: false,
  });
  return receipt;
}

export function exactObject(value, label, keys) {
  if (!isPlainObject(value)) {
    throw new ReadinessError(`${label} does not match its schema`);
  }
  const actual = Object.keys(value);
  if (actual.length !== keys.size || actual.some((key) => !keys.has(key))) {
    throw new ReadinessError(`${label} does not match its schema`);
  }
  return value;
}

export function validateCalibrationDocument(value, policy) {
  const calibration = exactObject(
    value,
    'throughput calibration',
    new Set([
      'version',
      'sampleCount',
      'bytesPerSample',
      'wallMilliseconds',
      'cpuMilliseconds',
      'wallP50Milliseconds',
      'wallP95Milliseconds',
      'cpuP50Milliseconds',
      'cpuP95Milliseconds',
      'dispersionRatio',
      'reasons',
    ]),
  );
  if (calibration.version !== CALIBRATION_VERSION) {
    throw new ReadinessError('throughput calibration version drifted');
  }
  if (
    exactInteger(calibration.sampleCount, 'throughput calibration sampleCount', {
      minimum: policy.calibrationSampleCount,
      maximum: policy.calibrationSampleCount,
    }) !== policy.calibrationSampleCount
  ) {
    throw new ReadinessError('throughput calibration sample count drifted');
  }
  if (
    exactInteger(calibration.bytesPerSample, 'throughput calibration bytesPerSample', {
      minimum: policy.calibrationBytesPerSample,
      maximum: policy.calibrationBytesPerSample,
    }) !== policy.calibrationBytesPerSample
  ) {
    throw new ReadinessError('throughput calibration byte count drifted');
  }
  const wall = calibration.wallMilliseconds;
  const cpu = calibration.cpuMilliseconds;
  if (
    !Array.isArray(wall)
    || !Array.isArray(cpu)
    || wall.length !== policy.calibrationSampleCount
    || cpu.length !== wall.length
  ) {
    throw new ReadinessError('throughput calibration samples are invalid');
  }
  const reconstructed = calibrationDocument(
    new ThroughputCalibration({wallMilliseconds: wall, cpuMilliseconds: cpu}),
    policy,
  );
  if (!deepEqual(calibration, reconstructed)) {
    throw new ReadinessError('throughput calibration summary is inconsistent');
  }
  const reasons = calibration.reasons;
  const sortedUniqueReasons = [...new Set(reasons)].sort(compareCodePoints);
  if (
    !Array.isArray(reasons)
    || !deepEqual(reasons, sortedUniqueReasons)
    || reasons.some((reason) => !CALIBRATION_REASON_SET.has(reason))
  ) {
    throw new ReadinessError('throughput calibration reasons are invalid');
  }
  return calibration;
}

function validateIsoTimestamp(raw) {
  if (typeof raw !== 'string') {
    throw new ReadinessError('readiness receipt timestamp is invalid');
  }
  const isoPattern =
    /^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})?$/;
  if (!isoPattern.test(raw)) {
    throw new ReadinessError('readiness receipt timestamp is invalid');
  }
  const normalized = raw.includes(' ') ? raw.replace(' ', 'T') : raw;
  const parsed = Date.parse(normalized);
  if (Number.isNaN(parsed)) {
    throw new ReadinessError('readiness receipt timestamp is invalid');
  }
}

export function validateReceipt(
  value,
  {policy, expectedCommit, expectedBinarySha256, requireReady = true},
) {
  const receipt = exactObject(
    value,
    'performance host readiness receipt',
    new Set([
      'schemaVersion',
      'kind',
      'generatedAt',
      'sourceCommit',
      'binarySHA256',
      'policy',
      'outcome',
      'elapsedSeconds',
      'observedSampleCount',
      'samples',
      'calibrationAttemptCount',
      'throughputCalibration',
    ]),
  );
  exactInteger(receipt.schemaVersion, 'schemaVersion', {
    minimum: SCHEMA_VERSION,
    maximum: SCHEMA_VERSION,
  });
  if (receipt.kind !== 'performance-host-readiness') {
    throw new ReadinessError('readiness receipt kind is invalid');
  }
  validateIsoTimestamp(receipt.generatedAt);
  if (receipt.sourceCommit !== expectedCommit) {
    throw new ReadinessError('readiness receipt source commit changed');
  }
  if (receipt.binarySHA256 !== expectedBinarySha256) {
    throw new ReadinessError('readiness receipt binary SHA-256 changed');
  }
  if (!deepEqual(receipt.policy, policy.document())) {
    throw new ReadinessError('readiness receipt policy drifted');
  }
  if (receipt.outcome !== 'ready' && receipt.outcome !== 'blocked') {
    throw new ReadinessError('readiness receipt outcome is invalid');
  }
  if (requireReady && receipt.outcome !== 'ready') {
    throw new ReadinessError('performance host did not become ready');
  }
  finiteBetween(receipt.elapsedSeconds, 'elapsedSeconds', {
    minimum: 0,
    maximum:
      policy.maximumWaitSeconds
      + (policy.calibrationSampleCount * MAXIMUM_RETAINED_CALIBRATION_SAMPLE_MILLISECONDS) / 1_000,
  });
  const observed = exactInteger(receipt.observedSampleCount, 'observedSampleCount', {
    minimum: 1,
    maximum: 100_000,
  });
  const calibrationAttemptCount = exactInteger(
    receipt.calibrationAttemptCount,
    'calibrationAttemptCount',
    {minimum: 0, maximum: observed},
  );
  const samples = receipt.samples;
  if (
    !Array.isArray(samples)
    || samples.length < 1
    || samples.length > policy.requiredConsecutiveSamples
  ) {
    throw new ReadinessError('readiness receipt samples are invalid');
  }
  const sequences = [];
  let previousSequence = 0;
  for (let index = 0; index < samples.length; index += 1) {
    const sample = exactObject(
      samples[index],
      `readiness receipt sample ${index}`,
      new Set([
        'sequence',
        'offsetSeconds',
        'processorCount',
        'totalCPUPercent',
        'loadAverageOneMinute',
        'interferenceCPUPercent',
        'interferenceContributors',
        'activePortavozAppCount',
        'powerSource',
        'powerMode',
        'thermalState',
        'reasons',
      ]),
    );
    const sequence = exactInteger(sample.sequence, 'sample.sequence', {
      minimum: 1,
      maximum: observed,
    });
    if (sequence <= previousSequence) {
      throw new ReadinessError('readiness receipt sample order is invalid');
    }
    previousSequence = sequence;
    sequences.push(sequence);
    const processorCount = exactInteger(sample.processorCount, 'sample.processorCount', {
      minimum: 1,
      maximum: 1024,
    });
    finiteBetween(sample.offsetSeconds, 'sample.offsetSeconds', {
      minimum: 0,
      maximum: policy.maximumWaitSeconds + policy.sampleIntervalSeconds,
    });
    finiteBetween(sample.totalCPUPercent, 'sample.totalCPUPercent', {
      minimum: 0,
      maximum: processorCount * 100,
    });
    finiteBetween(sample.loadAverageOneMinute, 'sample.loadAverageOneMinute', {
      minimum: 0,
      maximum: processorCount * 100,
    });
    finiteBetween(sample.interferenceCPUPercent, 'sample.interferenceCPUPercent', {
      minimum: 0,
      maximum: processorCount * 100,
    });
    const contributors = sample.interferenceContributors;
    if (!Array.isArray(contributors) || contributors.length > INTERFERENCE_CLASSES.length) {
      throw new ReadinessError('readiness receipt interference contributors are invalid');
    }
    const contributorPairs = [];
    for (let cIndex = 0; cIndex < contributors.length; cIndex += 1) {
      const contributor = exactObject(
        contributors[cIndex],
        `readiness receipt interference contributor ${cIndex}`,
        new Set(['class', 'cpuPercent']),
      );
      const contributorClass = contributor.class;
      if (typeof contributorClass !== 'string' || !INTERFERENCE_CLASS_SET.has(contributorClass)) {
        throw new ReadinessError('readiness receipt interference class is invalid');
      }
      const cpuPercent = finiteBetween(
        contributor.cpuPercent,
        'interference contributor cpuPercent',
        {minimum: 0, maximum: processorCount * 100},
      );
      if (cpuPercent <= 0) {
        throw new ReadinessError('readiness receipt interference contribution must be positive');
      }
      contributorPairs.push([contributorClass, cpuPercent]);
    }
    const contributorClasses = contributorPairs.map(([cls]) => cls);
    const canonicalClasses = [...new Set(contributorClasses)].sort(compareCodePoints);
    if (!deepEqual(contributorClasses, canonicalClasses)) {
      throw new ReadinessError('readiness receipt interference contributors are not canonical');
    }
    const interferenceCpu = sample.interferenceCPUPercent;
    const sumCpu = contributorPairs.reduce((acc, [, cpu]) => acc + cpu, 0);
    if (roundTo(sumCpu, 3) !== roundTo(interferenceCpu, 3)) {
      throw new ReadinessError('readiness receipt interference contributions do not sum');
    }
    const activePortavozAppCount = exactInteger(
      sample.activePortavozAppCount,
      'sample.activePortavozAppCount',
      {minimum: 0, maximum: 1024},
    );
    if (sample.powerSource !== 'ac' && sample.powerSource !== 'battery') {
      throw new ReadinessError('readiness receipt power source is invalid');
    }
    if (
      sample.powerMode !== 'automatic'
      && sample.powerMode !== 'low-power'
      && sample.powerMode !== 'high-power'
      && sample.powerMode !== 'unsupported'
    ) {
      throw new ReadinessError('readiness receipt power mode is invalid');
    }
    if (sample.thermalState !== 'nominal' && sample.thermalState !== 'pressured') {
      throw new ReadinessError('readiness receipt thermal state is invalid');
    }
    const reasons = sample.reasons;
    const canonicalReasons = Array.isArray(reasons)
      ? [...new Set(reasons)].sort(compareCodePoints)
      : null;
    if (
      !Array.isArray(reasons)
      || !deepEqual(reasons, canonicalReasons)
      || reasons.some((reason) => !REASON_SET.has(reason))
    ) {
      throw new ReadinessError('readiness receipt reasons are invalid');
    }
    const observation = new HostObservation({
      processorCount,
      totalCpuPercent: sample.totalCPUPercent,
      loadAverageOneMinute: sample.loadAverageOneMinute,
      interferenceCpuPercent: sample.interferenceCPUPercent,
      powerSource: sample.powerSource,
      powerMode: sample.powerMode,
      thermalState: sample.thermalState,
      activePortavozAppCount,
      interferenceContributors: contributorPairs,
    });
    if (!deepEqual(reasonsFor(observation, policy), reasons)) {
      throw new ReadinessError('readiness receipt reasons do not match observations');
    }
  }
  const expectedSequences = Array.from(
    {length: samples.length},
    (_, idx) => observed - samples.length + 1 + idx,
  );
  if (!deepEqual(sequences, expectedSequences)) {
    throw new ReadinessError('readiness receipt did not retain the latest samples');
  }
  const elapsed = receipt.elapsedSeconds;
  const lastOffset = samples[samples.length - 1].offsetSeconds;
  if (lastOffset > elapsed) {
    throw new ReadinessError('readiness receipt elapsed time is inconsistent');
  }
  let validatedCalibration = null;
  if (receipt.throughputCalibration !== null) {
    validatedCalibration = validateCalibrationDocument(receipt.throughputCalibration, policy);
  }
  if ((calibrationAttemptCount === 0) !== (validatedCalibration === null)) {
    throw new ReadinessError('readiness receipt calibration attempts are inconsistent');
  }
  if (receipt.outcome === 'ready') {
    if (elapsed > policy.maximumWaitSeconds) {
      throw new ReadinessError('ready receipt exceeded the admission deadline');
    }
    if (
      samples.length !== policy.requiredConsecutiveSamples
      || samples.some((sample) => sample.reasons.length > 0)
    ) {
      throw new ReadinessError('ready receipt lacks consecutive clean samples');
    }
    if (validatedCalibration === null || validatedCalibration.reasons.length > 0) {
      throw new ReadinessError('ready receipt lacks clean throughput calibration');
    }
  } else if (
    !samples.some((sample) => sample.reasons.length > 0)
    && (validatedCalibration === null || validatedCalibration.reasons.length === 0)
    && elapsed < policy.maximumWaitSeconds
  ) {
    throw new ReadinessError('blocked receipt does not retain a blocker');
  }
  return receipt;
}

export function writePrivateJson(filePath, document) {
  const target = String(filePath);
  const parent = dirname(target);
  mkdirSync(parent, {recursive: true, mode: 0o700});
  if (pathLstat(target) !== null) {
    throw new ReadinessError(`output already exists: ${target}`);
  }
  const encoded = `${JSON.stringify(sortKeysDeep(document), null, 2)}\n`;
  const temporary = join(parent, `.${basename(target)}.${randomUUID().replace(/-/g, '')}.tmp`);
  let fd = openSync(temporary, constants.O_CREAT | constants.O_EXCL | constants.O_WRONLY, 0o600);
  try {
    writeFileSync(fd, encoded, 'utf8');
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    try {
      linkSync(temporary, target);
    } catch (error) {
      if (error && error.code === 'EEXIST') {
        throw new ReadinessError(`output already exists: ${target}`, {cause: error});
      }
      throw error;
    }
  } finally {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore close error on cleanup.
      }
    }
    rmSync(temporary, {force: true});
  }
}

const FLOAT_FLAGS = new Map([
  ['--maximum-wait-seconds', 'maximumWaitSeconds'],
  ['--sample-interval-seconds', 'sampleIntervalSeconds'],
  ['--maximum-cpu-capacity-fraction', 'maximumCpuCapacityFraction'],
  ['--maximum-load-per-processor', 'maximumLoadPerProcessor'],
  ['--maximum-interference-cpu-percent', 'maximumInterferenceCpuPercent'],
  ['--maximum-calibration-wall-milliseconds', 'maximumCalibrationWallMilliseconds'],
  ['--maximum-calibration-cpu-milliseconds', 'maximumCalibrationCpuMilliseconds'],
  ['--maximum-calibration-dispersion-ratio', 'maximumCalibrationDispersionRatio'],
]);

const INT_FLAGS = new Map([
  ['--required-consecutive-samples', 'requiredConsecutiveSamples'],
  ['--calibration-sample-count', 'calibrationSampleCount'],
  ['--calibration-bytes-per-sample', 'calibrationBytesPerSample'],
]);

const STRING_FLAGS = new Map([
  ['--output', 'output'],
  ['--source-commit', 'sourceCommit'],
  ['--binary-sha256', 'binarySha256'],
]);

export function parseArgs(argv) {
  const args = {
    output: null,
    sourceCommit: null,
    binarySha256: null,
    maximumWaitSeconds: DEFAULT_MAXIMUM_WAIT_SECONDS,
    sampleIntervalSeconds: DEFAULT_SAMPLE_INTERVAL_SECONDS,
    requiredConsecutiveSamples: DEFAULT_REQUIRED_CONSECUTIVE_SAMPLES,
    maximumCpuCapacityFraction: DEFAULT_MAXIMUM_CPU_CAPACITY_FRACTION,
    maximumLoadPerProcessor: DEFAULT_MAXIMUM_LOAD_PER_PROCESSOR,
    maximumInterferenceCpuPercent: DEFAULT_MAXIMUM_INTERFERENCE_CPU_PERCENT,
    calibrationSampleCount: DEFAULT_CALIBRATION_SAMPLE_COUNT,
    calibrationBytesPerSample: DEFAULT_CALIBRATION_BYTES_PER_SAMPLE,
    maximumCalibrationWallMilliseconds: DEFAULT_MAXIMUM_CALIBRATION_WALL_MILLISECONDS,
    maximumCalibrationCpuMilliseconds: DEFAULT_MAXIMUM_CALIBRATION_CPU_MILLISECONDS,
    maximumCalibrationDispersionRatio: DEFAULT_MAXIMUM_CALIBRATION_DISPERSION_RATIO,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!token.startsWith('--')) {
      throw new ReadinessError(`unexpected argument: ${token}`);
    }
    let flag = token;
    let rawValue;
    const eqIndex = token.indexOf('=');
    if (eqIndex !== -1) {
      flag = token.slice(0, eqIndex);
      rawValue = token.slice(eqIndex + 1);
    } else {
      if (index + 1 >= argv.length) {
        throw new ReadinessError(`option ${flag} requires a value`);
      }
      index += 1;
      rawValue = argv[index];
    }
    if (STRING_FLAGS.has(flag)) {
      args[STRING_FLAGS.get(flag)] = rawValue;
    } else if (FLOAT_FLAGS.has(flag)) {
      const parsed = Number(rawValue);
      if (rawValue.trim() === '' || Number.isNaN(parsed)) {
        throw new ReadinessError(`invalid float for ${flag}: ${rawValue}`);
      }
      args[FLOAT_FLAGS.get(flag)] = parsed;
    } else if (INT_FLAGS.has(flag)) {
      if (!/^[+-]?\d+$/.test(rawValue.trim())) {
        throw new ReadinessError(`invalid integer for ${flag}: ${rawValue}`);
      }
      args[INT_FLAGS.get(flag)] = Number.parseInt(rawValue, 10);
    } else {
      throw new ReadinessError(`unrecognized argument: ${flag}`);
    }
  }
  if (!args.output || !args.sourceCommit || !args.binarySha256) {
    throw new ReadinessError('--output, --source-commit, and --binary-sha256 are required');
  }
  return args;
}

export function main(
  argv = process.argv.slice(2),
  {stdout = process.stdout, stderr = process.stderr} = {},
) {
  let receipt;
  let outputPath;
  try {
    const args = parseArgs(argv);
    outputPath = args.output;
    const policy = new ReadinessPolicy({
      maximumWaitSeconds: args.maximumWaitSeconds,
      sampleIntervalSeconds: args.sampleIntervalSeconds,
      requiredConsecutiveSamples: args.requiredConsecutiveSamples,
      maximumCpuCapacityFraction: args.maximumCpuCapacityFraction,
      maximumLoadPerProcessor: args.maximumLoadPerProcessor,
      maximumInterferenceCpuPercent: args.maximumInterferenceCpuPercent,
      calibrationSampleCount: args.calibrationSampleCount,
      calibrationBytesPerSample: args.calibrationBytesPerSample,
      maximumCalibrationWallMilliseconds: args.maximumCalibrationWallMilliseconds,
      maximumCalibrationCpuMilliseconds: args.maximumCalibrationCpuMilliseconds,
      maximumCalibrationDispersionRatio: args.maximumCalibrationDispersionRatio,
    });
    let workspace;
    try {
      workspace = mkdtempSync(join(tmpdir(), 'portavoz-perf-thermal-'));
    } catch (error) {
      throw new ReadinessError('thermal probe workspace unavailable', {cause: error});
    }
    try {
      const thermalProbe = buildThermalProbe(workspace);
      const probe = new SystemProbe({thermalProbe});
      receipt = waitForReadiness({
        policy,
        sourceCommit: args.sourceCommit,
        binarySha256: args.binarySha256,
        sampler: () => probe.sample(),
        calibrator: () => sampleThroughputCalibration(policy),
      });
    } finally {
      rmSync(workspace, {recursive: true, force: true});
    }
    writePrivateJson(outputPath, receipt);
  } catch (error) {
    if (error instanceof ReadinessError) {
      stderr.write(`performance host readiness error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
  if (receipt.outcome !== 'ready') {
    stderr.write(
      'performance host readiness blocked: the bounded predicate did not settle\n',
    );
    return 1;
  }
  stdout.write(`Performance host readiness passed: ${outputPath}\n`);
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
