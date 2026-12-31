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

for (const [name, content] of [
  ['unquoted inherit', 'jobs:\n  call:\n    uses: org/repo/.github/workflows/x.yml@' + 'a'.repeat(40) + '\n    secrets: inherit\n'],
  ['double-quoted inherit', 'jobs:\n  call:\n    secrets: "inherit"\n'],
  ['single-quoted inherit', "jobs:\n  call:\n    secrets: 'inherit'\n"],
  ['inline comment', 'jobs:\n  call:\n    secrets: inherit # all\n'],
  ['quoted key', 'jobs:\n  call:\n    "secrets": inherit\n'],
  ['pre-colon space', "jobs:\n  call:\n    'secrets' : \"inherit\"\n"],
  ['uppercase value', 'jobs:\n  call:\n    secrets: INHERIT\n'],
  ['single-line flow mapping', 'jobs:\n  call: { uses: ./x.yml, secrets: inherit }\n'],
  ['multi-line scalar', 'jobs:\n  call:\n    secrets:\n      inherit\n'],
  ['block scalar', 'jobs:\n  call:\n    secrets: >-\n      inherit\n'],
  ['pending flow closing brace', 'jobs:\n  call: {\n    secrets:\n      inherit}\n'],
  ['pending flow comma', 'jobs:\n  call: {\n    secrets:\n      inherit,\n    with: {}\n  }\n'],
  ['multi-line flow after comma', 'jobs:\n  call: { uses: ./x.yml, secrets:\n    inherit }\n'],
  ['multi-line flow at column zero', 'jobs:\n  call: { uses: ./x.yml, secrets:\ninherit }\n'],
  ['flow map with quoted hash', 'jobs:\n  call: { name: "build #1", secrets: inherit }\n'],
  ['flow map with URL fragment', 'jobs:\n  call: { url: https://example.com#frag, secrets: inherit }\n'],
  ['alias value', 'jobs:\n  call:\n    secrets: *s\n'],
  ['anchor value', 'jobs:\n  call:\n    secrets: &s inherit\n'],
  ['tag value', 'jobs:\n  call:\n    secrets: !!str inherit\n'],
  ['verbatim tag value', 'jobs:\n  call:\n    secrets: !<tag:yaml.org,2002:str> inherit\n'],
  ['tagged key', 'jobs:\n  call:\n    !!str secrets: inherit\n'],
  ['escaped double-quoted key', 'jobs:\n  call:\n    "\\x73ecrets": inherit\n'],
  ['escaped double-quoted value', 'jobs:\n  call:\n    secrets: "\\x69nherit"\n'],
  ['explicit mapping key', 'jobs:\n  call:\n    ? secrets\n    : inherit\n'],
  ['pending alias value', 'jobs:\n  call:\n    secrets:\n      *s\n'],
  ['json-style double-quoted flow', 'jobs:\n  call: {"secrets":"inherit"}\n'],
  ['json-style single-quoted flow', "jobs:\n  call: {'secrets':'inherit'}\n"],
  ['json-style unquoted value flow', 'jobs:\n  call: {"secrets":inherit}\n'],
  ['json-style tagged quoted key flow', 'jobs:\n  call: { !!str "secrets":"inherit" }\n'],
  ['flow map with apostrophe in scalar', "jobs:\n  call: { name: don't break, secrets: inherit }\n"],
  ['flow map with double quote in scalar', 'jobs:\n  call: { name: foo"bar, secrets: inherit }\n'],
]) test(`repository hygiene rejects ${name} secrets without Python`, () => {
  const result = fixture(dir => writeFileSync(join(dir, '.github/workflows/fixture.yml'), content));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /must not inherit all repository secrets/);
  assert.match(result.stderr, /\.github\/workflows\/fixture\.yml:\d+:/);
});

test('repository hygiene rejects inherited secrets in yaml workflows without Python', () => {
  const result = fixture(dir => writeFileSync(join(dir, '.github/workflows/extra.yaml'), 'jobs:\n  call:\n    secrets: inherit\n'));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /must not inherit all repository secrets/);
  assert.match(result.stderr, /\.github\/workflows\/extra\.yaml:\d+:/);
});

for (const [name, content] of [
  ['explicit secret mapping', 'jobs:\n  call:\n    secrets:\n      GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n'],
  ['commented inherit', '# secrets: inherit\n# call: { secrets: inherit }\n'],
  ['prefix-matching value', 'jobs:\n  call:\n    secrets: inherited_key\n'],
  ['nested key starting with inherit', 'jobs:\n  call:\n    secrets:\n      inherit_mode: "true"\n'],
  ['shell string', 'steps:\n  - run: echo "secrets: inherit"\n'],
  ['single-line run with braces', 'steps:\n  - run: echo "{ secrets: inherit }"\n'],
  ['single-line run with comma', 'steps:\n  - run: echo foo, secrets: inherit\n'],
  ['name with braces', 'steps:\n  - name: "foo { secrets: inherit }"\n'],
  ['unquoted hash without space', 'jobs:\n  call:\n    secrets: inherit#notcomment\n'],
  ['mismatched double-then-single quote', 'jobs:\n  call:\n    secrets: "inherit\'\n'],
  ['mismatched single-then-double quote', 'jobs:\n  call:\n    secrets: \'inherit"\n'],
  ['block run script mentioning inherit', 'steps:\n  - run: |\n      secrets: inherit\n'],
  ['multi-line flow explicit secrets map', 'jobs:\n  call: { uses: ./x.yml, secrets:\n  { GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }} } }\n'],
  ['unrelated escaped double-quoted key', 'jobs:\n  build:\n    env:\n      "A\\\\B": "1"\n'],
  ['folded block scalar split across lines', 'jobs:\n  call:\n    secrets: >-\n      in\n      herit\n'],
  ['literal block scalar split across lines', 'jobs:\n  call:\n    secrets: |-\n      inh\n      erit\n'],
]) test(`repository hygiene accepts ${name} in workflows`, () => {
  const result = fixture(dir => writeFileSync(join(dir, '.github/workflows/fixture.yml'), content));
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /Repository hygiene passed/);
});

test('repository hygiene reports mutable actions and inherited secrets together', () => {
  const result = fixture(dir => writeFileSync(
    join(dir, '.github/workflows/fixture.yml'),
    'steps:\n  - uses: actions/checkout@main\njobs:\n  call:\n    secrets: inherit\n'
  ));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /immutable full-length commit SHAs/);
  assert.match(result.stderr, /must not inherit all repository secrets/);
});

test('repository hygiene fails closed when the inherited-secrets scanner fails', () => {
  const result = fixture(dir => writeFileSync(join(dir, 'bin/awk'), '#!/bin/sh\nexit 2\n', {mode: 0o700}));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /Could not scan GitHub Actions workflows for inherited secrets\./);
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
