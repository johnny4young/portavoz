#!/usr/bin/env node
// Verify that Xcode's default-trait iOS Simulator build compiles IntelligenceKit
// without pulling MLX or swift-transformers into the iOS dependency graph (D727).

import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const THIS_FILE = fileURLToPath(import.meta.url);
export const REPO_ROOT = resolve(dirname(THIS_FILE), '..');

const MLX_PRODUCTS = Object.freeze(['MLXLLM', 'MLXLMCommon', 'MLXHuggingFace', 'Transformers']);
const MLX_PACKAGES = Object.freeze(['mlx-swift-lm', 'swift-transformers']);
const FORBIDDEN_IOS_BUILD_PRODUCTS = Object.freeze([
  'Cmlx.o',
  'Hub.o',
  'Hub.swiftmodule',
  'MLX.o',
  'MLX.swiftmodule',
  'MLXLLM.o',
  'MLXLLM.swiftmodule',
  'MLXLMCommon.o',
  'MLXLMCommon.swiftmodule',
  'MLXHuggingFace.o',
  'MLXHuggingFace.swiftmodule',
  'Tokenizers.o',
  'Tokenizers.swiftmodule',
  'Transformers.o',
  'Transformers.swiftmodule',
  'mlx-swift_Cmlx.bundle',
]);
const EXPECTED_TARGET_ARTIFACTS = Object.freeze(['IntelligenceKit.swiftmodule', 'IntelligenceKit.o']);

function extractProductCalls(manifest) {
  const calls = [];
  let index = 0;
  while ((index = manifest.indexOf('.product(', index)) !== -1) {
    let depth = 0;
    let end = index + '.product'.length;
    let inString = false;
    let escaped = false;
    for (; end < manifest.length; end += 1) {
      const ch = manifest[end];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch === '\\') {
          escaped = true;
        } else if (ch === '"') {
          inString = false;
        }
        continue;
      }
      if (ch === '"') {
        inString = true;
      } else if (ch === '(') {
        depth += 1;
      } else if (ch === ')') {
        depth -= 1;
        if (depth === 0) {
          calls.push(manifest.slice(index, end + 1));
          index = end + 1;
          break;
        }
      }
    }
    if (depth !== 0) break;
  }
  return calls;
}

export function verifyManifestAndSourceGuards(root = REPO_ROOT) {
  const manifest = readFileSync(join(root, 'Package.swift'), 'utf8');
  const provider = readFileSync(join(root, 'Sources/IntelligenceKit/MLXSummaryProvider.swift'), 'utf8');
  const errors = [];

  if (!manifest.includes('.default(enabledTraits: ["EmbeddedMLX"])')) {
    errors.push('Package.swift must keep EmbeddedMLX enabled by default for macOS');
  }
  const macOSCondition = /condition:\s*\.when\(\s*platforms:\s*\[\s*\.macOS\s*\],\s*traits:\s*\[\s*"EmbeddedMLX"\s*\]\s*\)/s;
  const productCalls = extractProductCalls(manifest);
  const seenRequired = new Set();

  for (const call of productCalls) {
    const nameMatch = /name:\s*"([^"]+)"/.exec(call);
    const packageMatch = /package:\s*"([^"]+)"/.exec(call);
    const productName = nameMatch?.[1] ?? null;
    const packageName = packageMatch?.[1] ?? null;
    const isMLXProduct = productName !== null && MLX_PRODUCTS.includes(productName);
    const isMLXPackage = packageName !== null && MLX_PACKAGES.includes(packageName);
    if (!isMLXProduct && !isMLXPackage) continue;

    if (!macOSCondition.test(call)) {
      errors.push(
        `Package.swift must scope ${productName ?? packageName} to .when(platforms: [.macOS], traits: ["EmbeddedMLX"])`,
      );
    } else if (isMLXProduct) {
      seenRequired.add(productName);
    }
  }
  for (const product of MLX_PRODUCTS) {
    if (!seenRequired.has(product)) {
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

function walkBuildDirectory(buildDir, visitor) {
  if (!existsSync(buildDir)) return;
  const stack = [buildDir];
  while (stack.length > 0) {
    const dir = stack.pop();
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = join(dir, entry.name);
      const recurse = visitor(entry, full);
      if (recurse && entry.isDirectory()) {
        stack.push(full);
      }
    }
  }
}

export function findForbiddenMLXArtifacts(derivedDataPath) {
  const buildDir = join(derivedDataPath, 'Build');
  const matches = [];
  const forbidden = new Set(FORBIDDEN_IOS_BUILD_PRODUCTS);
  walkBuildDirectory(buildDir, (entry, full) => {
    if (forbidden.has(entry.name)) {
      matches.push(full);
      return false;
    }
    return true;
  });
  return matches.sort();
}

export function hasExpectedTargetArtifact(derivedDataPath, expectedNames = EXPECTED_TARGET_ARTIFACTS) {
  const productsDir = join(derivedDataPath, 'Build/Products');
  const expected = new Set(expectedNames);
  let found = false;
  walkBuildDirectory(productsDir, (entry) => {
    if (expected.has(entry.name)) {
      found = true;
      return false;
    }
    return !found;
  });
  return found;
}

function escapeXmlAttribute(value) {
  return value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
}

function createPackageWorkspace(root, derivedDataPath) {
  const workspacePath = join(derivedDataPath, 'PackageOnly.xcworkspace');
  mkdirSync(workspacePath, { recursive: true });
  const contents = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<Workspace version = "1.0">',
    `   <FileRef location = "absolute:${escapeXmlAttribute(resolve(root))}">`,
    '   </FileRef>',
    '</Workspace>',
    '',
  ].join('\n');
  writeFileSync(join(workspacePath, 'contents.xcworkspacedata'), contents, 'utf8');
  return workspacePath;
}

export function buildXcodeArgs({ derivedDataPath, workspacePath, scheme = 'IntelligenceKit' }) {
  const args = ['build'];
  if (workspacePath) {
    args.push('-workspace', workspacePath);
  }
  args.push(
    '-scheme', scheme,
    '-destination', 'generic/platform=iOS Simulator',
    '-derivedDataPath', derivedDataPath,
    '-skipPackagePluginValidation',
    '-onlyUsePackageVersionsFromResolvedFile',
    'CODE_SIGNING_ALLOWED=NO',
  );
  return args;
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
  // Clear prior build products so fixed leaks cannot linger while keeping SourcePackages cached.
  rmSync(join(derivedDataPath, 'Build'), { recursive: true, force: true });
  const workspacePath = createPackageWorkspace(root, derivedDataPath);
  try {
    const args = buildXcodeArgs({ derivedDataPath, workspacePath });
    const result = exec('xcodebuild', args, {
      cwd: root,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    if (result.status !== 0) {
      const detail = [result.error?.message, result.stderr, result.stdout]
        .filter(Boolean)
        .join('\n')
        .trim()
        .slice(-2000);
      return { ok: false, errors: [`xcodebuild failed with exit ${result.status}:\n${detail}`] };
    }
    if (!hasExpectedTargetArtifact(derivedDataPath)) {
      return {
        ok: false,
        errors: ['xcodebuild exited 0 without producing IntelligenceKit iOS Simulator build products'],
      };
    }
    const forbidden = findForbiddenMLXArtifacts(derivedDataPath);
    if (forbidden.length > 0) {
      return {
        ok: false,
        errors: [`MLX artifacts leaked into iOS Simulator build:\n${forbidden.join('\n')}`],
      };
    }
    return { ok: true, errors: [] };
  } finally {
    rmSync(workspacePath, { recursive: true, force: true });
  }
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
