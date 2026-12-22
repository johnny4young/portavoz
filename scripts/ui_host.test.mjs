import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {
  FORBIDDEN_HOST_KEYS,
  HOST_IDENTIFIER_KEY,
  HOST_IN_PRODUCTS,
  HOST_IN_TEST_ROOT,
  ROOT,
  RUNNER_TARGET,
  contractProblems,
  dumpPlistXml,
  infoPlist,
  injectHost,
  injectProducts,
  loadPlist,
  parsePlistXml,
  projectSpec,
  runnerSpec,
} from './ui_host.mjs';

const IDENTIFIER = 'app.portavoz.mac.uitest-host';

function runDocument(overrides = {}) {
  return {
    [RUNNER_TARGET]: {
      UseUITargetAppProvidedByTests: true,
      DependentProductPaths: ['__TESTROOT__/Debug/PortavozUITests-Runner.app'],
      BundleIdentifiersForCrashReportEmphasis: ['app.portavoz.PortavozUITests'],
      ...overrides,
    },
  };
}

function specs() {
  const target = {
    sources: [{path: 'Tests'}],
    type: 'bundle',
    platform: 'macOS',
    deploymentTarget: '15.0',
    settings: {base: {A: '1'}},
  };
  const runner = {
    settings: {base: {SWIFT_VERSION: '6.0', MARKETING_VERSION: '0.1.0', CURRENT_PROJECT_VERSION: '1'}},
    targets: {PortavozUITests: structuredClone(target)},
  };
  const project = {
    ...structuredClone(runner),
    packages: {Portavoz: {path: '.'}},
  };
  project.targets.Portavoz = {
    deploymentTarget: '15.0',
    settings: {base: {[HOST_IDENTIFIER_KEY]: IDENTIFIER}},
    info: {properties: {CFBundleDevelopmentRegion: 'en'}},
  };
  return [project, runner];
}

// --- Plist round-trip tests ---

test('XML plist serializer and parser round-trip nested structures and entities', () => {
  const sample = {
    BoolTrue: true,
    BoolFalse: false,
    Count: 42,
    Ratio: 1.5,
    Text: 'A & B <tag> "quoted"',
    EmptyArray: [],
    EmptyDict: {},
    Nested: [{Key: 'Value', Items: ['one', 'two']}],
  };
  const xml = dumpPlistXml(sample);
  assert.deepEqual(parsePlistXml(xml), sample);
  if (process.platform === 'darwin') {
    const lint = spawnSync('plutil', ['-lint', '-'], {input: xml, encoding: 'utf8'});
    assert.equal(lint.status, 0, lint.stdout + lint.stderr);
  }
});

// --- XctestrunInjectionTests ---

test('the host becomes the target app and its crashes are emphasized', () => {
  const target = injectHost(runDocument(), IDENTIFIER)[RUNNER_TARGET];
  assert.equal(target.UITargetAppPath, HOST_IN_TEST_ROOT);
  assert.equal(Object.hasOwn(target, 'UseUITargetAppProvidedByTests'), false);
  assert.equal(target.DependentProductPaths[0], HOST_IN_TEST_ROOT);
  assert.ok(target.BundleIdentifiersForCrashReportEmphasis.includes(IDENTIFIER));
});

test('the pull request lane captures screenshots instead of video while nightly keeps video', () => {
  const prTarget = injectHost(runDocument(), IDENTIFIER)[RUNNER_TARGET];
  assert.equal(prTarget.PreferredScreenCaptureFormat, 'screenshots');
  const nightlyTarget = injectHost(runDocument(), IDENTIFIER, {keepVideo: true})[RUNNER_TARGET];
  assert.equal(Object.hasOwn(nightlyTarget, 'PreferredScreenCaptureFormat'), false);
});

test('a missing host refuses to inject', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-host-missing-'));
  try {
    mkdirSync(join(dir, 'Tests'));
    writeFileSync(join(dir, 'Tests/one.xctestrun'), dumpPlistXml(runDocument()));
    assert.throws(() => injectProducts(dir, IDENTIFIER), /not where/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('an ambiguous xctestrun refuses to inject', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-host-ambig-'));
  try {
    for (const name of ['one', 'two']) {
      writeFileSync(join(dir, `${name}.xctestrun`), dumpPlistXml(runDocument()));
    }
    assert.throws(() => injectProducts(dir, IDENTIFIER), /exactly one xctestrun.*found 2/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('injection rewrites the only xctestrun on disk', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ui-host-inject-'));
  try {
    const binary = join(dir, HOST_IN_PRODUCTS, 'Contents/MacOS/Portavoz');
    mkdirSync(join(binary, '..'), {recursive: true});
    writeFileSync(binary, '');
    const run = join(dir, 'one.xctestrun');
    writeFileSync(run, dumpPlistXml(runDocument()));
    injectProducts(dir, IDENTIFIER);
    assert.equal(loadPlist(readFileSync(run))[RUNNER_TARGET].UITargetAppPath, HOST_IN_TEST_ROOT);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

// --- RunnerContractTests ---

test('a matching runner has no contract problems', () => {
  assert.deepEqual(contractProblems(...specs()), []);
});

test('runner drift from the full project is named', () => {
  const mutations = [
    ['sources', [{path: 'Other'}]],
    ['deploymentTarget', '27.0'],
    ['settings', {base: {A: '2'}}],
    ['type', 'tool'],
    ['platform', 'iOS'],
  ];
  for (const [key, value] of mutations) {
    const [project, runner] = specs();
    project.targets.PortavozUITests[key] = value;
    assert.deepEqual(contractProblems(project, runner), [`PortavozUITests differs in ${key}`]);
  }
});

test('shared settings drift is named', () => {
  const [project, runner] = specs();
  project.settings.base.SWIFT_VERSION = '6.2';
  assert.deepEqual(contractProblems(project, runner), ['the shared settings differ']);
});

test('a runner with the app target or a package is refused', () => {
  const [project, runner] = specs();
  runner.targets.Portavoz = {};
  runner.packages = {Portavoz: {path: '.'}};
  const problems = contractProblems(project, runner);
  assert.match(problems[0], /the runner must have no app target/);
  assert.ok(problems.includes('the runner must link no package'));
});

test('a host key that acts like the shipping app is refused', () => {
  for (const key of [
    'CFBundleDocumentTypes',
    'SUFeedURL',
    'SUEnableAutomaticChecks',
    'SUPublicEDKey',
    'SUAllowsPackageUpdates',
    'SUVerifyUpdateBeforeExtraction',
    'SURequireSignedFeed',
    'SURequireFeedBundleIdentifier',
  ]) {
    assert.ok(FORBIDDEN_HOST_KEYS.includes(key), `FORBIDDEN_HOST_KEYS must include ${key}`);
  }
  for (const key of FORBIDDEN_HOST_KEYS) {
    const [project, runner] = specs();
    project.targets.Portavoz.info.properties[key] = 'x';
    assert.deepEqual(contractProblems(project, runner), [`the host must not declare ${key}`]);
  }
});

// --- WiringTests ---

test('every launch turns off window and scroll animations', () => {
  const support = readFileSync(join(ROOT, 'Tests/PortavozUITests/UITestSupport.swift'), 'utf8');
  const match = support.match(/^\s*app\.launchArguments = \[([\s\S]*?)^\s*\]$/m);
  assert.ok(match);
  const live = match[1].split('\n').map(line => line.split('//', 1)[0]).join('\n');
  for (const arg of [
    '"-NSAutomaticWindowAnimationsEnabled", "NO"',
    '"-NSWindowResizeTime", "0.001"',
    '"-NSScrollAnimationEnabled", "NO"',
  ]) {
    assert.ok(live.includes(arg), arg);
  }
});

test('only the pull request lane builds the products that drop video', () => {
  const pullRequest = readFileSync(join(ROOT, '.github/workflows/ci.yml'), 'utf8');
  const nightly = readFileSync(join(ROOT, '.github/workflows/ui-nightly.yml'), 'utf8');
  const builder = readFileSync(join(ROOT, 'scripts/build-ui-host-products.sh'), 'utf8');
  assert.ok(pullRequest.includes('make test-ui-host-products\n'));
  assert.ok(nightly.includes('make test-ui-host-products-mlx\n'));
  assert.equal(nightly.includes('make test-ui-host-products\n'), false);
  assert.ok(builder.includes('inject_args=(--keep-video)'));
});

test('the UI host contract runs before anything compiles', () => {
  const builder = readFileSync(join(ROOT, 'scripts/build-ui-host-products.sh'), 'utf8');
  assert.ok(builder.indexOf('scripts/ui_host.mjs verify') < builder.indexOf('swift build'));
});

test('hygiene owns this module and both shell scripts', () => {
  const hygiene = readFileSync(join(ROOT, 'scripts/check-repository-hygiene.sh'), 'utf8');
  assert.ok(hygiene.includes('scripts/ui_host.test.mjs'));
  for (const line of ['bash -n scripts/make-ui-host.sh', 'bash -n scripts/build-ui-host-products.sh']) {
    assert.ok(hygiene.includes(line), line);
  }
});

test('the full project app links what the SwiftPM app links', () => {
  const pkg = readFileSync(join(ROOT, 'Package.swift'), 'utf8');
  const project = readFileSync(join(ROOT, 'project.yml'), 'utf8');
  const appBlock = pkg.match(/name: "portavoz-app",\s*dependencies: \[([\s\S]*?)\n\s*\]/)[1];
  const secreteoMatch = appBlock.match(/\.product\(name: "([^"]+)", package: "secreteo"\)/);
  assert.ok(secreteoMatch, 'secreteo product missing from Package.swift');
  const secreteoProduct = secreteoMatch[1];
  const swiftpm = new Set();
  for (const match of appBlock.matchAll(/^\s*"(\w+)"|[\s,]"(\w+)"(?=,|\s*$)/gm)) {
    const name = match[1] || match[2];
    if (name && name !== 'Sparkle' && name !== secreteoProduct) {
      swiftpm.add(name);
    }
  }
  const afterPortavoz = project.split('    dependencies:\n      - package: Portavoz\n        products:\n')[1];
  const [section, others] = afterPortavoz.split('      - package: Sparkle');
  const projectLinked = new Set([...section.matchAll(/- (\w+)/g)].map(m => m[1]));
  assert.deepEqual(projectLinked, swiftpm);
  assert.ok(appBlock.includes('.product(name: "Sparkle", package: "Sparkle")'));
  assert.ok(others.includes(`- package: secreteo\n        product: ${secreteoProduct}`));
});

// --- HostAndRunnerSpecTests (when xcodegen is installed) ---

const hasXcodegen = spawnSync('which', ['xcodegen'], {stdio: 'ignore'}).status === 0;

test('tracked project specs satisfy UI host contract and plist parity', {skip: !hasXcodegen}, () => {
  const project = projectSpec(ROOT);
  const runner = runnerSpec(ROOT);
  const plist = infoPlist(project);
  const makeApp = readFileSync(join(ROOT, 'scripts/make-app.sh'), 'utf8');
  const shippingXml = makeApp
    .split("cat > \"$APP/Contents/Info.plist\" << 'PLIST'\n")[1]
    .split('\nPLIST')[0];
  const shipping = parsePlistXml(shippingXml);

  assert.deepEqual(contractProblems(project, runner), []);
  const properties = project.targets.Portavoz.info.properties;
  for (const [key, value] of Object.entries(properties)) {
    assert.deepEqual(plist[key], value, key);
  }
  assert.equal(plist.CFBundleIdentifier, IDENTIFIER);
  assert.equal(plist.CFBundleExecutable, 'Portavoz');
  assert.equal(plist.LSMinimumSystemVersion, '15.0');
  assert.notEqual(plist.CFBundleIdentifier, shipping.CFBundleIdentifier);
  assert.deepEqual(plist.UTExportedTypeDeclarations, shipping.UTExportedTypeDeclarations);

  const makeUiHost = readFileSync(join(ROOT, 'scripts/make-ui-host.sh'), 'utf8');
  for (const inherited of ['portavoz-cli', '--options runtime', 'make-app.sh', 'swift build --product']) {
    assert.equal(makeUiHost.includes(inherited), false, inherited);
  }
  assert.ok(makeUiHost.includes('packaging/portavoz-local.entitlements'));
  assert.ok(makeUiHost.includes('cp -R Resources/Fonts/Fraunces "$app/Contents/Resources/"'));
  assert.ok(makeApp.includes('cp -R Resources/Fonts/Fraunces "$APP/Contents/Resources/"'));
});

test('parsePlistXml decodes CDATA and fails closed on markup it does not support', () => {
  const wrap = body => `<?xml version="1.0"?><plist version="1.0">${body}</plist>`;
  assert.deepEqual(parsePlistXml(wrap('<dict><key>a</key><string><![CDATA[a<b]]></string></dict>')), {a: 'a<b'});
  const proto = parsePlistXml(wrap('<dict><key>__proto__</key><string>x</string></dict>'));
  assert.deepEqual(Object.keys(proto), ['__proto__']);
  assert.equal(Object.getPrototypeOf(proto), Object.prototype);
  for (const [body, pattern] of [
    ['<string>&nbsp;</string>', /undefined entity/],
    ['<string>R&D</string>', /Bare '&'/],
    ['<integer>9007199254740993</integer>', /Unsupported plist integer/],
    ['<integer>12abc</integer>', /Unsupported plist integer/],
    ['<string>a</string></plist><junk/><plist>', /after the plist root/],
    ['<string>a<b</string>', /Unsupported plist markup/],
  ]) {
    assert.throws(() => parsePlistXml(wrap(body)), pattern, body);
  }
});
