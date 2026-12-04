import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import {chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {basename, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {MAX_SCREENSHOTS, main as screenshotsMain, selectedAttachments} from './pr_screenshots.mjs';
import {isComplete, laneReceipt, main as laneMain, readRuntime} from './ui_test_lane_receipt.mjs';

const ROOT = new URL('../', import.meta.url);

const attachment = (name, exported = null) => ({
  suggestedHumanReadableName: `${name}_0_ABC.png`,
  exportedFileName: exported || `${name}.png`,
});

// --- ScreenshotSelectionTests ---

test('only named pr-* PNG attachments are selected', () => {
  const manifest = [{
    attachments: [
      attachment('pr-library'),
      attachment('public-today'),
      attachment('Screenshot'),
      attachment('pr-Bad Name'),
      attachment('pr-log', 'pr-log.txt'),
    ],
  }];
  assert.deepEqual(selectedAttachments(manifest), {'pr-library': 'pr-library.png'});
});

test('a repeated screenshot name keeps the first and the limit holds', () => {
  const manifest = [
    {attachments: Array.from({length: 9}, (_, index) => attachment(`pr-${index}`))},
    {attachments: [attachment('pr-0', 'later.png')]},
  ];
  const selected = selectedAttachments(manifest);
  assert.equal(Object.keys(selected).length, MAX_SCREENSHOTS);
  assert.equal(selected['pr-0'], 'pr-0.png');
});

test('a malformed manifest never fails the lane', () => {
  const scratch = mkdtempSync(join(tmpdir(), 'pr-shots-bad-'));
  try {
    const bundle = join(scratch, 'run.xcresult');
    mkdirSync(bundle);
    const fakeExec = (_cmd, args) => {
      const outDir = args[args.indexOf('--output-path') + 1];
      writeFileSync(join(outDir, 'manifest.json'), '[{"attachments": 3}]');
      return '';
    };
    let err = '';
    const code = screenshotsMain(['--result', bundle, '--output', join(scratch, 'out')], {
      exec: fakeExec,
      stdout: {write() {}},
      stderr: {write(chunk) { err += chunk; }},
    });
    assert.equal(code, 0);
    assert.match(err, /::warning title=PR screenshots::/);
  } finally {
    rmSync(scratch, {recursive: true, force: true});
  }
});

test('a missing bundle never fails the lane', () => {
  const scratch = mkdtempSync(join(tmpdir(), 'pr-shots-miss-'));
  try {
    let out = '';
    const code = screenshotsMain(['--result', join(scratch, 'none.xcresult'), '--output', join(scratch, 'out')], {
      stdout: {write(chunk) { out += chunk; }},
      stderr: {write() {}},
    });
    assert.equal(code, 0);
    assert.match(out, /No result bundle/);
  } finally {
    rmSync(scratch, {recursive: true, force: true});
  }
});

// --- LaneReceiptTests ---

const SELECTED = 'PortavozUITests/LibraryUITests/testA PortavozUITests/LibraryUITests/testB';

function makeReceipt(runtime) {
  return laneReceipt({
    locale: 'en',
    sha: 'a'.repeat(40),
    attempt: 2,
    toolchain: 'Xcode 26.6',
    outcome: 'success',
    tests: SELECTED,
    deferred: 189,
    cut: 'PortavozUITests/LibraryUITests/testC',
    scopeUnknown: true,
    runtime,
  });
}

test('lane receipt names what was selected, executed, and missed', () => {
  const runtime = {
    testDurationSeconds: 3.5,
    tests: [{identifier: 'LibraryUITests/testA()', result: 'Passed', durationSeconds: 3.5, private: 'drop'}],
  };
  const result = makeReceipt(runtime);
  assert.deepEqual([result.sha, result.attempt, result.toolchain], ['a'.repeat(40), 2, 'Xcode 26.6']);
  assert.equal(result.selection.deferred, 189);
  assert.deepEqual(result.selection.cut, ['PortavozUITests/LibraryUITests/testC']);
  assert.equal(result.selection.scopeUnknown, true);
  assert.deepEqual(result.executed, [{identifier: 'LibraryUITests/testA()', result: 'Passed', durationSeconds: 3.5}]);
  assert.deepEqual(result.notExecuted, ['PortavozUITests/LibraryUITests/testB']);
});

test('a lane without a runtime receipt executed nothing', () => {
  const result = makeReceipt(null);
  assert.equal(result.runtimeReceiptPresent, false);
  assert.deepEqual(result.executed, []);
  assert.equal(result.notExecuted.length, 2);
});

test('only a clean run of every selected case is complete', () => {
  const cases = ['testA', 'testB'].map(name => ({
    identifier: `LibraryUITests/${name}()`,
    result: 'Passed',
    durationSeconds: 1.0,
  }));
  const clean = makeReceipt({testDurationSeconds: 2.0, tests: cases});
  assert.equal(isComplete(clean), true);
  assert.equal(isComplete(makeReceipt({testDurationSeconds: 1.0, tests: cases.slice(0, 1)})), false);
  assert.equal(isComplete(makeReceipt(null)), false);
  const failed = makeReceipt({testDurationSeconds: 2.0, tests: [cases[0], {...cases[1], result: 'Failed'}]});
  assert.equal(isComplete(failed), false);
  assert.equal(isComplete({...clean, outcome: 'failure'}), false);
});

test('a malformed runtime receipt counts as missing', () => {
  const scratch = mkdtempSync(join(tmpdir(), 'lane-malformed-'));
  try {
    const file = join(scratch, 'en-runtime.json');
    for (const text of ['{"tests": [{"identifier": "x"}]}', '{"tests": [3]}', '{"tests": 3}', '[]']) {
      writeFileSync(file, text);
      assert.equal(readRuntime(file), null, text);
    }
  } finally {
    rmSync(scratch, {recursive: true, force: true});
  }
});

test('lane CLI reports completeness to GITHUB_OUTPUT', () => {
  const scratch = mkdtempSync(join(tmpdir(), 'lane-out-'));
  try {
    const output = join(scratch, 'github-output');
    laneMain([
      '--locale', 'en', '--results', scratch, '--sha', 'abc', '--attempt', '1', '--toolchain', 'X',
      '--outcome', 'success', '--tests', SELECTED, '--github-output', output,
    ]);
    assert.equal(readFileSync(output, 'utf8'), 'complete=false\n');
  } finally {
    rmSync(scratch, {recursive: true, force: true});
  }
});

test('lane CLI writes beside other receipts even with unreadable runtime', () => {
  const scratch = mkdtempSync(join(tmpdir(), 'lane-unreadable-'));
  try {
    writeFileSync(join(scratch, 'en-runtime.json'), 'not json');
    const status = laneMain([
      '--locale', 'en', '--results', scratch, '--sha', 'abc', '--attempt', '1',
      '--toolchain', 'Xcode 26.6\n', '--outcome', 'failure', '--tests', SELECTED,
    ]);
    const written = JSON.parse(readFileSync(join(scratch, 'en-lane.json'), 'utf8'));
    assert.equal(status, 0);
    assert.equal(written.toolchain, 'Xcode 26.6');
    assert.equal(written.runtimeReceiptPresent, false);
  } finally {
    rmSync(scratch, {recursive: true, force: true});
  }
});

// --- EvidencePublicationTests ---

function withEvidenceRepo(fn) {
  const root = mkdtempSync(join(tmpdir(), 'pr-evidence-'));
  try {
    const origin = join(root, 'origin.git');
    const clone = join(root, 'clone');
    const git = (cwd, ...args) => execFileSync('git', args, {cwd, encoding: 'utf8'});
    git(root, 'init', '-q', '--bare', '-b', 'main', origin);
    git(root, 'clone', '-q', origin, clone);
    git(clone, 'config', 'user.email', 'ci@example.test');
    git(clone, 'config', 'user.name', 'CI');
    writeFileSync(join(clone, 'README.md'), 'main\n');
    git(clone, 'add', '.');
    git(clone, 'commit', '-qm', 'main');
    git(clone, 'push', '-q', 'origin', 'HEAD:main');
    const fakeBin = join(root, 'bin');
    mkdirSync(fakeBin);
    const gh = join(fakeBin, 'gh');
    writeFileSync(
      gh,
      '#!/usr/bin/env bash\n'
      + 'if [[ "$1" == repo ]]; then echo o/r; exit 0; fi\n'
      + 'while [[ $# -gt 0 ]]; do if [[ "$1" == --dir ]]; then dir="$2"; fi; shift; done\n'
      + 'mkdir -p "$dir"\n'
      + '[[ -n "${FAKE_IMAGES:-}" ]] && for name in $FAKE_IMAGES; do echo image > "$dir/$name.png"; done\n'
      + 'exit 0\n',
    );
    chmodSync(gh, 0o755);
    const env = {...process.env, PATH: `${fakeBin}:${process.env.PATH}`};
    const script = fileURLToPath(new URL('scripts/pr-evidence.sh', ROOT));
    const publish = (args, {images = 'pr-library', doPublish = true} = {}) => spawnSync(
      script,
      [...(doPublish ? ['--publish'] : []), ...args],
      {cwd: clone, encoding: 'utf8', env: {...env, FAKE_IMAGES: images}},
    );
    return fn({origin, clone, git, publish});
  } finally {
    rmSync(root, {recursive: true, force: true});
  }
}

test('without --publish, pr-evidence only shows images and pushes nothing', () => withEvidenceRepo(({origin, git, publish}) => {
  const result = publish(['204', '99'], {doPublish: false});
  assert.equal(result.status, 0, result.stderr);
  assert.equal(git(origin, 'branch', '--list', 'pr-evidence'), '');
  const shown = result.stdout.trim().split('\n')[0];
  assert.equal(basename(shown), 'pr-library.png');
  assert.equal(existsSync(shown) && statSync(shown).isFile(), true);
  assert.match(result.stderr, /Look at each image/);
}));

test('pr-evidence publishes to an orphan branch and prints markdown', () => withEvidenceRepo(({origin, clone, git, publish}) => {
  const result = publish(['204', '99']);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(
    result.stdout.trim(),
    '![pr-library](https://raw.githubusercontent.com/o/r/pr-evidence/pr-204/pr-library.png)',
  );
  assert.deepEqual(
    git(origin, 'ls-tree', '-r', '--name-only', 'pr-evidence').trim().split(/\s+/),
    ['pr-204/pr-library.png'],
  );
  assert.equal(git(origin, 'rev-list', '--count', 'pr-evidence').trim(), '1');
  assert.equal(git(clone, 'branch', '--show-current').includes('pr-evidence'), false);
  const worktrees = git(clone, 'worktree', 'list').trim().split('\n');
  assert.equal(worktrees.length, 1);
  assert.match(worktrees[0], /\/clone/);
}));

test('a later pr-evidence run adds to the branch and repeating changes nothing', () => withEvidenceRepo(({origin, git, publish}) => {
  publish(['204', '99']);
  publish(['205', '100'], {images: 'pr-settings'});
  const before = git(origin, 'rev-parse', 'pr-evidence');
  const repeated = publish(['205', '100'], {images: 'pr-settings'});
  assert.equal(repeated.status, 0, repeated.stderr);
  assert.equal(git(origin, 'rev-parse', 'pr-evidence'), before);
  assert.deepEqual(
    git(origin, 'ls-tree', '-r', '--name-only', 'pr-evidence').trim().split(/\s+/),
    ['pr-204/pr-library.png', 'pr-205/pr-settings.png'],
  );
}));

test('a run without screenshots fails and publishes nothing', () => withEvidenceRepo(({origin, git, publish}) => {
  const result = publish(['204', '99'], {images: ''});
  assert.equal(result.status, 66);
  assert.equal(git(origin, 'branch', '--list', 'pr-evidence').includes('pr-evidence'), false);
}));

test('pr-evidence arguments must be numbers', () => withEvidenceRepo(({publish}) => {
  assert.equal(publish(['abc', '99']).status, 64);
  assert.equal(publish(['204']).status, 64);
}));
