import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync, writeFileSync, mkdtempSync, mkdirSync, copyFileSync, rmSync, existsSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {dirname, join} from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';
const root = new URL('../', import.meta.url);
const hygiene = readFileSync(new URL('scripts/check-repository-hygiene.sh', root), 'utf8');

const validLoopbackSession = [
  'public static let shared = URLSession(configuration: makeConfiguration())',
  'let configuration = URLSessionConfiguration.ephemeral',
  'connectionProxyDictionary = [:]',
  'urlCache = nil',
  'httpCookieStorage = nil',
  'httpCookieAcceptPolicy = .never',
  'httpShouldSetCookies = false',
  'urlCredentialStorage = nil',
  'requestCachePolicy = .reloadIgnoringLocalCacheData',
  'waitsForConnectivity = false',
].join('\n') + '\n';
const validOllamaService = [
  'func isRunning(session: URLSession = LoopbackURLSession.shared) async -> Bool { true }',
  'func canRunLocally(_ m: String, session: URLSession = LoopbackURLSession.shared) async -> Bool { true }',
  'func models(session: URLSession = LoopbackURLSession.shared) async -> [String] { [] }',
  'request.httpShouldHandleCookies = false',
  'request.cachePolicy = .reloadIgnoringLocalCacheData',
].join('\n') + '\n';
const validGateway = [
  'private let injectedSession: URLSession?',
  'init(session: URLSession? = nil) {}',
  'func perform(_ networkRequest: URLRequest, metadata: DataEgressRequest) async throws {',
  '    let session = self.session(for: metadata.destination.scope)',
  '    let request = Self.normalizedRequest(networkRequest, scope: metadata.destination.scope)',
  '    try await LoopbackModelGuard(session: session).verify(request, metadata: metadata)',
  '}',
  'func session(for scope: DataEgressDestinationScope) -> URLSession {',
  '    switch scope {',
  '    case .localDevice:',
  '        return LoopbackURLSession.shared',
  '    case .remote:',
  '        return .shared',
  '    }',
  '}',
].join('\n') + '\n';
const validDiscovery = [
  'let scope = DataEgressDestination(url: validated).scope',
  'let configuration = Self.sessionConfiguration(for: scope, timeoutInterval: timeoutInterval)',
  'static func sessionConfiguration(for scope: DataEgressDestinationScope, timeoutInterval: TimeInterval) -> URLSessionConfiguration {',
  '    let configuration: URLSessionConfiguration',
  '    switch scope {',
  '    case .localDevice:',
  '        configuration = LoopbackURLSession.makeConfiguration()',
  '    case .remote:',
  '        configuration = .ephemeral',
  '    }',
  '    return configuration',
  '}',
].join('\n') + '\n';

function fixture(change, extraEnv = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'repository-hygiene-'));
  const run = (cmd, args, env = process.env) => spawnSync(cmd, args, {cwd: dir, env, encoding: 'utf8'});
  try {
    for (const folder of [
      'scripts',
      'bin',
      '.github/workflows',
      'Sources/IntelligenceKit',
      'Sources/IntegrationsKit',
      'Tests/PortavozUITests',
      'Tests/PortavozTestSupport',
      'Tests/PortavozAppTests',
    ]) mkdirSync(join(dir, folder), {recursive: true});
    writeFileSync(join(dir, 'scripts/check-repository-hygiene.sh'), hygiene);
    copyFileSync(new URL('.gitignore', root), join(dir, '.gitignore'));
    for (const match of hygiene.matchAll(/^bash -n (scripts\/\S+)$/gm)) {
      const target = join(dir, match[1]);
      mkdirSync(dirname(target), {recursive: true});
      writeFileSync(target, '#!/bin/bash\ntrue\n');
    }
    writeFileSync(join(dir, '.github/workflows/fixture.yml'), `steps:\n  - uses: actions/checkout@${'a'.repeat(40)}\n`);
    writeFileSync(join(dir, 'Sources/IntelligenceKit/LoopbackURLSession.swift'), validLoopbackSession);
    writeFileSync(join(dir, 'Sources/IntelligenceKit/OllamaService.swift'), validOllamaService);
    writeFileSync(join(dir, 'Sources/IntegrationsKit/URLSessionDataEgressGateway.swift'), validGateway);
    writeFileSync(join(dir, 'Sources/IntegrationsKit/BYOKModelDiscovery.swift'), validDiscovery);
    writeFileSync(join(dir, 'Tests/PortavozUITests/Fixture.swift'), '// synthetic\n');
    writeFileSync(join(dir, 'Tests/PortavozTestSupport/IsolatedUserDefaults.swift'), 'let d = UserDefaults(suiteName: name)\n');
    writeFileSync(join(dir, 'bin/node'), '#!/bin/sh\nif [ "$1" = scripts/dictation_ratchet.mjs ]; then echo ratchet-ran >&2; exit "${RATCHET_STATUS:-0}"; fi\nif [ "$1" = -e ]; then exec "${REAL_NODE}" "$@"; fi\nexit 0\n', {mode: 0o700});
    for (const name of ['python', 'python3']) writeFileSync(join(dir, 'bin', name), '#!/bin/sh\ntouch "$PYTHON_MARKER"\nexit 91\n', {mode: 0o700});
    assert.equal(run('git', ['init', '-q']).status, 0);
    assert.equal(run('git', ['add', '.']).status, 0);
    change?.(dir, run);
    const result = run('/bin/bash', ['scripts/check-repository-hygiene.sh'], {...process.env,
      PATH: join(dir, 'bin') + ':' + process.env.PATH,
      PYTHON_MARKER: join(dir, 'python-ran'),
      REAL_NODE: process.execPath,
      ...extraEnv});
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
test('repository hygiene rejects every other spelling of an unpinned action', () => {
  const sha = 'a'.repeat(40);
  const workflows = {
    'extension.yaml': '- uses: a/b@main',
    'flow.yml': '- { uses: a/b@main }',
    'json.yml': '- {"uses":"a/b@main"}',
    'quoted-key.yml': '- "uses": a/b@main',
    'comment-sha.yml': `- uses: a/b@main # was @${sha}`,
    'docker.yml': '- uses: docker://alpine:latest',
    'no-ref.yml': '- uses: a/b',
    'sequence.yml': '[uses: a/b@main]',
    'explicit-key.yml': '- ? uses\n    : a/b@main',
    'hidden-by-comment.yml': `- uses: #a/b@${sha}\n      a/b@main`,
    'next-line.yml': '- uses: >-\n    a/b@main',
  };
  const result = fixture(dir => {
    for (const [name, step] of Object.entries(workflows)) writeFileSync(join(dir, '.github/workflows', name), `steps:\n  ${step}\n`);
    mkdirSync(join(dir, '.github/actions/x'), {recursive: true});
    writeFileSync(join(dir, '.github/actions/x/action.yml'), 'runs:\n  steps:\n    - uses: a/b@main\n');
  });
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /\.github\/actions\/x\/action\.yml:/);
  for (const name of Object.keys(workflows)) assert.ok(result.stderr.includes('.github/workflows/' + name + ':'), name + ' was not reported');
});
test('repository hygiene accepts pinned, local and digest-pinned actions', () => {
  const result = fixture(dir => writeFileSync(join(dir, '.github/workflows/fixture.yml'),
    `steps:\n  # uses: a/b@main\n  - uses: a/b/sub@${'a'.repeat(40)} # v1\n  - name: reuses: cache\n    uses: ./.github/workflows/local.yml\n  - uses: docker://alpine@sha256:${'b'.repeat(64)}\n`));
  assert.equal(result.status, 0, result.stdout + result.stderr);
});

test('repository hygiene rejects inherited secrets, plain or escaped, in workflows', () => {
  const workflows = {
    'plain.yml': ['secrets: inherit'],
    'extension.yaml': ['secrets: inherit'],
    'quoted.yml': ['"secrets" : "inherit" # all'],
    'flow.yml': ['call: { name: "build #1", secrets: inherit }'],
    'json.yml': ['call: {"secrets":"inherit"}'],
    'next-line.yml': ['secrets: >-', '  inherit'],
    'anchor.yml': ['name: &s Inherit', 'secrets: *s'],
    'escaped-anchor.yml': ['name: &s "\\x69nherit"', 'secrets: *s'],
    'escape.yml': ['secrets: "\\x69nherit"'],
    'continuation.yml': ['secrets: "inh\\', '  erit"'],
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
test('hygiene fails when LoopbackURLSession.swift is missing', () => {
  const result = fixture(dir => rmSync(join(dir, 'Sources/IntelligenceKit/LoopbackURLSession.swift')));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /Missing Sources\/IntelligenceKit\/LoopbackURLSession\.swift/);
});
for (const token of [
  'connectionProxyDictionary = [:]',
  'urlCache = nil',
  'httpCookieStorage = nil',
  'httpCookieAcceptPolicy = .never',
  'httpShouldSetCookies = false',
  'urlCredentialStorage = nil',
  'requestCachePolicy = .reloadIgnoringLocalCacheData',
  'waitsForConnectivity = false',
]) test(`hygiene rejects LoopbackURLSession missing ${token}`, () => {
  const result = fixture(dir => writeFileSync(
    join(dir, 'Sources/IntelligenceKit/LoopbackURLSession.swift'),
    validLoopbackSession.replace(`${token}\n`, '')));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /LoopbackURLSession\.swift must set/);
});
for (const [name, content, pattern] of [
  ['OllamaService referencing URLSession.shared', validOllamaService + 'let s = URLSession.shared\n', /must not reference URLSession\.shared/],
  ['OllamaService defaulting to .shared', validOllamaService.replace('LoopbackURLSession.shared', '.shared'), /must not use bare \.shared/],
  ['OllamaService missing a LoopbackURLSession default', validOllamaService.split('\n').slice(0, 2).join('\n') + '\n', /must default all 3 probe methods/],
  ['gateway defaulting to .shared', validGateway.replace('session: URLSession? = nil', 'session: URLSession = .shared'), /must not default session or injectedSession to URLSession\.shared/],
  ['gateway swapping localDevice and remote arms', validGateway.replace('    case .localDevice:\n        return LoopbackURLSession.shared\n    case .remote:\n        return .shared', '    case .localDevice:\n        return .shared\n    case .remote:\n        return LoopbackURLSession.shared'), /case \.localDevice/],
  ['gateway dropping LoopbackModelGuard session', validGateway.replace('LoopbackModelGuard(session: session)', 'LoopbackModelGuard(session: .shared)'), /LoopbackModelGuard/],
  ['gateway commenting out LoopbackModelGuard session', validGateway.replace('try await LoopbackModelGuard(session: session).verify(request, metadata: metadata)', '// try await LoopbackModelGuard(session: session).verify(request, metadata: metadata)'), /LoopbackModelGuard/],
  ['gateway using Foundation.URLSession.shared', validGateway.replace('init(session: URLSession? = nil) {}', 'let extra = Foundation.URLSession.shared'), /URLSession\.shared/],
  ['gateway defaulting without whitespace', validGateway.replace('session: URLSession? = nil', 'session:URLSession=.shared'), /default session|URLSession\.shared/],
  ['gateway defaulting injectedSession to .shared', validGateway.replace('private let injectedSession: URLSession?', 'private let injectedSession: URLSession? = .shared'), /injectedSession|URLSession\.shared/],
  ['gateway remote arm returning LoopbackURLSession.shared', validGateway.replace('    case .remote:\n        return .shared', '    case .remote:\n        return LoopbackURLSession.shared'), /case \.remote/],
  ['gateway dropping normalizedRequest call in perform', validGateway.replace('Self.normalizedRequest(networkRequest, scope: metadata.destination.scope)', 'networkRequest'), /normalizedRequest/],
  ['discovery dropping LoopbackURLSession.makeConfiguration()', validDiscovery.replace('LoopbackURLSession.makeConfiguration()', 'URLSessionConfiguration.ephemeral'), /LoopbackURLSession\.makeConfiguration/],
  ['discovery dropping scope binding', validDiscovery.replace('let scope = DataEgressDestination(url: validated).scope\n', ''), /let scope = DataEgressDestination/],
  ['discovery dropping sessionConfiguration call', validDiscovery.replace('Self.sessionConfiguration(for: scope, timeoutInterval: timeoutInterval)\n', ''), /Self\.sessionConfiguration/],
  ['discovery swapping localDevice and remote arms', validDiscovery.replace('    case .localDevice:\n        configuration = LoopbackURLSession.makeConfiguration()\n    case .remote:\n        configuration = .ephemeral', '    case .localDevice:\n        configuration = .ephemeral\n    case .remote:\n        configuration = LoopbackURLSession.makeConfiguration()'), /case \.localDevice|case \.remote/],
  ['LoopbackURLSession missing ephemeral configuration', validLoopbackSession.replace('let configuration = URLSessionConfiguration.ephemeral\n', ''), /URLSessionConfiguration\.ephemeral/],
  ['LoopbackURLSession missing shared singleton wiring', validLoopbackSession.replace('public static let shared = URLSession(configuration: makeConfiguration())\n', ''), /makeConfiguration/],
  ['LoopbackURLSession setting connectionProxyDictionary = nil', validLoopbackSession + 'connectionProxyDictionary = nil\n', /connectionProxyDictionary = nil/],
  ['LoopbackURLSession referencing URLSession.shared', validLoopbackSession + 'let fallback = URLSession.shared\n', /URLSession\.shared/],
  ['OllamaService constructing URLSession(', validOllamaService + 'let custom = URLSession(configuration: .default)\n', /URLSession(?:\.init)?\(/],
  ['OllamaService constructing URLSession.init(', validOllamaService + 'let custom = URLSession.init(configuration: .default)\n', /URLSession(?:\.init)?\(/],
  ['OllamaService URLSession.shared after interpolated /* string', validOllamaService + 'let a = "x \\(f("/*"))"\nlet b = URLSession.shared\n', /URLSession\.shared/],
  ['OllamaService URLSession.shared after interpolated // string', validOllamaService + 'let a = "x \\(f("//"))"\nlet b = URLSession.shared\n', /URLSession\.shared/],
  ['gateway localDevice assigning URLSession.shared to local var', validGateway.replace('    case .localDevice:\n        return LoopbackURLSession.shared', '    case .localDevice:\n        let s = URLSession.shared\n        if false { return LoopbackURLSession.shared }\n        return s'), /case \.localDevice/],
  ['gateway localDevice assigning bare .shared to local var', validGateway.replace('    case .localDevice:\n        return LoopbackURLSession.shared', '    case .localDevice:\n        let s: URLSession = .shared\n        if false { return LoopbackURLSession.shared }\n        return s'), /case \.localDevice/],
  ['gateway localDevice hiding return .shared after interpolated brace', validGateway.replace('    case .localDevice:\n        return LoopbackURLSession.shared', '    case .localDevice:\n        let msg = "x \\(f("}"))"\n        _ = msg\n        return .shared'), /case \.localDevice/],
  ['OllamaService passing session: .shared', validOllamaService + 'let _ = isRunning(session: .shared)\n', /\.shared/],
  ['OllamaService missing httpShouldHandleCookies = false', validOllamaService.replace('request.httpShouldHandleCookies = false\n', ''), /httpShouldHandleCookies/],
  ['OllamaService missing cachePolicy = .reloadIgnoringLocalCacheData', validOllamaService.replace('request.cachePolicy = .reloadIgnoringLocalCacheData\n', ''), /cachePolicy/],
]) test(`hygiene rejects ${name}`, () => {
  const file = name.startsWith('LoopbackURLSession')
    ? 'Sources/IntelligenceKit/LoopbackURLSession.swift'
    : name.startsWith('OllamaService')
      ? 'Sources/IntelligenceKit/OllamaService.swift'
      : name.startsWith('gateway')
        ? 'Sources/IntegrationsKit/URLSessionDataEgressGateway.swift'
        : 'Sources/IntegrationsKit/BYOKModelDiscovery.swift';
  const result = fixture(dir => writeFileSync(join(dir, file), content));
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, pattern);
});
test('hygiene allows a comment line between case .localDevice and return LoopbackURLSession.shared', () => {
  const commented = validGateway.replace(
    '    case .localDevice:\n        return LoopbackURLSession.shared',
    '    case .localDevice:\n        // Keep loopback isolated from system proxies.\n        return LoopbackURLSession.shared');
  const result = fixture(dir => writeFileSync(
    join(dir, 'Sources/IntegrationsKit/URLSessionDataEgressGateway.swift'),
    commented));
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /Repository hygiene passed/);
});
