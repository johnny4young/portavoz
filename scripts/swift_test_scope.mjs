#!/usr/bin/env node
// Select the Swift test classes a pull request can affect.
//
// A diff confined to documentation, the website, CI configuration or tooling cannot
// change compiled code, so it runs only the classes whose sources read the checkout.
// A diff confined to `Sources/portavoz-app/` or `Tests/PortavozAppTests/` (plus any
// contract-only paths) runs `PortavozAppTests` and the `PortavozKitTests` classes
// that read checkout files. Any other diff, or anything this policy cannot read,
// runs the complete suite.

import {execFileSync} from 'node:child_process';
import {readdirSync, readFileSync} from 'node:fs';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
export const TESTS = Object.freeze(['Tests/PortavozKitTests', 'Tests/PortavozAppTests']);
export const CONTRACT_ONLY_PREFIXES = Object.freeze(['docs/', 'site/', 'Tests/Tooling/', '.github/', 'scripts/']);
export const CONTRACT_ONLY_FILES = new Set(['LICENSE', 'Makefile']);
// Root prose/release-metadata files, Linux-only auxiliary workflows, and the
// website are owned by Linux repository hygiene and have zero Swift test
// readers (verified by swift_test_scope.test.mjs).
export const NO_SWIFT_REQUIRED_FILES = new Set([
  '.github/workflows/centinela-execute.yml',
  '.github/workflows/centinela.yml',
  '.github/workflows/ci-time-slo.yml',
  '.github/workflows/pages.yml',
  '.github/workflows/sequoia-smoke.yml',
  '.github/workflows/update-cask.yml',
  'AGENTS.md',
  'CHANGELOG.md',
  'CLAUDE.md',
  'CONTRIBUTING.md',
  'LICENSE',
  'README.md',
  'SECURITY.md',
]);
export const NO_SWIFT_REQUIRED_PREFIXES = Object.freeze(['site/']);
export const APP_ONLY_PREFIXES = Object.freeze(['Sources/portavoz-app/', 'Tests/PortavozAppTests/']);
// These decide how the Swift suite builds or runs, so changing one needs the whole suite.
export const RUNS_THE_SUITE = new Set([
  '.github/workflows/ci.yml',
  'scripts/apuntador_web_fixture.mjs',
  'scripts/ci_local_cache.mjs',
  'scripts/ci_swift_cache_key.mjs',
  'scripts/ci_swift_source_stamps.py',
  'scripts/run-swift-tests.sh',
  'scripts/run_xctest_pool.mjs',
  'scripts/swift_test_scope.mjs',
  'scripts/verify-ci-toolchain.sh',
  'scripts/xctest_class_seconds.json',
  'scripts/xctest_nightly_only.txt',
]);
// The `file: StaticString = #filePath, line: UInt = #line` pair only locates a failure;
// strip it before testing whether a source locates the checkout.
export const ASSERTION_FILE_PATH_PARAM = /\bfile:\s*StaticString\s*=\s*#filePath\s*,\s*line:\s*UInt\s*=\s*#line\b/g;
// A source that locates the checkout can read any tracked file.
export const READS_CHECKOUT = /#filePath|\brepoRoot\b|\brepositoryRoot\b|\bArchitectureDependencyTestCase\b/;
export const DECLARATION = /^\s*(?:@\w+\s+)*(?:final\s+)?(?:class|struct|extension)\s+(\w+)\b/gm;
export const MODULE = 'Portavoz(Kit|App)Tests';

function escapeRegex(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function walkSwiftFiles(dir, out = []) {
  for (const entry of readdirSync(dir, {withFileTypes: true})) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) {
      walkSwiftFiles(full, out);
    } else if (entry.isFile() && entry.name.endsWith('.swift')) {
      out.push(full);
    }
  }
  return out;
}

export function noSwiftRequired(path) {
  return NO_SWIFT_REQUIRED_FILES.has(path)
    || NO_SWIFT_REQUIRED_PREFIXES.some(prefix => path.startsWith(prefix));
}

export function swiftRequired(changed) {
  if (!changed || changed.length === 0 || changed.some(path => RUNS_THE_SUITE.has(path))) {
    return true;
  }
  return !changed.every(noSwiftRequired);
}

export function contractOnly(path) {
  if (RUNS_THE_SUITE.has(path)) {
    return false;
  }
  if (CONTRACT_ONLY_FILES.has(path) || CONTRACT_ONLY_PREFIXES.some(prefix => path.startsWith(prefix))) {
    return true;
  }
  return !path.includes('/') && path.endsWith('.md');
}

export function appOnly(path) {
  return contractOnly(path) || APP_ONLY_PREFIXES.some(prefix => path.startsWith(prefix));
}

export function readingClasses(root, targets = TESTS) {
  const names = new Set();
  const sources = [];
  for (const target of targets) {
    walkSwiftFiles(join(root, target), sources);
  }
  sources.sort();
  for (const source of sources) {
    const text = readFileSync(source, 'utf8');
    if (READS_CHECKOUT.test(text.replace(ASSERTION_FILE_PATH_PARAM, ''))) {
      for (const match of text.matchAll(DECLARATION)) {
        if (match[1].endsWith('Tests')) {
          names.add(match[1]);
        }
      }
    }
  }
  if (names.size === 0) {
    throw new Error('No Swift test reads the checkout; the scan is broken');
  }
  return [...names].sort();
}

export function selection(root, changed) {
  if (!changed || changed.length === 0) {
    return '';
  }
  if (changed.every(contractOnly)) {
    const alternatives = readingClasses(root).map(escapeRegex).join('|');
    return `^${MODULE}\\.(${alternatives})/`;
  }
  if (changed.every(appOnly)) {
    const alternatives = readingClasses(root, ['Tests/PortavozKitTests']).map(escapeRegex).join('|');
    return `^(PortavozAppTests\\.|PortavozKitTests\\.(${alternatives})/)`;
  }
  return '';
}

export function changedFiles(root, base, head) {
  const stdout = execFileSync('git', ['diff', '--name-only', '--no-renames', '-z', `${base}...${head}`], {
    cwd: root,
    encoding: 'utf8',
    timeout: 60_000,
    maxBuffer: 16 * 1024 * 1024,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  return stdout.split('\0').filter(Boolean);
}

function parseArgs(argv) {
  const parsed = {};
  for (let i = 0; i < argv.length; i += 2) {
    const flag = argv[i];
    const value = argv[i + 1];
    if (!['--base', '--head'].includes(flag) || value === undefined || flag in parsed) {
      throw new Error('Usage: swift_test_scope.mjs --base <sha> --head <sha>');
    }
    parsed[flag] = value;
  }
  if (!parsed['--base'] || !parsed['--head']) {
    throw new Error('Missing required --base or --head');
  }
  return {base: parsed['--base'], head: parsed['--head']};
}

export function main(argv = process.argv.slice(2), {root = ROOT, stdout = process.stdout, stderr = process.stderr} = {}) {
  const {base, head} = parseArgs(argv);
  let required = true;
  let selected = '';
  try {
    const changed = changedFiles(root, base, head);
    required = swiftRequired(changed);
    selected = required ? selection(root, changed) : '';
  } catch (error) {
    stderr.write(`Swift test scope failed closed: ${error?.message ?? error}\n`);
    required = true;
    selected = '';
  }
  stdout.write(`required=${required ? 'true' : 'false'}\nfilter=${selected}\n`);
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
