import test from 'node:test';
import assert from 'node:assert/strict';
import {chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, unlinkSync, writeFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  BUILD_CONTRACT,
  COMMANDS,
  GRAPH_INPUTS,
  IOS_BUILD_CONTRACT,
  IOS_COMMANDS,
  LANES,
  cacheKey,
  cachePrefix,
  cleanCacheKey,
  commandOutput,
  graphPrefix,
  main,
} from './ci_swift_cache_key.mjs';

const ROOT = new URL('../', import.meta.url);
const COMMIT = 'a'.repeat(40);
const MAIN_ONLY = "if: github.event_name != 'pull_request' && github.ref == 'refs/heads/main' && " +
  "steps.swift_cache.outputs.cache-hit != 'true'";

function withWorkspace(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'swift-cache-key-'));
  try {
    for (const name of GRAPH_INPUTS) {
      writeFileSync(join(dir, name), name);
    }
    const baseOptions = {
      env: {DEVELOPER_DIR: dir, ImageOS: 'macos26', ImageVersion: '20261123.0526.1'},
      runCommand: command => command.join(' '),
      machine: () => 'arm64',
    };
    return fn(dir, baseOptions);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function captureIO() {
  let out = '';
  let err = '';
  return {
    stdout: {write(chunk) { out += chunk; }},
    stderr: {write(chunk) { err += chunk; }},
    get out() { return out; },
    get err() { return err; },
  };
}

// --- SwiftCacheIdentityTests ---

test('key is deterministic, bounded, and safe for GITHUB_OUTPUT', () => withWorkspace((dir, opts) => {
  const first = cacheKey(dir, 'build-and-test', COMMIT, opts);
  assert.equal(first, cacheKey(dir, 'build-and-test', COMMIT, opts));
  assert.match(first, /^swift-build-v3-build-and-test-[a-f0-9]{64}-[a-f0-9]{16}-[0-9a-f]{40}$/);
  assert.ok(first.length < 512);
}));

test('each main commit seeds its own entry under one graph prefix', () => withWorkspace((dir, opts) => {
  const prefix = graphPrefix(dir, 'build-and-test', opts);
  const other = 'b'.repeat(40);
  assert.equal(cacheKey(dir, 'build-and-test', COMMIT, opts), prefix + COMMIT);
  assert.equal(cacheKey(dir, 'build-and-test', other, opts), prefix + other);
  for (const commit of ['', 'A'.repeat(40), 'a'.repeat(39), 'a'.repeat(41), 'refs/heads/main', `${COMMIT}\nkey=x`]) {
    assert.throws(() => cacheKey(dir, 'build-and-test', commit, opts));
  }
}));

test('a moved dependency changes the key but keeps the toolchain prefix', () => withWorkspace((dir, opts) => {
  const baseline = cacheKey(dir, 'build-and-test', COMMIT, opts);
  const prefix = cachePrefix(dir, 'build-and-test', opts);
  const graph = graphPrefix(dir, 'build-and-test', opts);
  for (const name of GRAPH_INPUTS) {
    const file = join(dir, name);
    const original = readFileSync(file);
    writeFileSync(file, Buffer.concat([original, Buffer.from('\nchanged')]));
    assert.notEqual(cacheKey(dir, 'build-and-test', COMMIT, opts), baseline);
    assert.notEqual(graphPrefix(dir, 'build-and-test', opts), graph);
    assert.equal(cachePrefix(dir, 'build-and-test', opts), prefix);
    assert.ok(cacheKey(dir, 'build-and-test', COMMIT, opts).startsWith(prefix));
    writeFileSync(file, original);
    assert.equal(cacheKey(dir, 'build-and-test', COMMIT, opts), baseline);
  }
}));

test('flags are part of the toolchain identity', () => withWorkspace((dir, opts) => {
  const baseline = cachePrefix(dir, 'build-and-test', opts);
  assert.notEqual(
    cachePrefix(dir, 'build-and-test', {...opts, buildContract: {...BUILD_CONTRACT, flags: []}}),
    baseline,
  );
  const iosBaseline = cachePrefix(dir, 'ios-portability', opts);
  for (const [field, value] of [
    ['flags', []],
    ['triple', 'x86_64-apple-ios26.0-simulator'],
    ['targets', ['PortavozCore']],
  ]) {
    assert.notEqual(
      cachePrefix(dir, 'ios-portability', {...opts, iosBuildContract: {...IOS_BUILD_CONTRACT, [field]: value}}),
      iosBaseline,
    );
  }
}));

test('editing a workflow or script keeps the seed', () => withWorkspace((dir, opts) => {
  const baseline = cacheKey(dir, 'build-and-test', COMMIT, opts);
  for (const name of ['.github/workflows/ci.yml', 'scripts/run-swift-tests.sh', 'scripts/ci_swift_cache_key.mjs']) {
    const target = join(dir, name);
    mkdirSync(join(target, '..'), {recursive: true});
    writeFileSync(target, 'changed');
    assert.equal(cacheKey(dir, 'build-and-test', COMMIT, opts), baseline);
  }
}));

test('every compiling workflow uses the contract flags', () => {
  const flags = BUILD_CONTRACT.flags.join(' ');
  for (const name of ['ci.yml', 'ui-nightly.yml']) {
    const workflow = readFileSync(new URL(`.github/workflows/${name}`, ROOT), 'utf8');
    assert.ok(workflow.includes(`run: scripts/run-swift-tests.sh ${flags}\n`), `${name} missing contract flags`);
  }
  assert.ok(readFileSync(new URL('scripts/run-swift-tests.sh', ROOT), 'utf8')
    .includes('swift build --build-tests ${build[@]+"${build[@]}"}'));
  assert.ok(readFileSync(new URL('scripts/build-ui-host-products.sh', ROOT), 'utf8')
    .includes(`flags=(${flags})\n`));
  const iosRunner = readFileSync(new URL('scripts/check-ios-portability.sh', ROOT), 'utf8');
  assert.ok(iosRunner.includes(`triple="${IOS_BUILD_CONTRACT.triple}"`));
  assert.ok(iosRunner.includes(`targets=(${IOS_BUILD_CONTRACT.targets.join(' ')})`));
  for (const flag of IOS_BUILD_CONTRACT.flags) {
    assert.ok(iosRunner.includes(flag));
  }
});

test('the ui lane restores the seed exactly as build-and-test does', () => {
  const restoreSteps = job => {
    const block = job
      .split('      - name: Identify compatible Swift build state\n')[1]
      .split('            rm -rf .build\n          fi\n')[0];
    return block.split('\n').filter(line => line.trim() && !line.trimStart().startsWith('#'));
  };
  const workflow = readFileSync(new URL('.github/workflows/ci.yml', ROOT), 'utf8');
  const build = workflow.split('\n  build-and-test:\n')[1].split('\n  ios-portability:\n')[0];
  const lane = workflow.split('\n  ui-tests:\n')[1].split('\n  gate:\n')[0];
  assert.deepEqual(restoreSteps(lane), restoreSteps(build));
});

test('the CLI reads the toolchain once', () => withWorkspace((dir, opts) => {
  let calls = 0;
  const io = captureIO();
  const code = main(['--lane', 'build-and-test', '--commit', COMMIT], {
    root: dir,
    ...opts,
    ...io,
    prefixOf: (...args) => { calls += 1; return cachePrefix(...args); },
  });
  assert.equal(code, 0);
  assert.equal(calls, 1);
}));

test('a clean seed is restorable through the graph prefix', () => withWorkspace((dir, opts) => {
  const clean = cleanCacheKey(dir, 'build-and-test', COMMIT, opts);
  assert.ok(clean.startsWith(graphPrefix(dir, 'build-and-test', opts)));
  assert.notEqual(clean, cacheKey(dir, 'build-and-test', COMMIT, opts));
  assert.throws(() => cleanCacheKey(dir, 'build-and-test', 'nope', opts));
}));

test('runner ImageVersion patch rollout reuses the same toolchain seed', () => withWorkspace((dir, opts) => {
  const before = cacheKey(dir, 'build-and-test', COMMIT, {
    ...opts,
    env: {...opts.env, ImageVersion: '20261123.0526.1'},
  });
  const after = cacheKey(dir, 'build-and-test', COMMIT, {
    ...opts,
    env: {...opts.env, ImageVersion: '20261130.0538.1'},
  });
  assert.equal(before, after);
}));

test('lane, ImageOS, architecture, and developer directory are separate', () => withWorkspace((dir, opts) => {
  const baseline = cacheKey(dir, 'build-and-test', COMMIT, opts);
  assert.throws(() => cacheKey(dir, 'sequoia-compatibility', COMMIT, opts));
  const otherXcode = join(dir, 'other-xcode');
  mkdirSync(otherXcode);
  assert.notEqual(cacheKey(dir, 'build-and-test', COMMIT, {...opts, env: {...opts.env, ImageOS: 'macos27'}}), baseline);
  assert.notEqual(cacheKey(dir, 'build-and-test', COMMIT, {...opts, env: {...opts.env, DEVELOPER_DIR: otherXcode}}), baseline);
  assert.notEqual(cacheKey(dir, 'build-and-test', COMMIT, {...opts, machine: () => 'x86_64'}), baseline);
}));

test('each tool and SDK identity invalidates the key', () => withWorkspace((dir, opts) => {
  for (const [lane, commands] of [['build-and-test', COMMANDS], ['ios-portability', IOS_COMMANDS]]) {
    const baseline = cacheKey(dir, lane, COMMIT, opts);
    for (const changed of commands) {
      const target = changed.join(' ');
      const mutated = cacheKey(dir, lane, COMMIT, {
        ...opts,
        runCommand: cmd => (cmd.join(' ') === target ? 'changed' : cmd.join(' ')),
      });
      assert.notEqual(mutated, baseline, `${lane}: ${target}`);
    }
  }
}));

test('workspace path cannot reuse absolute compiler state', () => withWorkspace((dir, opts) => {
  const baseline = cacheKey(dir, 'build-and-test', COMMIT, opts);
  const moved = cacheKey(dir, 'build-and-test', COMMIT, {
    ...opts,
    realpath: p => (p === dir ? '/different/workspace' : p),
  });
  assert.notEqual(moved, baseline);
}));

test('first-party source changes keep the toolchain prefix', () => withWorkspace((dir, opts) => {
  const baseline = cachePrefix(dir, 'build-and-test', opts);
  mkdirSync(join(dir, 'Sources'));
  const source = join(dir, 'Sources/Example.swift');
  for (const content of ['let value = 1', 'let value = 2']) {
    writeFileSync(source, content);
    assert.equal(cachePrefix(dir, 'build-and-test', opts), baseline);
  }
  unlinkSync(source);
  assert.equal(cachePrefix(dir, 'build-and-test', opts), baseline);
}));

test('missing input or tool failure fails closed instead of broad fallback', () => withWorkspace((dir, opts) => {
  assert.throws(() => cacheKey(dir, 'build-and-test', COMMIT, {
    ...opts,
    runCommand: () => { throw new Error('xcrun failed'); },
  }));
  unlinkSync(join(dir, 'Package.resolved'));
  assert.throws(() => cacheKey(dir, 'build-and-test', COMMIT, opts));
}));

test('unknown lane and missing DEVELOPER_DIR are rejected', () => withWorkspace((dir, opts) => {
  assert.throws(() => cacheKey(dir, 'unknown-lane', COMMIT, opts));
  const iosKey = cacheKey(dir, 'ios-portability', COMMIT, opts);
  assert.match(iosKey, /^swift-build-v3-ios-portability-[a-f0-9]{64}-[a-f0-9]{16}-[0-9a-f]{40}$/);
  assert.notEqual(iosKey, cacheKey(dir, 'build-and-test', COMMIT, opts));
  const mlxKey = cacheKey(dir, 'ui-mlx', COMMIT, opts);
  assert.match(mlxKey, /^swift-build-v3-ui-mlx-[a-f0-9]{64}-[a-f0-9]{16}-[0-9a-f]{40}$/);
  assert.notEqual(mlxKey, cacheKey(dir, 'build-and-test', COMMIT, opts));
  assert.notEqual(mlxKey, iosKey);
  assert.throws(() => cacheKey(dir, 'build-and-test', COMMIT, {...opts, env: {...opts.env, DEVELOPER_DIR: ''}}));
}));

test('CLI emits prefix, graph_prefix, key, clean_key and fails closed', () => withWorkspace((dir, opts) => {
  const io = captureIO();
  const code = main(['--lane', 'build-and-test', '--commit', COMMIT], {root: dir, ...opts, ...io});
  assert.equal(code, 0);
  const prefix = cachePrefix(dir, 'build-and-test', opts);
  const graph = graphPrefix(dir, 'build-and-test', opts);
  const key = cacheKey(dir, 'build-and-test', COMMIT, opts);
  const clean = cleanCacheKey(dir, 'build-and-test', COMMIT, opts);
  assert.equal(io.out, `prefix=${prefix}\ngraph_prefix=${graph}\nkey=${key}\nclean_key=${clean}\n`);

  const failIO = captureIO();
  const failCode = main(['--lane', 'build-and-test', '--commit', COMMIT], {
    root: dir,
    ...opts,
    ...failIO,
    digestOf: () => { throw new Error('invalid'); },
  });
  assert.equal(failCode, 1);
  assert.match(failIO.err, /Cannot identify Swift build cache: invalid/);
}));

// --- SwiftCacheCommandTests ---

test('command collection is bounded and rejects empty or failed output', () => {
  let seen = null;
  const fakeExec = (file, args, options) => {
    seen = {file, args, options};
    return 'identity\n';
  };
  assert.equal(commandOutput(['xcrun', 'swift', '--version'], fakeExec), 'identity');
  assert.equal(seen.file, 'xcrun');
  assert.deepEqual(seen.args, ['swift', '--version']);
  assert.equal(seen.options.timeout, 30_000);
  assert.throws(() => commandOutput(['xcrun'], () => ' \n'));
  assert.throws(() => commandOutput(['xcrun'], () => { throw new Error('ETIMEDOUT'); }));
});

// --- SwiftCacheWorkflowTests ---

function workflowJobs() {
  const workflow = readFileSync(new URL('.github/workflows/ci.yml', ROOT), 'utf8');
  const jobs = {};
  const headers = [...workflow.matchAll(/^  ([a-z][a-z-]+):\n/gm)];
  for (let i = 0; i < headers.length; i += 1) {
    const start = headers[i].index + headers[i][0].length;
    const end = i + 1 < headers.length ? headers[i + 1].index : workflow.length;
    jobs[headers[i][1]] = workflow.slice(start, end);
  }
  return jobs;
}

test('only complete Swift test lanes use the cache', () => {
  const jobs = workflowJobs();
  for (const [name, job] of Object.entries(jobs)) {
    assert.equal(job.includes('actions/cache/restore@'), [...LANES, 'ui-tests'].includes(name), name);
    assert.equal(job.includes('actions/cache/save@'), LANES.includes(name), name);
  }
});

test('every run restores its graph then its toolchain and tests are unconditional', () => {
  const jobs = workflowJobs();
  for (const lane of LANES) {
    const job = jobs[lane];
    const steps = job.split('      - ').slice(1);
    const expectedPath = lane === 'ios-portability' ? '.build/ios-portability' : '.build';
    const expectedRun = lane === 'ios-portability'
      ? 'run: scripts/check-ios-portability.sh'
      : 'run: scripts/run-swift-tests.sh';
    const compileSteps = steps.filter(step => step.includes(expectedRun));
    assert.equal(compileSteps.length, 1, lane);
    assert.equal(compileSteps[0].includes('if:'), false);
    assert.equal(compileSteps[0].includes('continue-on-error:'), false);
    assert.equal(compileSteps[0].includes('--skip-build'), false);
    if (lane === 'build-and-test') {
      assert.ok(compileSteps[0].includes('PORTAVOZ_SWIFT_TEST_SCOPE: ${{ needs.scope.outputs.swift_filter }}'));
      assert.equal(compileSteps[0].includes('--filter'), false);
    }
    const identity = steps.find(step => step.includes('id: swift_cache_key'));
    assert.ok(identity.includes(`node scripts/ci_swift_cache_key.mjs --lane ${lane} --commit "$GITHUB_SHA"`));
    const restore = steps.find(step => step.includes('actions/cache/restore@'));
    assert.ok(restore.includes("if: runner.environment == 'github-hosted'\n"));
    assert.ok(restore.includes(
      'restore-keys: |\n            ${{ steps.swift_cache_key.outputs.graph_prefix }}\n' +
      '            ${{ steps.swift_cache_key.outputs.prefix }}\n',
    ));
    assert.equal(restore.includes('lookup-only'), false);
    assert.ok(restore.includes('SEGMENT_DOWNLOAD_TIMEOUT_MINS: "2"'));
    assert.equal(job.split('restore-keys:').length - 1, 1);
    assert.equal(job.includes('enableCrossOsArchive'), false);
    const expectedKey = lane === 'ios-portability'
      ? '${{ steps.swift_cache_key.outputs.graph_prefix }}${{ steps.swift_cache_key.outputs.bucket }}'
      : '${{ steps.swift_cache_key.outputs.key }}';
    assert.equal(job.split(`          path: ${expectedPath}\n`).length - 1, 2);
    assert.equal(job.split(`key: ${expectedKey}`).length - 1, 2);
    const save = steps.find(step => step.includes('actions/cache/save@'));
    assert.ok(save.includes("if: steps.swift_cache_size.outputs.save == 'true'"));
    assert.equal(job.includes('always()'), false);
    assert.ok(job.indexOf(expectedRun) < job.indexOf('id: swift_cache_size'));
    assert.ok(job.indexOf('id: swift_cache_size') < job.indexOf('actions/cache/save@'));
    const freshness = steps.find(step => step.includes('ci_swift_source_stamps.py restore'));
    assert.ok(freshness.includes("if: steps.swift_cache.outputs.cache-matched-key != ''"));
    assert.ok(job.indexOf('ci_swift_source_stamps.py restore') < job.indexOf(expectedRun));
    const snapshot = steps.find(step => step.includes('ci_swift_source_stamps.py snapshot'));
    assert.ok(snapshot.includes(MAIN_ONLY));
    assert.ok(job.indexOf(expectedRun) < job.indexOf('ci_swift_source_stamps.py snapshot'));
    assert.ok(job.indexOf('ci_swift_source_stamps.py snapshot') < job.indexOf('actions/cache/save@'));
  }
});

test('actual size gate does not save oversize or failed measurements', () => {
  const jobs = workflowJobs();
  for (const lane of LANES) {
    const step = jobs[lane].split('      - name: Check Swift cache size\n')[1].split('      - name:')[0];
    assert.ok(step.includes(MAIN_ONLY));
    assert.ok(step.includes('run: scripts/check-swift-cache-size.sh'));
  }
  const dir = mkdtempSync(join(tmpdir(), 'swift-cache-size-'));
  try {
    const binary = join(dir, 'du');
    writeFileSync(binary, '#!/bin/sh\nprintf "%s\\t.build\\n" "$SIZE"\nexit "$DU_EXIT"\n');
    chmodSync(binary, 0o755);
    const script = fileURLToPath(new URL('scripts/check-swift-cache-size.sh', ROOT));
    for (const [size, status, admitted] of [[1, 0, true], [6291456, 0, true], [6291457, 0, false], [1, 1, false]]) {
      const output = join(dir, 'output');
      writeFileSync(output, '');
      const result = spawnSync(script, [], {
        env: {...process.env, PATH: `${dir}:${process.env.PATH}`, SIZE: String(size), DU_EXIT: String(status), GITHUB_OUTPUT: output},
        encoding: 'utf8',
        timeout: 5_000,
      });
      assert.equal(readFileSync(output, 'utf8') === 'save=true\n', admitted);
      assert.equal(result.status === 0, status === 0);
      assert.equal(result.stdout.includes('build cold'), false);
      assert.equal(result.stdout.includes('::warning title=Swift cache too large::'), status === 0 && !admitted);
    }
    const outputIos = join(dir, 'output-ios');
    writeFileSync(outputIos, '');
    const over = spawnSync(script, ['.build/ios-portability', '2097152'], {
      env: {...process.env, PATH: `${dir}:${process.env.PATH}`, SIZE: '2097153', DU_EXIT: '0', GITHUB_OUTPUT: outputIos},
      encoding: 'utf8',
      timeout: 5_000,
    });
    assert.equal(over.status, 0);
    assert.equal(readFileSync(outputIos, 'utf8'), '');
    assert.ok(over.stdout.includes('::warning title=Swift cache too large::'));
    const bad = spawnSync(script, ['.build', '2G'], {
      env: {...process.env, PATH: `${dir}:${process.env.PATH}`, SIZE: '1', DU_EXIT: '0', GITHUB_OUTPUT: outputIos},
      encoding: 'utf8',
      timeout: 5_000,
    });
    assert.equal(bad.status, 64);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('only main pushes can produce a cache seed', () => {
  const jobs = workflowJobs();
  for (const lane of LANES) {
    const steps = jobs[lane].split('      - ').slice(1);
    const producers = steps.filter(step => step.includes('ci_swift_source_stamps.py snapshot') || step.includes('id: swift_cache_size'));
    assert.equal(producers.length, 2);
    for (const step of producers) {
      assert.ok(step.includes(MAIN_ONLY));
    }
    const save = steps.find(step => step.includes('actions/cache/save@'));
    assert.ok(save.includes("if: steps.swift_cache_size.outputs.save == 'true'"));
  }
});

test('rejected freshness or failed resolve discards the graph and builds cold', () => {
  const jobs = workflowJobs();
  for (const lane of LANES) {
    const step = jobs[lane].split('      - name: Verify cached source freshness\n')[1].split('      - name:')[0];
    assert.equal(step.includes('continue-on-error'), false);
    const shell = step.split('        run: |\n')[1].replace(/^          /gm, '');
    const cacheDir = lane === 'ios-portability' ? '.build/ios-portability' : '.build';
    const expectedSwiftArgs = lane === 'ios-portability'
      ? 'package --disable-default-traits --only-use-versions-from-resolved-file --scratch-path .build/ios-portability resolve'
      : 'package resolve';

    for (const [restoreExit, swiftExit, expectedKept] of [[0, 0, true], [1, 0, false], [0, 1, false]]) {
      const dir = mkdtempSync(join(tmpdir(), 'swift-cache-fresh-'));
      try {
        const bin = join(dir, 'bin');
        mkdirSync(bin);
        writeFileSync(join(bin, 'python3'), `#!/bin/sh\nexit ${restoreExit}\n`);
        chmodSync(join(bin, 'python3'), 0o755);
        writeFileSync(join(bin, 'swift'), `#!/bin/sh\n[ "$*" = "${expectedSwiftArgs}" ] || exit 9\nexit ${swiftExit}\n`);
        chmodSync(join(bin, 'swift'), 0o755);
        mkdirSync(join(dir, cacheDir, 'debug'), {recursive: true});
        const result = spawnSync('bash', ['-eo', 'pipefail', '-c', shell], {
          cwd: dir,
          env: {...process.env, PATH: `${bin}:${process.env.PATH}`},
          encoding: 'utf8',
          timeout: 5_000,
        });
        assert.equal(result.status, 0, result.stderr);
        assert.equal(existsSync(join(dir, cacheDir)), expectedKept);
        assert.equal(result.stdout.includes('::warning::'), !expectedKept);
      } finally {
        rmSync(dir, {recursive: true, force: true});
      }
    }
  }
});

test('cache policy runs in repository hygiene and source stamps remain enforced', () => {
  const hygiene = readFileSync(new URL('scripts/check-repository-hygiene.sh', ROOT), 'utf8');
  assert.ok(hygiene.includes('scripts/ci_swift_cache_key.test.mjs'));
  const legacy = readFileSync(new URL('scripts/check-legacy-tooling.sh', ROOT), 'utf8');
  assert.ok(legacy.includes('python3 -m unittest Tests.Tooling.test_ci_swift_source_stamps\n'));
});
