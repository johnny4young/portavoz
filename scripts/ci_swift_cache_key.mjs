#!/usr/bin/env node
// Identify compatible CI SwiftPM build state; never identify passing tests.

import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {readFileSync, realpathSync, statSync} from 'node:fs';
import {machine as osMachine} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
export const LANES = Object.freeze(['build-and-test', 'ios-portability']);
export const ALL_LANES = Object.freeze([...LANES, 'ui-mlx']);

// Compiled state depends on these, not on how a workflow is written. Tooling tests
// tie the flags to the workflows; bump the version when what a seed holds changes.
export const BUILD_CONTRACT = Object.freeze({
  version: 2,
  flags: Object.freeze([
    '--disable-default-traits',
    '--only-use-versions-from-resolved-file',
    '-Xswiftc',
    '-warnings-as-errors',
  ]),
});

export const IOS_BUILD_CONTRACT = Object.freeze({
  version: 2,
  flags: Object.freeze([
    '--disable-default-traits',
    '--only-use-versions-from-resolved-file',
  ]),
  triple: 'arm64-apple-ios26.0-simulator',
  targets: Object.freeze([
    'PortavozCore',
    'PlatformKit',
    'AudioCaptureKit',
    'StorageKit',
    'ApplicationKit',
    'IntegrationsKit',
    'PortavozDesignKit',
    'PortavozFeatureKit',
  ]),
});

export const UI_MLX_BUILD_CONTRACT = Object.freeze({
  version: 1,
  flags: Object.freeze([
    '--only-use-versions-from-resolved-file',
    '-Xswiftc',
    '-warnings-as-errors',
  ]),
  traits: 'default',
});

// A moved dependency restores within the same toolchain and recompiles what moved.
export const GRAPH_INPUTS = Object.freeze(['Package.swift', 'Package.resolved']);

export const COMMANDS = Object.freeze([
  Object.freeze(['sw_vers', '-productVersion']),
  Object.freeze(['sw_vers', '-buildVersion']),
  Object.freeze(['xcodebuild', '-version']),
  Object.freeze(['xcrun', 'swift', '--version']),
  Object.freeze(['xcrun', '--sdk', 'macosx', '--show-sdk-path']),
  Object.freeze(['xcrun', '--sdk', 'macosx', '--show-sdk-build-version']),
]);

export const IOS_COMMANDS = Object.freeze([
  ...COMMANDS,
  Object.freeze(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path']),
  Object.freeze(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-build-version']),
]);

function canonicalJson(value) {
  if (Array.isArray(value)) {
    return `[${value.map(canonicalJson).join(',')}]`;
  }
  if (value !== null && typeof value === 'object') {
    const keys = Object.keys(value).sort();
    return `{${keys.map(key => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(',')}}`;
  }
  return JSON.stringify(value);
}

export function commandOutput(command, exec = execFileSync) {
  const stdout = exec(command[0], command.slice(1), {
    encoding: 'utf8',
    timeout: 30_000,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  const value = String(stdout ?? '').trim();
  if (!value) {
    throw new Error(`Empty cache identity from ${command[0]}`);
  }
  return value;
}

function isDirectory(path) {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

export function cachePrefix(root, lane, options = {}) {
  const {
    env = process.env,
    runCommand = commandOutput,
    machine = osMachine,
    realpath = realpathSync,
    buildContract = BUILD_CONTRACT,
    iosBuildContract = IOS_BUILD_CONTRACT,
    uiMlxBuildContract = UI_MLX_BUILD_CONTRACT,
  } = options;
  if (!ALL_LANES.includes(lane)) {
    throw new Error('Unknown Swift test lane');
  }
  const developer = env.DEVELOPER_DIR || '';
  if (!developer || !isDirectory(developer)) {
    throw new Error('DEVELOPER_DIR must identify an installed Xcode');
  }
  const contract = lane === 'ios-portability'
    ? iosBuildContract
    : lane === 'ui-mlx'
      ? uiMlxBuildContract
      : buildContract;
  const commands = lane === 'ios-portability' ? IOS_COMMANDS : COMMANDS;
  // ImageVersion is intentionally omitted: GitHub rolls runner image patches with the
  // exact same macOS build, Xcode, Swift and SDK, and `tools` already pins all of them.
  const identity = {
    schema: 3,
    lane,
    contract,
    workspace: realpath(root),
    developer: realpath(developer),
    architecture: machine(),
    runnerImage: env.ImageOS || '',
    tools: commands.map(command => runCommand(command)),
  };
  const digest = createHash('sha256').update(canonicalJson(identity)).digest('hex');
  return `swift-build-v3-${lane}-${digest}-`;
}

export function graphDigest(root) {
  const graph = createHash('sha256');
  for (const name of GRAPH_INPUTS) {
    graph.update(name);
    graph.update('\0');
    graph.update(readFileSync(join(root, name)));
    graph.update('\0');
  }
  return graph.digest('hex').slice(0, 16);
}

export function graphPrefix(root, lane, options = {}) {
  return `${cachePrefix(root, lane, options)}${graphDigest(root)}-`;
}

export function checkedCommit(commit) {
  if (typeof commit !== 'string' || !/^[0-9a-f]{40}$/.test(commit)) {
    throw new Error('The cache commit must be a full lowercase SHA-1');
  }
  return commit;
}

export function cacheKey(root, lane, commit, options = {}) {
  // One seed per main commit keeps first-party state current. A restore prefers
  // the newest seed of its graph, then any seed of its toolchain and flags.
  return graphPrefix(root, lane, options) + checkedCommit(commit);
}

export function cleanCacheKey(root, lane, commit, options = {}) {
  // Seeds are immutable, so the clean seed cannot replace the same commit's main seed.
  return `${graphPrefix(root, lane, options)}clean-${checkedCommit(commit)}`;
}

function parseArgs(argv) {
  const parsed = {};
  for (let i = 0; i < argv.length; i += 2) {
    const flag = argv[i];
    const value = argv[i + 1];
    if (!['--lane', '--commit'].includes(flag) || value === undefined || flag in parsed) {
      throw new Error('Usage: ci_swift_cache_key.mjs --lane <lane> --commit <sha>');
    }
    parsed[flag] = value;
  }
  if (!parsed['--lane'] || !parsed['--commit']) {
    throw new Error('Missing required --lane or --commit');
  }
  if (!ALL_LANES.includes(parsed['--lane'])) {
    throw new Error(`Unknown lane: ${parsed['--lane']}`);
  }
  return {lane: parsed['--lane'], commit: parsed['--commit']};
}

export function main(argv = process.argv.slice(2), options = {}) {
  const {
    root = ROOT,
    stdout = process.stdout,
    stderr = process.stderr,
    prefixOf = cachePrefix,
    digestOf = graphDigest,
    ...rest
  } = options;
  try {
    const {lane, commit} = parseArgs(argv);
    // The tool commands behind the prefix take seconds on a hosted runner.
    const prefix = prefixOf(root, lane, rest);
    const graph = `${prefix}${digestOf(root)}-`;
    const checked = checkedCommit(commit);
    stdout.write(`prefix=${prefix}\ngraph_prefix=${graph}\nkey=${graph}${checked}\nclean_key=${graph}clean-${checked}\n`);
    return 0;
  } catch (error) {
    stderr.write(`Cannot identify Swift build cache: ${error?.message ?? error}\n`);
    return 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
