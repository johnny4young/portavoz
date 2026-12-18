import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  utimesSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {
  STALE_TMP_MS,
  main,
  mlxMetallibKey,
  pruneNamespace,
} from './ci_local_cache.mjs';

const hasZstd = spawnSync('which', ['zstd'], {stdio: 'ignore'}).status === 0;

function withDir(prefix, fn) {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function runMain(argv, options = {}) {
  let out = '';
  let err = '';
  const code = main(argv, {
    ...options,
    stdout: {write(chunk) { out += chunk; }},
    stderr: {write(chunk) { err += chunk; }},
  });
  return {code, out, err};
}

function parseOutput(path) {
  const entries = {};
  for (const line of readFileSync(path, 'utf8').trim().split('\n').filter(Boolean)) {
    const idx = line.indexOf('=');
    entries[line.slice(0, idx)] = line.slice(idx + 1);
  }
  return entries;
}

test('absent cache root degrades cleanly without failing restore or save', () => withDir('local-cache-missing-', dir => {
  const absent = join(dir, 'not-mounted');
  const outRestore = join(dir, 'restore.out');
  const outSave = join(dir, 'save.out');
  const target = join(dir, 'target');
  const src = join(dir, 'src');
  mkdirSync(src);
  writeFileSync(join(src, 'a.txt'), 'hello');

  const r = runMain(['restore-dir', '--root', absent, '--namespace', 'swift-build', '--key', 'k1', '--target', target, '--github-output', outRestore]);
  assert.equal(r.code, 0);
  assert.deepEqual(parseOutput(outRestore), {'cache-hit': 'false', 'cache-matched-key': ''});
  assert.equal(existsSync(target), false);

  const s = runMain(['save-dir', '--root', absent, '--namespace', 'swift-build', '--key', 'k1', '--source', src, '--github-output', outSave]);
  assert.equal(s.code, 0);
  assert.deepEqual(parseOutput(outSave), {saved: 'false'});
}));

test('save-file and restore-file copy atomically, prune old entries, and ignore active temps', () => withDir('local-cache-file-', dir => {
  const root = join(dir, 'cache');
  mkdirSync(root);
  const src1 = join(dir, 'run1.bin');
  const src2 = join(dir, 'run2.bin');
  const src3 = join(dir, 'run3.bin');
  writeFileSync(src1, 'one');
  writeFileSync(src2, 'two');
  writeFileSync(src3, 'three');

  const nsDir = join(root, 'portavoz', 'nightly-ui-products');
  const out1 = join(dir, 'o1');
  assert.equal(runMain(['save-file', '--root', root, '--namespace', 'nightly-ui-products', '--key', '1001.tar.zst', '--source', src1, '--keep', '2', '--github-output', out1]).code, 0);
  assert.deepEqual(parseOutput(out1), {saved: 'true'});

  // Age run1 and add run2 + run3 so run1 is pruned while run2 and run3 remain.
  const t1 = new Date(Date.now() - 30_000);
  const t2 = new Date(Date.now() - 10_000);
  utimesSync(join(nsDir, '1001.tar.zst'), t1, t1);
  assert.equal(runMain(['save-file', '--root', root, '--namespace', 'nightly-ui-products', '--key', '1002.tar.zst', '--source', src2, '--keep', '2']).code, 0);
  utimesSync(join(nsDir, '1002.tar.zst'), t2, t2);
  assert.equal(runMain(['save-file', '--root', root, '--namespace', 'nightly-ui-products', '--key', '1003.tar.zst', '--source', src3, '--keep', '2']).code, 0);

  assert.deepEqual(readdirSync(nsDir).sort(), ['1002.tar.zst', '1003.tar.zst']);

  const restored = join(dir, 'restored', 'products.tar.zst');
  const outRestore = join(dir, 'or');
  assert.equal(runMain(['restore-file', '--root', root, '--namespace', 'nightly-ui-products', '--key', '1003.tar.zst', '--target', restored, '--github-output', outRestore]).code, 0);
  assert.deepEqual(parseOutput(outRestore), {'cache-hit': 'true', 'cache-matched-key': '1003.tar.zst'});
  assert.equal(readFileSync(restored, 'utf8'), 'three');
}));

test('save-dir and restore-dir round-trip exact and ordered prefix matches and heal corrupt archives', {skip: !hasZstd}, () => withDir('local-cache-dir-', dir => {
  const root = join(dir, 'cache');
  mkdirSync(root);
  const srcA = join(dir, 'src-a');
  const srcB = join(dir, 'src-b');
  mkdirSync(join(srcA, 'nested'), {recursive: true});
  mkdirSync(join(srcB, 'nested'), {recursive: true});
  writeFileSync(join(srcA, 'nested', 'stamp.txt'), 'old-graph');
  writeFileSync(join(srcB, 'nested', 'stamp.txt'), 'same-graph');

  assert.equal(runMain(['save-dir', '--root', root, '--namespace', 'swift-build', '--key', 'p1-g1-aaa', '--source', srcA, '--keep', '3']).code, 0);
  const nsDir = join(root, 'portavoz', 'swift-build');
  const older = new Date(Date.now() - 20_000);
  utimesSync(join(nsDir, 'p1-g1-aaa.tar.zst'), older, older);
  assert.equal(runMain(['save-dir', '--root', root, '--namespace', 'swift-build', '--key', 'p1-g2-bbb', '--source', srcB, '--keep', '3']).code, 0);

  // Prefix restore prefers graph prefix before broader toolchain prefix.
  const target1 = join(dir, 'out-1');
  const gh1 = join(dir, 'gh-1');
  const r1 = runMain([
    'restore-dir', '--root', root, '--namespace', 'swift-build',
    '--key', 'p1-g1-ccc',
    '--restore-key', 'p1-g1-',
    '--restore-key', 'p1-',
    '--target', target1,
    '--github-output', gh1,
  ]);
  assert.equal(r1.code, 0);
  assert.deepEqual(parseOutput(gh1), {'cache-hit': 'false', 'cache-matched-key': 'p1-g1-aaa'});
  assert.equal(readFileSync(join(target1, 'nested', 'stamp.txt'), 'utf8'), 'old-graph');

  // Exact match sets cache-hit=true.
  const target2 = join(dir, 'out-2');
  const gh2 = join(dir, 'gh-2');
  const r2 = runMain([
    'restore-dir', '--root', root, '--namespace', 'swift-build',
    '--key', 'p1-g2-bbb',
    '--restore-key', 'p1-g2-',
    '--target', target2,
    '--github-output', gh2,
  ]);
  assert.equal(r2.code, 0);
  assert.deepEqual(parseOutput(gh2), {'cache-hit': 'true', 'cache-matched-key': 'p1-g2-bbb'});
  assert.equal(readFileSync(join(target2, 'nested', 'stamp.txt'), 'utf8'), 'same-graph');

  // Corrupt archive warns, cleans partial target, and returns cache-hit=false cleanly.
  writeFileSync(join(nsDir, 'p1-g2-corrupt.tar.zst'), 'not-zstd');
  const target3 = join(dir, 'out-3');
  const gh3 = join(dir, 'gh-3');
  const r3 = runMain([
    'restore-dir', '--root', root, '--namespace', 'swift-build',
    '--key', 'p1-g2-corrupt',
    '--target', target3,
    '--github-output', gh3,
  ]);
  assert.equal(r3.code, 0);
  assert.match(r3.err, /::warning::Local cache restore failed/);
  assert.deepEqual(parseOutput(gh3), {'cache-hit': 'false', 'cache-matched-key': ''});
  assert.equal(existsSync(target3), false);
}));

test('pruneNamespace removes stale temp files while keeping active sibling temps', () => withDir('local-cache-prune-', dir => {
  const stale = join(dir, '.k1.tar.zst.tmp.1.aaaa');
  const fresh = join(dir, '.k2.tar.zst.tmp.2.bbbb');
  writeFileSync(stale, 'x');
  writeFileSync(fresh, 'y');
  const now = Date.now();
  const oldTime = new Date(now - STALE_TMP_MS - 60_000);
  utimesSync(stale, oldTime, oldTime);

  pruneNamespace(dir, {keep: 2, suffix: '.tar.zst', nowMs: now});
  assert.equal(existsSync(stale), false);
  assert.equal(existsSync(fresh), true);
}));

test('mlxMetallibKey binds Xcode build and mlx-swift revision and fails closed', () => withDir('local-cache-mlx-', dir => {
  const rev = '1234567890abcdef1234567890abcdef12345678';
  writeFileSync(join(dir, 'Package.resolved'), JSON.stringify({
    pins: [{identity: 'mlx-swift', state: {revision: rev, version: '0.33.0'}}],
  }));
  const fakeExec = () => 'Xcode 26.6\nBuild version 17G60\n';
  assert.equal(mlxMetallibKey(dir, {exec: fakeExec}), 'mlx-metallib-v1-xcode-26.6-17G60-1234567890ab');

  const out = join(dir, 'mlx.out');
  const res = runMain(['mlx-key', '--repo-root', dir, '--github-output', out], {exec: fakeExec});
  assert.equal(res.code, 0);
  assert.deepEqual(parseOutput(out), {key: 'mlx-metallib-v1-xcode-26.6-17G60-1234567890ab'});

  assert.throws(() => mlxMetallibKey(dir, {exec: () => 'unexpected'}), /Unexpected xcodebuild/);
  writeFileSync(join(dir, 'Package.resolved'), JSON.stringify({pins: []}));
  assert.throws(() => mlxMetallibKey(dir, {exec: fakeExec}), /mlx-swift revision/);
}));

test('unsafe tokens and invalid flags fail closed with exit 64', () => {
  for (const argv of [
    [],
    ['unknown'],
    ['restore-dir', '--namespace', '../escape', '--key', 'k', '--target', '/tmp/x'],
    ['save-dir', '--namespace', 'ok', '--key', 'a/b', '--source', '/tmp/x'],
    ['save-file', '--namespace', 'ok', '--key', 'k', '--source', '/tmp/x', '--keep', '0'],
  ]) {
    const res = runMain(argv);
    assert.equal(res.code, 64, JSON.stringify(argv));
  }
});
