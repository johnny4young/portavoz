import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync, writeFileSync, mkdtempSync, mkdirSync, copyFileSync, rmSync, existsSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {dirname, join} from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';
const root = new URL('../', import.meta.url);
const hygiene = readFileSync(new URL('scripts/check-repository-hygiene.sh', root), 'utf8');

function fixture(change, extraEnv = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'repository-hygiene-'));
  const run = (cmd, args, env = process.env) => spawnSync(cmd, args, {cwd: dir, env, encoding: 'utf8'});
  try {
    for (const folder of ['scripts', 'bin', '.github/workflows', 'Tests/PortavozUITests', 'Tests/PortavozTestSupport', 'Tests/PortavozAppTests']) mkdirSync(join(dir, folder), {recursive: true});
    writeFileSync(join(dir, 'scripts/check-repository-hygiene.sh'), hygiene);
    copyFileSync(new URL('.gitignore', root), join(dir, '.gitignore'));
    for (const match of hygiene.matchAll(/^bash -n (scripts\/\S+)$/gm)) {
      const target = join(dir, match[1]);
      mkdirSync(dirname(target), {recursive: true});
      writeFileSync(target, '#!/bin/bash\ntrue\n');
    }
    writeFileSync(join(dir, '.github/workflows/fixture.yml'), `steps:\n  - uses: actions/checkout@${'a'.repeat(40)}\n`);
    writeFileSync(join(dir, 'Tests/PortavozUITests/Fixture.swift'), '// synthetic\n');
    writeFileSync(join(dir, 'Tests/PortavozTestSupport/IsolatedUserDefaults.swift'), 'let d = UserDefaults(suiteName: name)\n');
    writeFileSync(join(dir, 'bin/node'), '#!/bin/sh\n[ "$1" = scripts/dictation_ratchet.mjs ] && echo ratchet-ran >&2 && exit "${RATCHET_STATUS:-0}"\nexit 0\n', {mode: 0o700});
    for (const name of ['python', 'python3']) writeFileSync(join(dir, 'bin', name), '#!/bin/sh\ntouch "$PYTHON_MARKER"\nexit 91\n', {mode: 0o700});
    assert.equal(run('git', ['init', '-q']).status, 0);
    assert.equal(run('git', ['add', '.']).status, 0);
    change?.(dir, run);
    const result = run('/bin/bash', ['scripts/check-repository-hygiene.sh'], {...process.env,
      PATH: join(dir, 'bin') + ':' + process.env.PATH, PYTHON_MARKER: join(dir, 'python-ran'), ...extraEnv});
    assert.equal(existsSync(join(dir, 'python-ran')), false, 'hygiene must never invoke Python');
    return result;
  } finally { rmSync(dir, {recursive: true, force: true}); }
}
test('repository hygiene succeeds with Python unavailable', () => {
  const result = fixture();
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /Repository hygiene passed/);
});
test('repository hygiene rejects tracked private artifacts without Python', () => {
  const result = fixture((dir, run) => {
    mkdirSync(join(dir, 'plans')); writeFileSync(join(dir, 'plans/private.md'), 'synthetic\n');
    assert.equal(run('git', ['add', '-f', 'plans/private.md']).status, 0);
  });
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /Ephemeral\/generated files must not be tracked/);
});
for (const [name, source] of [
  ['an inline suite', 'let d = UserDefaults(suiteName: "x-\\(UUID())")!\n'],
  ['an init suite', 'let d: UserDefaults? = .init(suiteName: name)\n'],
  ['a wrapped suite', 'let d = UserDefaults(\n    suiteName: name)\n'],
  ['a persistent-domain write', 'defaults.setPersistentDomain([:], forName: "com.example")\n'],
  ['a persistent-domain removal', 'defaults.removePersistentDomain(forName: "com.example")\n'],
  ['a CFPreferences value write', 'CFPreferencesSetAppValue(key, value, app)\n'],
  ['a CFPreferences synchronize', '_ = CFPreferencesAppSynchronize(app)\n'],
]) test(`repository hygiene rejects ${name} outside the isolated-defaults helper`, () => {
  const result = fixture(dir => writeFileSync(join(dir, 'Tests/PortavozAppTests/Leak.swift'), source));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /through IsolatedUserDefaults[\s\S]*Tests\/PortavozAppTests\/Leak\.swift/);
});
test('repository hygiene fails when the isolated-defaults helper is gone', () => {
  const result = fixture(dir => rmSync(join(dir, 'Tests/PortavozTestSupport/IsolatedUserDefaults.swift')));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /No UserDefaults suite found in Tests\/PortavozTestSupport\/IsolatedUserDefaults\.swift/);
});
test('repository hygiene ignores the global git config', () => {
  const dir = mkdtempSync(join(tmpdir(), 'hygiene-global-git-'));
  try {
    writeFileSync(join(dir, 'ignore'), 'PLAN.md\n');
    writeFileSync(join(dir, 'config'), `[core]\n\texcludesFile = ${join(dir, 'ignore')}\n`);
    const result = fixture(repo => writeFileSync(join(repo, '.gitignore'),
      readFileSync(new URL('.gitignore', root), 'utf8').replace('/PLAN.md\n', '')), {GIT_CONFIG_GLOBAL: join(dir, 'config')});
    assert.equal(result.status, 1, result.stdout + result.stderr);
    assert.match(result.stderr, /Expected local artifact is not ignored: PLAN\.md/);
  } finally { rmSync(dir, {recursive: true, force: true}); }
});
test('repository hygiene rejects mutable actions without Python', () => {
  const result = fixture(dir => writeFileSync(join(dir, '.github/workflows/fixture.yml'), 'steps:\n  - uses: actions/checkout@main\n'));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /immutable full-length commit SHAs/);
});

const realGrep = ['/usr/bin/grep', '/bin/grep'].find(existsSync)
  ?? spawnSync('/usr/bin/env', ['which', 'grep'], {encoding: 'utf8'}).stdout.trim();

test('repository hygiene rejects mutable actions in .yaml workflows', () => {
  const result = fixture(dir => writeFileSync(join(dir, '.github/workflows/extra.yaml'), 'steps:\n  - uses: actions/checkout@v4\n'));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /extra\.yaml[\s\S]*immutable full-length commit SHAs|immutable full-length commit SHAs[\s\S]*extra\.yaml/);
});

test('repository hygiene accepts pinned full-SHA, local, and digest-pinned docker actions in .yaml workflows', () => {
  const sha = 'b'.repeat(40);
  const digest = 'c'.repeat(64);
  const result = fixture(dir => writeFileSync(
    join(dir, '.github/workflows/extra.yaml'),
    `steps:\n  - uses: actions/checkout@${sha} # v7\n  - uses: "org/repo/.github/workflows/reusable.yml@${sha}"\n  - uses: ./.github/actions/local\n  - uses: docker://alpine@sha256:${digest}\n`));
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /Repository hygiene passed/);
});

for (const [label, line] of [
  ['comment-SHA bypass', `  - uses: actions/checkout@v4 # @${'0'.repeat(40)}`],
  ['double-at bypass', `  - uses: actions/checkout@v4@${'0'.repeat(40)}`],
  ['quoted key', `  - "uses": actions/checkout@v4`],
  ['flow mapping', `  - { uses: actions/checkout@v4 }`],
  ['tag-pinned docker action', `  - uses: docker://alpine:3.19`],
  ['reusable workflow with comment-SHA bypass', `  - uses: org/repo/.github/workflows/r.yml@main # @${'0'.repeat(40)}`],
]) test(`repository hygiene rejects ${label} in workflows`, () => {
  const result = fixture(dir => writeFileSync(join(dir, '.github/workflows/bypass.yml'), `steps:\n${line}\n`));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /immutable full-length commit SHAs/);
});

test('repository hygiene fails closed when workflow find exits with an error after emitting a file', () => {
  const result = fixture(dir => {
    writeFileSync(
      join(dir, 'bin/find'),
      '#!/bin/sh\ncase "$*" in\n  *.github/workflows*) printf ".github/workflows/fixture.yml\\0"; exit 2 ;;\nesac\nexec /usr/bin/find "$@"\n',
      {mode: 0o700});
  });
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /Failed to enumerate GitHub Actions workflows/);
  assert.doesNotMatch(result.stdout, /Repository hygiene passed/);
});

test('repository hygiene fails closed when workflow grep exits with an error', () => {
  const result = fixture(dir => {
    writeFileSync(
      join(dir, 'bin/grep'),
      `#!/bin/sh\nfor arg in "$@"; do\n  case "$arg" in\n    *.github/workflows*) exit 2 ;;\n  esac\ndone\nexec "${realGrep}" "$@"\n`,
      {mode: 0o700});
  });
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /Failed to scan GitHub Actions workflows/);
  assert.doesNotMatch(result.stdout, /Repository hygiene passed/);
});

test('repository hygiene fails closed when workflow filter grep exits with an error', () => {
  const result = fixture(dir => {
    writeFileSync(
      join(dir, 'bin/grep'),
      `#!/bin/sh\nif [ "\${1:-}" = "-Eq" ]; then\n  case "\${3:-}" in\n    *40*) exit 2 ;;\n  esac\nfi\nexec "${realGrep}" "$@"\n`,
      {mode: 0o700});
  });
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /Failed to filter GitHub Actions workflow references/);
  assert.doesNotMatch(result.stdout, /Repository hygiene passed/);
});

test('repository hygiene fails closed when inherited-secrets grep exits with an error', () => {
  const result = fixture(dir => {
    writeFileSync(
      join(dir, 'bin/grep'),
      `#!/bin/sh\nif [ "\${1:-}" = "-rniw" ]; then\n  exit 2\nfi\nexec "${realGrep}" "$@"\n`,
      {mode: 0o700});
  });
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /Failed to scan GitHub Actions workflows for inherited secrets/);
  assert.doesNotMatch(result.stdout, /Repository hygiene passed/);
});

test('repository hygiene rejects the literal word inherit in workflows', () => {
  const workflows = {
    'plain.yml': ['secrets: inherit'],
    'extension.yaml': ['secrets: inherit'],
    'quoted.yml': ['"secrets" : "inherit" # all'],
    'flow.yml': ['call: { name: "build #1", secrets: inherit }'],
    'json.yml': ['call: {"secrets":"inherit"}'],
    'next-line.yml': ['secrets: >-', '  inherit'],
    'anchor.yml': ['name: &s Inherit', 'secrets: *s'],
  };
  const result = fixture(dir => {
    for (const [name, lines] of Object.entries(workflows)) writeFileSync(join(dir, '.github/workflows', name), lines.join('\n') + '\n');
  });
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /must pass secrets by name/);
  for (const name of Object.keys(workflows)) assert.ok(result.stderr.includes('.github/workflows/' + name + ':'), name + ' was not reported');
});
test('repository hygiene accepts named secrets and comments about inheriting them', () => {
  const result = fixture(dir => writeFileSync(join(dir, '.github/workflows/fixture.yml'),
    '# never secrets: inherit\nsecrets:\n  # not inherit\n  TOKEN: ${{ secrets.TOKEN }}\n  inherited_key: x\n'));
  assert.equal(result.status, 0, result.stdout + result.stderr);
});

test('legacy tooling remains a required CI and release step', () => {
  const workflow = readFileSync(new URL('.github/workflows/ci.yml', root), 'utf8');
  const lane = workflow.split('  repository-hygiene:\n')[1].split('\n  lint:')[0];
  assert.match(lane, /- name: Legacy tooling contracts\n        run: scripts\/check-legacy-tooling.sh/);
  assert.doesNotMatch(lane, /continue-on-error:|\n\s+if:/);
  const release = readFileSync(new URL('scripts/run-release-reliability-gates.sh', root), 'utf8');
  assert.match(release, /^set -euo pipefail$/m);
  assert.match(release, /scripts\/check-repository-hygiene.sh\nscripts\/check-legacy-tooling.sh\nswift build/);
});
for (const failure of [false, true]) test(`legacy runner ${failure ? 'propagates failure immediately' : 'retains all 20 invocations'}`, () => {
  const dir = mkdtempSync(join(tmpdir(), 'legacy-contracts-'));
  try {
    const log = join(dir, 'calls');
    writeFileSync(join(dir, 'python3'), '#!/bin/sh\nprintf "%s\\n" "$*" >> "$LEGACY_CALLS"\nexit "$LEGACY_STATUS"\n', {mode: 0o700});
    const env = {...process.env, PATH: dir + ':' + process.env.PATH,
      LEGACY_CALLS: log, LEGACY_STATUS: failure ? '42' : '0'};
    if (failure) env.PORTAVOZ_TOOLING_WORKERS = '1';
    const result = spawnSync('/bin/bash', [fileURLToPath(new URL('scripts/check-legacy-tooling.sh', root))],
      {encoding: 'utf8', env});
    assert.equal(result.status, failure ? 42 : 0, result.stderr);
    const calls = readFileSync(log, 'utf8').trim().split('\n');
    assert.equal(calls.length, failure ? 1 : 17);
    assert.ok(calls.includes('-m unittest Tests.Tooling.test_make_release'));
    if (!failure) assert.ok(calls.includes('-m unittest Tests.Tooling.test_run_ui_tests'));
  } finally { rmSync(dir, {recursive: true, force: true}); }
});
test('legacy runner stops parallel dispatch on failure and validates worker bounds', () => {
  const dir = mkdtempSync(join(tmpdir(), 'legacy-parallel-'));
  try {
    const log = join(dir, 'calls');
    writeFileSync(join(dir, 'python3'), '#!/bin/sh\nprintf "%s\\n" "$*" >> "$LEGACY_CALLS"\nexit 17\n', {mode: 0o700});
    const parallelFail = spawnSync('/bin/bash', [fileURLToPath(new URL('scripts/check-legacy-tooling.sh', root))],
      {encoding: 'utf8', env: {...process.env, PATH: dir + ':' + process.env.PATH, LEGACY_CALLS: log, PORTAVOZ_TOOLING_WORKERS: '4'}});
    assert.equal(parallelFail.status, 17, parallelFail.stderr);
    const calls = readFileSync(log, 'utf8').trim().split('\n');
    assert.ok(calls.length >= 1 && calls.length <= 4, `expected <=4 parallel calls before stop, got ${calls.length}`);
    for (const invalid of ['0', '33', 'four']) {
      const bad = spawnSync('/bin/bash', [fileURLToPath(new URL('scripts/check-legacy-tooling.sh', root))],
        {encoding: 'utf8', env: {...process.env, PORTAVOZ_TOOLING_WORKERS: invalid}});
      assert.equal(bad.status, 64, `invalid worker count ${invalid} must fail with 64`);
    }
  } finally { rmSync(dir, {recursive: true, force: true}); }
});
test('hygiene runs the dictation ratchet and its tests', () => {
  assert.match(hygiene, /^node --test .*scripts\/dictation_ratchet\.test\.mjs$/m);
  assert.match(hygiene, /^node scripts\/ui_test_scope\.mjs --validate-catalog \|\| failures=1$/m);
  const passed = fixture();
  assert.match(passed.stderr, /ratchet-ran/);
});
test('a ratchet failure fails hygiene without skipping later checks', () => {
  const result = fixture(dir => writeFileSync(join(dir, '.github/workflows/fixture.yml'), 'steps:\n  - uses: actions/checkout@main\n'),
    {RATCHET_STATUS: '1'});
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /ratchet-ran[\s\S]*immutable full-length commit SHAs/);
  assert.doesNotMatch(result.stdout, /Repository hygiene passed/);
});
