import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  REPO_ROOT,
  buildXcodeArgs,
  findForbiddenMLXArtifacts,
  main,
  runVerifyBuild,
  verifyManifestAndSourceGuards,
} from './check_ios_xcodebuild.mjs';

function withTempFixture(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'ios-xcodebuild-gate-'));
  try {
    mkdirSync(join(dir, 'Sources/IntelligenceKit'), { recursive: true });
    return fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function validManifest() {
  return '.default(enabledTraits: ["EmbeddedMLX"])\n'
    + ['MLXLLM', 'MLXLMCommon', 'MLXHuggingFace', 'Transformers']
      .map((name) => `.product(name: "${name}", package: "${name === 'Transformers' ? 'swift-transformers' : 'mlx-swift-lm'}", condition: .when(platforms: [.macOS], traits: ["EmbeddedMLX"]))`)
      .join('\n');
}

test('real repository passes MLX platform-gating manifest and source checks', () => {
  assert.deepEqual(verifyManifestAndSourceGuards(REPO_ROOT), []);
});

test('rejects unguarded MLX dependencies, duplicate unguarded target deps, or bad provider guards', () => withTempFixture((dir) => {
  writeFileSync(
    join(dir, 'Package.swift'),
    `${validManifest()}\n.product(name: "Transformers", package: "swift-transformers")\n`,
  );
  writeFileSync(
    join(dir, 'Sources/IntelligenceKit/MLXSummaryProvider.swift'),
    '#if EmbeddedMLX\n#endif\n#if !EmbeddedMLX\n#endif\n',
  );
  const errors = verifyManifestAndSourceGuards(dir);
  assert.ok(errors.some((e) => e.includes('Transformers')));
  assert.ok(errors.some((e) => e.includes('#if EmbeddedMLX && os(macOS)')));
  assert.ok(errors.some((e) => e.includes('#if !(EmbeddedMLX && os(macOS))')));
}));

test('buildXcodeArgs keeps default traits, pins Package.resolved, passes workspace, and targets iOS Simulator', () => {
  const args = buildXcodeArgs({ derivedDataPath: '/tmp/dd', workspacePath: '/tmp/dd/PackageOnly.xcworkspace' });
  assert.ok(args.includes('-workspace'));
  assert.ok(args.includes('/tmp/dd/PackageOnly.xcworkspace'));
  assert.ok(args.includes('-scheme'));
  assert.ok(args.includes('IntelligenceKit'));
  assert.ok(args.includes('generic/platform=iOS Simulator'));
  assert.ok(args.includes('-onlyUsePackageVersionsFromResolvedFile'));
  assert.ok(!args.includes('--disable-default-traits'));
});

test('findForbiddenMLXArtifacts flags MLX, Transformers, Tokenizers, and Cmlx while allowing MLXSummaryProvider.o', () => withTempFixture((dir) => {
  const products = join(dir, 'Build/Products/Debug-iphonesimulator');
  mkdirSync(products, { recursive: true });
  writeFileSync(join(products, 'MLXSummaryProvider.o'), '');
  assert.deepEqual(findForbiddenMLXArtifacts(dir), []);

  const leaked = [
    join(products, 'Cmlx.o'),
    join(products, 'MLXLLM.swiftmodule'),
    join(products, 'Tokenizers.o'),
    join(products, 'Transformers.swiftmodule'),
  ];
  writeFileSync(leaked[0], '');
  mkdirSync(leaked[1], { recursive: true });
  writeFileSync(leaked[2], '');
  mkdirSync(leaked[3], { recursive: true });
  assert.deepEqual(findForbiddenMLXArtifacts(dir), leaked.sort());
}));

test('runVerifyBuild isolates package workspace, clears stale Build, requires IntelligenceKit output, and reports spawn errors', () => withTempFixture((dir) => {
  writeFileSync(join(dir, 'Package.swift'), validManifest());
  writeFileSync(
    join(dir, 'Sources/IntelligenceKit/MLXSummaryProvider.swift'),
    '#if EmbeddedMLX && os(macOS)\n#endif\n#if !(EmbeddedMLX && os(macOS))\n#endif\n',
  );
  const dd = join(dir, 'dd');

  // Spawn error surfaces error message.
  const spawnFailed = runVerifyBuild({
    root: dir,
    derivedDataPath: dd,
    exec: () => ({ status: null, error: new Error('ENOENT xcodebuild'), stdout: '', stderr: '' }),
  });
  assert.equal(spawnFailed.ok, false);
  assert.match(spawnFailed.errors[0], /ENOENT xcodebuild/);

  // Non-zero exit fails closed.
  const failed = runVerifyBuild({
    root: dir,
    derivedDataPath: dd,
    exec: () => ({ status: 65, stdout: '', stderr: 'compile failed' }),
  });
  assert.equal(failed.ok, false);
  assert.match(failed.errors[0], /exit 65/);

  // Exit 0 without producing IntelligenceKit artifacts fails closed.
  const emptyBuild = runVerifyBuild({
    root: dir,
    derivedDataPath: dd,
    exec: () => ({ status: 0, stdout: '** BUILD SUCCEEDED **', stderr: '' }),
  });
  assert.equal(emptyBuild.ok, false);
  assert.match(emptyBuild.errors[0], /IntelligenceKit/);

  // Stale leaked artifact in Build/ is cleared before running xcodebuild; workspace exists during exec and is removed after.
  const staleDir = join(dd, 'Build/Products/Debug-iphonesimulator');
  mkdirSync(staleDir, { recursive: true });
  writeFileSync(join(staleDir, 'Transformers.o'), '');

  let observedWorkspace = null;
  const passed = runVerifyBuild({
    root: dir,
    derivedDataPath: dd,
    exec: (_cmd, args) => {
      const wsIndex = args.indexOf('-workspace');
      observedWorkspace = wsIndex >= 0 ? args[wsIndex + 1] : null;
      assert.ok(observedWorkspace && existsSync(observedWorkspace));
      assert.equal(existsSync(join(dd, 'Build')), false, 'stale Build/ must be cleaned before xcodebuild');
      mkdirSync(staleDir, { recursive: true });
      writeFileSync(join(staleDir, 'IntelligenceKit.swiftmodule'), '');
      return { status: 0, stdout: '** BUILD SUCCEEDED **', stderr: '' };
    },
  });
  assert.equal(passed.ok, true, passed.errors.join('\n'));
  assert.equal(existsSync(observedWorkspace), false, 'temporary workspace must be removed after run');

  let out = '';
  let err = '';
  const code = main([], {
    root: dir,
    stdout: { write(s) { out += s; } },
    stderr: { write(s) { err += s; } },
  });
  assert.equal(code, 0);
  assert.equal(err, '');
  assert.match(out, /passed/);
}));
