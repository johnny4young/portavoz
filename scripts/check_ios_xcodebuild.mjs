#!/usr/bin/env node
// Verify that Xcode's default-trait iOS Simulator build compiles IntelligenceKit
// without pulling MLX or swift-transformers into the iOS dependency graph (D727).

import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, readdirSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const THIS_FILE = fileURLToPath(import.meta.url);
export const REPO_ROOT = resolve(dirname(THIS_FILE), '..');

const MLX_PRODUCTS = Object.freeze(['MLXLLM', 'MLXLMCommon', 'MLXHuggingFace', 'Transformers']);
const FORBIDDEN_IOS_BUILD_PRODUCTS = Object.freeze([
  'MLX.o',
  'MLX.swiftmodule',
  'MLXLLM.o',
  'MLXLLM.swiftmodule',
  'MLXLMCommon.o',
  'MLXLMCommon.swiftmodule',
  'MLXHuggingFace.o',
  'MLXHuggingFace.swiftmodule',
]);

export function verifyManifestAndSourceGuards(root = REPO_ROOT) {
  const manifest = readFileSync(join(root, 'Package.swift'), 'utf8');
  const provider = readFileSync(join(root, 'Sources/IntelligenceKit/MLXSummaryProvider.swift'), 'utf8');
  const errors = [];

  if (!manifest.includes('.default(enabledTraits: ["EmbeddedMLX"])')) {
    errors.push('Package.swift must keep EmbeddedMLX enabled by default for macOS');
  }
  for (const product of MLX_PRODUCTS) {
    const pattern = new RegExp(
      `\\.product\\(name:\\s*"${product}"[^\\n]*condition:\\s*\\.when\\(platforms:\\s*\\[\\.macOS\\],\\s*traits:\\s*\\["EmbeddedMLX"\\]\\)\\)`,
    );
    if (!pattern.test(manifest)) {
      errors.push(`Package.swift must scope ${product} to .when(platforms: [.macOS], traits: ["EmbeddedMLX"])`);
    }
  }
  if (!provider.includes('#if EmbeddedMLX && os(macOS)')) {
    errors.push('MLXSummaryProvider.swift must gate MLX imports behind #if EmbeddedMLX && os(macOS)');
  }
  if (!provider.includes('#if !(EmbeddedMLX && os(macOS))')) {
    errors.push('MLXSummaryProvider.swift must gate its stub runtime behind #if !(EmbeddedMLX && os(macOS))');
  }
  return errors;
}

export function findForbiddenMLXArtifacts(derivedDataPath) {
  const buildDir = join(derivedDataPath, 'Build');
  if (!existsSync(buildDir)) return [];
  const matches = [];
  const forbidden = new Set(FORBIDDEN_IOS_BUILD_PRODUCTS);
  const stack = [buildDir];
  while (stack.length > 0) {
    const dir = stack.pop();
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = join(dir, entry.name);
      if (forbidden.has(entry.name)) {
        matches.push(full);
      } else if (entry.isDirectory()) {
        stack.push(full);
      }
    }
  }
  return matches.sort();
}

export function buildXcodeArgs({ derivedDataPath, scheme = 'IntelligenceKit' }) {
  return [
    'build',
    '-scheme', scheme,
    '-destination', 'generic/platform=iOS Simulator',
    '-derivedDataPath', derivedDataPath,
    '-skipPackagePluginValidation',
    '-onlyUsePackageVersionsFromResolvedFile',
    'CODE_SIGNING_ALLOWED=NO',
  ];
}

export function runVerifyBuild({
  root = REPO_ROOT,
  derivedDataPath = join(root, '.build/ios-xcodebuild-default-traits'),
  exec = spawnSync,
} = {}) {
  const guardErrors = verifyManifestAndSourceGuards(root);
  if (guardErrors.length > 0) {
    return { ok: false, errors: guardErrors };
  }
  mkdirSync(derivedDataPath, { recursive: true });
  const args = buildXcodeArgs({ derivedDataPath });
  const result = exec('xcodebuild', args, {
    cwd: root,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  if (result.status !== 0) {
    const detail = [result.stderr, result.stdout].filter(Boolean).join('\n').trim().slice(-2000);
    return { ok: false, errors: [`xcodebuild failed with exit ${result.status}:\n${detail}`] };
  }
  const forbidden = findForbiddenMLXArtifacts(derivedDataPath);
  if (forbidden.length > 0) {
    return {
      ok: false,
      errors: [`MLX artifacts leaked into iOS Simulator build:\n${forbidden.join('\n')}`],
    };
  }
  return { ok: true, errors: [] };
}

export function main(argv = process.argv.slice(2), options = {}) {
  const root = options.root ?? REPO_ROOT;
  const stdout = options.stdout ?? process.stdout;
  const stderr = options.stderr ?? process.stderr;
  const verifyBuild = argv.includes('--verify-build');
  const unknown = argv.filter((arg) => arg !== '--verify-build' && !arg.startsWith('--derived-data='));
  if (unknown.length > 0) {
    stderr.write(`Usage: check_ios_xcodebuild.mjs [--verify-build] [--derived-data=<path>]\n`);
    return 2;
  }
  const derivedArg = argv.find((arg) => arg.startsWith('--derived-data='));
  const derivedDataPath = derivedArg
    ? resolve(root, derivedArg.slice('--derived-data='.length))
    : join(root, '.build/ios-xcodebuild-default-traits');

  const outcome = verifyBuild
    ? runVerifyBuild({ root, derivedDataPath, exec: options.exec })
    : { ok: true, errors: verifyManifestAndSourceGuards(root) };

  if (!outcome.ok || outcome.errors.length > 0) {
    for (const error of outcome.errors) {
      stderr.write(`${error}\n`);
    }
    return 1;
  }
  stdout.write(
    verifyBuild
      ? 'iOS default-traits xcodebuild check passed (IntelligenceKit built with zero MLX artifacts).\n'
      : 'iOS MLX platform-gating manifest and source guards passed.\n',
  );
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === THIS_FILE) {
  process.exitCode = main();
}
