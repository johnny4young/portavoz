import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import {chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const ROOT = fileURLToPath(new URL('..', import.meta.url));
const CHECK_PR_LOCAL = join(ROOT, 'scripts/check-pr-local.sh');
const FAST_UI = join(ROOT, 'scripts/run-ui-tests-changed-fast.sh');
const PRE_PUSH = join(ROOT, 'scripts/git-hooks/pre-push');

function git(cwd, ...args) {
  return execFileSync('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', ...args], {
    cwd,
    encoding: 'utf8',
  }).trim();
}

function makeTempRepoWithScript(relativePath, sourcePath) {
  const dir = mkdtempSync(join(tmpdir(), 'local-pr-gate-'));
  git(dir, 'init', '-q', '-b', 'main');
  mkdirSync(join(dir, 'scripts'), {recursive: true});
  writeFileSync(join(dir, 'README.md'), 'base\n');
  git(dir, 'add', '-A');
  git(dir, 'commit', '-q', '-m', 'base');
  git(dir, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  const dest = join(dir, relativePath);
  mkdirSync(join(dest, '..'), {recursive: true});
  writeFileSync(dest, readFileSync(sourcePath, 'utf8'));
  chmodSync(dest, 0o755);
  return {dir, script: dest};
}

test('check-pr-local pairs --disable-default-traits with --only-use-versions-from-resolved-file and uses one .build tree', () => {
  const text = readFileSync(CHECK_PR_LOCAL, 'utf8');
  assert.equal(text.split('--disable-default-traits').length - 1, 1);
  assert.equal(text.split('--only-use-versions-from-resolved-file').length - 1, 1);
  assert.equal(text.includes('--scratch-path'), false);
  assert.match(text, /PORTAVOZ_IOS_PORTABILITY_SCRATCH="\$ios_scratch"/);
  assert.match(text, /rm -rf -- "\$ios_scratch"/);
});

test('check-pr-local detects shared iOS surface changes and skips unrelated edits', () => {
  const {dir, script} = makeTempRepoWithScript('scripts/check-pr-local.sh', CHECK_PR_LOCAL);
  try {
    // Unrelated file change: iOS check not required.
    writeFileSync(join(dir, 'README.md'), 'changed\n');
    let res = spawnSync(script, ['--should-run-ios'], {cwd: dir, encoding: 'utf8'});
    assert.equal(res.status, 1);

    // Shared iOS target change, direct or through a dependency: iOS check required.
    for (const kit of ['PortavozCore', 'IntelligenceKit']) {
      mkdirSync(join(dir, 'Sources', kit), {recursive: true});
      writeFileSync(join(dir, 'Sources', kit, 'Foo.swift'), 'struct Foo {}\n');
      res = spawnSync(script, ['--should-run-ios'], {cwd: dir, encoding: 'utf8'});
      assert.equal(res.status, 0, kit);
      rmSync(join(dir, 'Sources', kit), {recursive: true});
    }
    mkdirSync(join(dir, 'Sources/PortavozCore'), {recursive: true});
    writeFileSync(join(dir, 'Sources/PortavozCore/Foo.swift'), 'struct Foo {}\n');

    // Explicit opt-out skips iOS check.
    res = spawnSync(script, ['--should-run-ios'], {
      cwd: dir,
      env: {...process.env, PORTAVOZ_LOCAL_SKIP_IOS: '1'},
      encoding: 'utf8',
    });
    assert.equal(res.status, 1);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('run-ui-tests-changed-fast exits cleanly without building when UI scope is not required', () => {
  const text = readFileSync(FAST_UI, 'utf8');
  assert.match(text, /scripts\/build-ui-host-products\.sh/);
  assert.match(text, /rm -rf -- "\$products_dir"/);
  assert.match(text, /rm -rf -- "\$results_root"/);

  const res = spawnSync(FAST_UI, [], {
    cwd: ROOT,
    env: {...process.env, UI_BASE: 'HEAD', UI_HEAD: 'HEAD'},
    encoding: 'utf8',
  });
  assert.equal(res.status, 0, res.stdout + res.stderr);
  assert.match(res.stdout, /No UI tests required/);
});

test('pre-push hook supports bypass, skips delete-only pushes, and runs gate on normal pushes', () => {
  const dir = mkdtempSync(join(tmpdir(), 'pre-push-hook-'));
  try {
    const marker = join(dir, 'ran.txt');
    const stub = join(dir, 'stub-gate.sh');
    writeFileSync(stub, `#!/usr/bin/env bash\necho ran > "${marker}"\n`);
    chmodSync(stub, 0o755);

    const normalInput = 'refs/heads/feat aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa refs/heads/feat 0000000000000000000000000000000000000000\n';
    const deleteInput = '(delete) 0000000000000000000000000000000000000000 refs/heads/old aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n';

    // Bypass skips gate.
    let res = spawnSync(PRE_PUSH, [], {
      input: normalInput,
      env: {...process.env, SKIP_LOCAL_PREPUSH: '1', PORTAVOZ_PREPUSH_GATE: stub},
      encoding: 'utf8',
    });
    assert.equal(res.status, 0, res.stderr);
    assert.throws(() => readFileSync(marker));

    // Delete-only push skips gate.
    res = spawnSync(PRE_PUSH, [], {
      input: deleteInput,
      env: {...process.env, PORTAVOZ_PREPUSH_GATE: stub},
      encoding: 'utf8',
    });
    assert.equal(res.status, 0, res.stderr);
    assert.throws(() => readFileSync(marker));

    // Normal push invokes gate.
    res = spawnSync(PRE_PUSH, [], {
      input: normalInput,
      env: {...process.env, PORTAVOZ_PREPUSH_GATE: stub},
      encoding: 'utf8',
    });
    assert.equal(res.status, 0, res.stderr);
    assert.equal(readFileSync(marker, 'utf8').trim(), 'ran');
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
