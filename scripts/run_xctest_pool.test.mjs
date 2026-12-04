import test from 'node:test';
import assert from 'node:assert/strict';
import {chmodSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmdirSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {
  ESTIMATED_CASE_SECONDS,
  NIGHTLY_ONLY,
  TARGET_BATCH_SECONDS,
  bundleFor,
  classCounts,
  estimatedSeconds,
  main,
  nightlyOnly,
  partition,
  planBatches,
  recordedSeconds,
  xctestCases,
} from './run_xctest_pool.mjs';

const ROOT = new URL('../', import.meta.url);

const LISTING = `PortavozTests.AlphaTests/testOne
PortavozTests.AlphaTests/testTwo
PortavozTests.BetaTests/testOnly
PortavozTests.DeltaTests/testOnly
PortavozTests.GammaSuite/runsWithArguments(value:)
PortavozTests.GammaSuite/plain()
`;

const PASSING = {AlphaTests: '2:0:0:ok', BetaTests: '1:0:0:ok', DeltaTests: '1:0:0:ok'};

// Reports per class from FAKE_<Class> = "executed:skipped:failures:mode", in the order given.
const FAKE_XCTEST = `#!/bin/sh
echo "$3" >> "$FAKE_LOG"
echo "Test Suite 'Selected tests' started at 2026-11-03 00:00:00.000."
echo "Test Suite 'PortavozPackageTests.xctest' started at 2026-11-03 00:00:00.000."
for qualified in $(echo "$3" | tr ',' ' '); do
  selected=\${qualified%%/*}
  class=\${selected##*.}
  eval spec=\\$FAKE_$class
  IFS=: read executed skipped failures mode <<EOF
$spec
EOF
  if [ "$mode" = silent ]; then continue; fi
  echo "Test Suite '$class' started at 2026-11-03 00:00:00.000."
  case "$mode" in
    crash) echo "Fatal error: synthetic"; exit 11 ;;
    hang) exec sleep 60 ;;
  esac
  verdict=passed
  [ "$failures" = 0 ] || verdict=failed
  echo "Test Suite '$class' $verdict at 2026-11-03 00:00:00.100."
  if [ "$skipped" = 0 ]; then
    echo "\t Executed $executed tests, with $failures failures (0 unexpected) in 0.1 (0.1) seconds"
  else
    echo "\t Executed $executed tests, with $skipped tests skipped and $failures failures (0 unexpected) in 0.1 (0.1) seconds"
  fi
  [ "$mode" != exits ] || exit 3
done
echo "Test Suite 'Selected tests' passed at 2026-11-03 00:00:00.200."
echo "\t Executed 99 tests, with 0 failures (0 unexpected) in 0.2 (0.2) seconds"
exit 0
`;

async function withFixture(fn) {
  const root = mkdtempSync(join(tmpdir(), 'xctest-pool-'));
  try {
    const bundle = join(root, 'PortavozTests.xctest');
    mkdirSync(bundle);
    const listing = join(root, 'tests.txt');
    writeFileSync(listing, LISTING, 'utf8');
    const log = join(root, 'xctest.log');
    const bin = join(root, 'bin');
    mkdirSync(bin);
    const xcrun = join(bin, 'xcrun');
    writeFileSync(xcrun, FAKE_XCTEST, 'utf8');
    chmodSync(xcrun, 0o755);
    const baseEnv = {...process.env, PATH: `${bin}:${process.env.PATH}`, FAKE_LOG: log};

    async function runPool(extra = [], classes = {}) {
      const env = {...baseEnv};
      for (const [name, spec] of Object.entries({...PASSING, ...classes})) {
        env[`FAKE_${name}`] = spec;
      }
      let out = '';
      let err = '';
      const status = await main(['--products', root, '--listing', listing, '--workers', '2', ...extra], {
        env,
        stdout: {write(chunk) { out += chunk; }},
        stderr: {write(chunk) { err += chunk; }},
      });
      return {status, output: out, err};
    }

    const launches = () => readFileSync(log, 'utf8').trim().split('\n').map(line => line.split(','));

    return await fn({root, bundle, listing, runPool, launches});
  } finally {
    rmSync(root, {recursive: true, force: true});
  }
}

function walkSwift(dir, out = []) {
  for (const entry of readdirSync(dir, {withFileTypes: true})) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) walkSwift(full, out);
    else if (entry.isFile() && entry.name.endsWith('.swift')) out.push(full);
  }
  return out;
}

test('a module uses its own bundle or the joined one', () => withFixture(({root}) => {
  mkdirSync(join(root, 'KitTests.xctest'));
  mkdirSync(join(root, 'PortavozPackageTests.xctest'));
  assert.equal(bundleFor('KitTests.AlphaTests', root), join(root, 'KitTests.xctest'));
  assert.equal(bundleFor('AppTests.AlphaTests', root), join(root, 'PortavozPackageTests.xctest'));
}));

test('a module without a bundle is rejected', () => withFixture(async ({listing, runPool}) => {
  writeFileSync(listing, 'AppTests.AlphaTests/testOne\n', 'utf8');
  const {status} = await runPool();
  assert.equal(status, 2);
}));

test('two bundles never share a process', () => withFixture(async ({root, listing, runPool, launches}) => {
  mkdirSync(join(root, 'AppTests.xctest'));
  writeFileSync(listing, 'PortavozTests.AlphaTests/testOne\nAppTests.BetaTests/testOnly\n', 'utf8');
  const {status, output} = await runPool([], {AlphaTests: '1:0:0:ok'});
  assert.equal(status, 0);
  assert.deepEqual(launches().sort((a, b) => a[0].localeCompare(b[0])), [['AppTests.BetaTests'], ['PortavozTests.AlphaTests']]);
  assert.match(output, /XCTest batches: 2/);
}));

test('only XCTest classes are selected', () => {
  assert.deepEqual(classCounts(xctestCases(LISTING)), {
    'PortavozTests.AlphaTests': 2,
    'PortavozTests.BetaTests': 1,
    'PortavozTests.DeltaTests': 1,
  });
});

test('a deferred case stays out and its class is selected by case', () => withFixture(async ({root, runPool, launches}) => {
  const allowlist = join(root, 'nightly.txt');
  writeFileSync(allowlist, '# reviewed\nAlphaTests/testTwo\n', 'utf8');
  const {status, output} = await runPool(['--nightly-only', allowlist], {AlphaTests: '1:0:0:ok'});
  assert.equal(status, 0);
  assert.match(output, /deferred to the nightly run: 1 cases/);
  assert.match(output, /cases: 3 of 3 listed/);
  const selected = launches()[0];
  assert.ok(selected.includes('PortavozTests.AlphaTests/testOne'));
  assert.equal(selected.includes('PortavozTests.AlphaTests/testTwo'), false);
  assert.ok(selected.includes('PortavozTests.BetaTests'));
}));

test('a deferred class runs whole when the nightly run includes it', () => withFixture(async ({root, runPool, launches}) => {
  const allowlist = join(root, 'nightly.txt');
  writeFileSync(allowlist, 'AlphaTests/testTwo\n', 'utf8');
  const {status, output} = await runPool(['--nightly-only', allowlist, '--include-nightly-only']);
  assert.equal(status, 0);
  assert.match(output, /deferred to the nightly run: 0 cases/);
  assert.ok(launches()[0].includes('PortavozTests.AlphaTests'));
}));

test('the nightly allowlist names cases that exist in Tests', () => {
  const sources = walkSwift(new URL('Tests', ROOT).pathname)
    .map(file => readFileSync(file, 'utf8'))
    .join('\n');
  const missing = [...nightlyOnly(NIGHTLY_ONLY)].sort().filter(entry => {
    const [cls, fn] = entry.split('/');
    return !sources.includes(`class ${cls}`) || !sources.includes(`func ${fn}(`);
  });
  assert.deepEqual(missing, []);
});

test('every listed case passing succeeds in one process', () => withFixture(async ({runPool, launches}) => {
  const {status, output} = await runPool([], {AlphaTests: '2:1:0:ok'});
  assert.equal(status, 0);
  assert.match(output, /XCTest classes: 3; cases: 4 of 4 listed \(1 skipped\); failed classes: 0/);
  assert.equal(launches().length, 1);
}));

test('a failing class is named and its neighbours still count', () => withFixture(async ({runPool}) => {
  const {status, output} = await runPool([], {BetaTests: '1:0:1:ok'});
  assert.equal(status, 1);
  assert.match(output, /FAILED XCTest class: PortavozTests\.BetaTests \(1 failures\)/);
  assert.doesNotMatch(output, /FAILED XCTest class: PortavozTests\.AlphaTests/);
  assert.match(output, /cases: 4 of 4 listed/);
}));

test('a crash fails the running class and the rest continue without it', () => withFixture(async ({runPool, launches}) => {
  const {status, output} = await runPool([], {BetaTests: '1:0:0:crash'});
  assert.equal(status, 1);
  assert.match(output, /FAILED XCTest class: PortavozTests\.BetaTests \(no summary, exit 11\)/);
  assert.doesNotMatch(output, /FAILED XCTest class: PortavozTests\.AlphaTests/);
  assert.doesNotMatch(output, /FAILED XCTest class: PortavozTests\.DeltaTests/);
  assert.match(output, /cases: 3 of 4 listed/);
  const relaunched = launches()[1];
  assert.equal(relaunched.includes('PortavozTests.BetaTests'), false);
  assert.ok(relaunched.includes('PortavozTests.DeltaTests'));
}));

test('a hung class times out and the rest continue without it', () => withFixture(async ({runPool, launches}) => {
  const {status, output} = await runPool(['--class-timeout', '1'], {BetaTests: '1:0:0:hang'});
  assert.equal(status, 1);
  assert.match(output, /FAILED XCTest class: PortavozTests\.BetaTests \(no summary after 1 s\)/);
  assert.match(output, /cases: 3 of 4 listed/);
  assert.equal(launches().length, 2);
}));

test('a process failing after its suites finish still fails', () => withFixture(async ({runPool}) => {
  const {status, output} = await runPool([], {DeltaTests: '1:0:0:exits'});
  assert.equal(status, 1);
  assert.match(output, /\(process exited 3 after this suite\)/);
}));

test('a class with fewer cases than listed fails even when green', () => withFixture(async ({runPool}) => {
  const {status, output} = await runPool([], {AlphaTests: '1:0:0:ok'});
  assert.equal(status, 1);
  assert.match(output, /FAILED XCTest class: PortavozTests\.AlphaTests \(executed 1 of 2 listed cases\)/);
  assert.match(output, /cases: 3 of 4 listed/);
}));

test('a class xctest never reports fails without looping', () => withFixture(async ({runPool, launches}) => {
  const {status, output} = await runPool([], {BetaTests: '1:0:0:silent'});
  assert.equal(status, 1);
  assert.match(output, /FAILED XCTest class: PortavozTests\.BetaTests \(never started, no summary, exit 0\)/);
  assert.equal(launches().length, 2);
}));

test('the Selected tests total is not taken for a class', () => withFixture(async ({runPool}) => {
  const {status, output} = await runPool();
  assert.equal(status, 0);
  assert.equal(output.split('XCTest classes:')[1].includes('99'), false);
}));

test('suites with the same name in two modules are rejected', () => withFixture(async ({listing, runPool}) => {
  writeFileSync(listing, 'KitTests.AlphaTests/testOne\nAppTests.AlphaTests/testOne\n', 'utf8');
  const {status} = await runPool();
  assert.equal(status, 2);
}));

test('missing bundle or empty listing is rejected', () => withFixture(async ({bundle, listing, runPool}) => {
  writeFileSync(listing, 'PortavozTests.GammaSuite/plain()\n', 'utf8');
  assert.equal((await runPool()).status, 2);
  rmdirSync(bundle);
  writeFileSync(listing, LISTING, 'utf8');
  assert.equal((await runPool()).status, 2);
}));

test('a seed changes which classes share a process deterministically', () => {
  const seconds = Object.fromEntries(Array.from({length: 40}, (_, i) => [`M.Class${i}`, (i % 5) + 1]));
  const plain = partition(seconds);
  const seeded = partition(seconds, {seed: '1'});
  const again = partition(seconds, {seed: '1'});
  assert.deepEqual(plain.flat().sort(), Object.keys(seconds).sort());
  assert.deepEqual(seeded.flat().sort(), Object.keys(seconds).sort());
  assert.deepEqual(seeded, again);
  assert.notDeepEqual(plain, seeded);
});

test('batches stay under the target and a long class runs alone', () => {
  const seconds = {'M.Long': TARGET_BATCH_SECONDS * 3, 'M.A': 6.0, 'M.B': 6.0, 'M.C': 6.0, 'M.D': 1.0};
  const batches = partition(seconds);
  assert.deepEqual(batches[0], ['M.Long']);
  for (const batch of batches.slice(1)) {
    const load = batch.reduce((acc, name) => acc + seconds[name], 0);
    assert.ok(load <= TARGET_BATCH_SECONDS);
  }
});

test('an unrecorded class is estimated from its cases and deferred classes ignore whole duration', () => {
  const classes = {'M.Known': 2, 'M.Unknown': 10};
  assert.deepEqual(estimatedSeconds(classes, classes, {Known: 7.5}), {
    'M.Known': 7.5,
    'M.Unknown': 10 * ESTIMATED_CASE_SECONDS,
  });
  assert.deepEqual(estimatedSeconds({'M.Partial': 5}, {'M.Partial': 8}, {Partial: 53.0}), {
    'M.Partial': 5 * ESTIMATED_CASE_SECONDS,
  });
});

test('the longest batch starts first across bundles', () => withFixture(({root}) => {
  mkdirSync(join(root, 'KitTests.xctest'));
  mkdirSync(join(root, 'AppTests.xctest'));
  const seconds = {'KitTests.Short': 1.0, 'AppTests.Long': 40.0, 'KitTests.Medium': 12.0};
  const batches = planBatches(seconds, root, null);
  assert.deepEqual(batches.map(([, batch]) => batch), [['AppTests.Long'], ['KitTests.Medium', 'KitTests.Short']]);
}));

test('recordedSeconds keeps only classes at the one-second floor', () => {
  const log = "Test Suite 'SlowTests' passed at x.\n\t Executed 2 tests, with 0 failures (0 unexpected) in 2 (2.04) seconds\n"
    + "Test Suite 'QuickTests' passed at x.\n\t Executed 2 tests, with 0 failures (0 unexpected) in 0.1 (0.1) seconds\n"
    + "Test Suite 'PortavozPackageTests.xctest' passed at x.\n\t Executed 4 tests, with 0 failures (0 unexpected) in 9 (9) seconds\n"
    + "Test Suite 'Selected tests' passed at x.\n\t Executed 4 tests, with 0 failures (0 unexpected) in 9 (9) seconds\n";
  assert.deepEqual(recordedSeconds(log), {SlowTests: 2.0});
});
