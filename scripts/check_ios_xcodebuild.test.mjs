import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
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

test('real repository passes MLX platform-gating manifest and source checks', () => {
  assert.deepEqual(verifyManifestAndSourceGuards(REPO_ROOT), []);
});

test('rejects unguarded MLX dependencies or provider guards', () => withTempFixture((dir) => {
  writeFileSync(
    join(dir, 'Package.swift'),
    '.default(enabledTraits: ["EmbeddedMLX"])\n.product(name: "MLXLLM", package: "mlx-swift-lm", condition: .when(traits: ["EmbeddedMLX"]))\n',
  );
  writeFileSync(
    join(dir, 'Sources/IntelligenceKit/MLXSummaryProvider.swift'),
    '#if EmbeddedMLX\n#endif\n#if !EmbeddedMLX\n#endif\n',
  );
  const errors = verifyManifestAndSourceGuards(dir);
  assert.ok(errors.some((e) => e.includes('MLXLLM')));
  assert.ok(errors.some((e) => e.includes('#if EmbeddedMLX && os(macOS)')));
  assert.ok(errors.some((e) => e.includes('#if !(EmbeddedMLX && os(macOS))')));
}));

test('buildXcodeArgs keeps default traits, pins Package.resolved, and targets generic iOS Simulator', () => {
  const args = buildXcodeArgs({ derivedDataPath: '/tmp/dd' });
  assert.ok(args.includes('-scheme'));
  assert.ok(args.includes('IntelligenceKit'));
  assert.ok(args.includes('generic/platform=iOS Simulator'));
  assert.ok(args.includes('-onlyUsePackageVersionsFromResolvedFile'));
  assert.ok(!args.includes('--disable-default-traits'));
});

test('findForbiddenMLXArtifacts flags MLX modules while allowing MLXSummaryProvider.o', () => withTempFixture((dir) => {
  const products = join(dir, 'Build/Products/Debug-iphonesimulator');
  mkdirSync(products, { recursive: true });
  writeFileSync(join(products, 'MLXSummaryProvider.o'), '');
  assert.deepEqual(findForbiddenMLXArtifacts(dir), []);

  const leaked = join(products, 'MLXLLM.swiftmodule');
  mkdirSync(leaked, { recursive: true });
  assert.deepEqual(findForbiddenMLXArtifacts(dir), [leaked]);
}));

test('runVerifyBuild fails closed when xcodebuild fails or MLX artifacts appear', () => withTempFixture((dir) => {
  const manifest = '.default(enabledTraits: ["EmbeddedMLX"])\n'
    + ['MLXLLM', 'MLXLMCommon', 'MLXHuggingFace', 'Transformers']
      .map((name) => `.product(name: "${name}", package: "p", condition: .when(platforms: [.macOS], traits: ["EmbeddedMLX"]))`)
      .join('\n');
  writeFileSync(join(dir, 'Package.swift'), manifest);
  writeFileSync(
    join(dir, 'Sources/IntelligenceKit/MLXSummaryProvider.swift'),
    '#if EmbeddedMLX && os(macOS)\n#endif\n#if !(EmbeddedMLX && os(macOS))\n#endif\n',
  );
  const dd = join(dir, 'dd');

  const failed = runVerifyBuild({
    root: dir,
    derivedDataPath: dd,
    exec: () => ({ status: 65, stdout: '', stderr: 'compile failed' }),
  });
  assert.equal(failed.ok, false);
  assert.match(failed.errors[0], /exit 65/);

  const passed = runVerifyBuild({
    root: dir,
    derivedDataPath: dd,
    exec: () => ({ status: 0, stdout: '** BUILD SUCCEEDED **', stderr: '' }),
  });
  assert.equal(passed.ok, true);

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
