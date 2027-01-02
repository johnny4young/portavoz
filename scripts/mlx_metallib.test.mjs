import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync, writeFileSync, mkdtempSync, mkdirSync, copyFileSync, rmSync, existsSync, readdirSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';

const root = new URL('../', import.meta.url);
const builder = fileURLToPath(new URL('scripts/build-mlx-metallib.sh', root));
const makeApp = readFileSync(new URL('scripts/make-app.sh', root), 'utf8');
const bundle = 'mlx-swift_Cmlx.bundle';
const goodKernels = ['gated_delta_fused_chunk_float_128_8', 'seq_gated_delta_float_128_1', 'sdpa_vector_float_64',
  'steel_attention_float16_bq32', 'rmsfloat32'];
const metallib = names => Buffer.concat([Buffer.from('MTLB\0\0\0\0'), ...names.map(n => Buffer.from(`\0${n}\0`))]);
const git = (cwd, ...args) => {
  const r = spawnSync('git', ['-c', 'user.name=fixture', '-c', 'user.email=fixture@example.invalid', ...args], {cwd, encoding: 'utf8'});
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.trim();
};

function withDir(prefix, body) {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  try { return body(dir); } finally { rmSync(dir, {recursive: true, force: true}); }
}

// A repository copy whose xcodebuild "compiles" the fake mlx-swift checkout into a fake metallib.
function fixture(dir) {
  const repo = join(dir, 'repo'), mlx = join(dir, 'mlx-swift'), bin = join(dir, 'bin');
  for (const folder of [join(repo, 'scripts'), join(mlx, 'Source/Cmlx/mlx-generated/metal'), bin]) mkdirSync(folder, {recursive: true});
  copyFileSync(builder, join(repo, 'scripts/build-mlx-metallib.sh'));
  writeFileSync(join(mlx, 'Source/Cmlx/mlx-generated/metal/gated_delta_update.metal'), 'kernel void a() {}\n');
  writeFileSync(join(mlx, 'Source/Cmlx/mlx-generated/metal/gated_delta_update.h'), '#pragma once\n');
  writeFileSync(join(mlx, 'Source/Cmlx/host.cpp'), 'int x;\n');
  git(mlx, 'init', '-q'); git(mlx, 'add', '.'); git(mlx, 'commit', '-qm', 'one');
  writeFileSync(join(dir, 'default.metallib'), metallib(goodKernels));
  writeFileSync(join(bin, 'make'), '#!/bin/sh\nexit 0\n', {mode: 0o755});
  writeFileSync(join(bin, 'xcrun'), '#!/bin/sh\nexit "${XCRUN_STATUS:-0}"\n', {mode: 0o755});
  writeFileSync(join(bin, 'xcodebuild'), `#!/bin/sh
if [ "$1" = -showComponent ]; then [ -n "$METAL_COMPONENT" ] && echo 'Status: installed'; exit 0; fi
case " $* " in *" -onlyUsePackageVersionsFromResolvedFile "*) only=pinned ;; *) only=unpinned ;; esac
while [ $# -gt 0 ]; do [ "$1" = -derivedDataPath ] && derived="$2"; shift; done
if cmp -s Package.resolved "$WORKSPACE_PINS"; then echo "seeded $only" >> "$XCODEBUILD_LOG"; else echo "unseeded $only" >> "$XCODEBUILD_LOG"; fi
[ -z "$XCODEBUILD_STATUS" ] || exit "$XCODEBUILD_STATUS"
rm -rf "$derived/SourcePackages/checkouts/mlx-swift" && mkdir -p "$derived/SourcePackages/checkouts"
cp -R "$FAKE_MLX" "$derived/SourcePackages/checkouts/mlx-swift"
out="$derived/Build/Products/Debug/Portavoz.app/Contents/Resources/${bundle}/Contents/Resources"
mkdir -p "$out" && cp "$FAKE_METALLIB" "$out/default.metallib"
`, {mode: 0o755});
  const pin = (revision = git(mlx, 'rev-parse', 'HEAD')) => writeFileSync(join(repo, 'Package.resolved'), JSON.stringify({pins: [
    {identity: 'other', state: {revision: 'f'.repeat(40), version: '1.0.0'}},
    {identity: 'mlx-swift', state: {revision, version: '0.33.0'}}], version: 3}, null, 2));
  pin();
  const log = join(dir, 'xcodebuild.log');
  const workspacePins = join(repo, 'Portavoz.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved');
  const run = (env = {}) => spawnSync('/bin/bash', ['scripts/build-mlx-metallib.sh'], {cwd: repo, encoding: 'utf8',
    env: {...process.env, PATH: `${bin}:${process.env.PATH}`, XCODEBUILD_LOG: log, FAKE_MLX: mlx, WORKSPACE_PINS: workspacePins, XCODEBUILD_STATUS: '',
      FAKE_METALLIB: join(dir, 'default.metallib'), PORTAVOZ_SCRATCH: '', ...env}});
  const builds = () => existsSync(log) ? readFileSync(log, 'utf8').trim().split('\n') : [];
  const cache = join(repo, '.build/mlx');
  return {repo, mlx, dir, run, builds, pin, cache, workspacePins};
}

test('builds once, keys the cache by the compiled sources and reuses it', () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  const first = f.run();
  assert.equal(first.status, 0, first.stderr);
  assert.equal(first.stdout, `.build/mlx/${bundle}\n`);
  assert.deepEqual(f.builds(), ['seeded pinned'], 'xcodebuild must resolve the repository pins');
  assert.equal(existsSync(f.workspacePins), false, 'the seeded pins must not outlive the build');
  const revision = git(f.mlx, 'rev-parse', 'HEAD');
  const key = readFileSync(join(f.cache, 'key'), 'utf8');
  assert.match(key, new RegExp(`^mlx-swift 0\\.33\\.0 ${revision} metal-sources [0-9a-f]{64}\\n$`));

  const reuse = f.run();
  assert.equal(reuse.status, 0, reuse.stderr);
  assert.equal(reuse.stdout, first.stdout);
  assert.equal(f.builds().length, 1, 'a matching cache must not rebuild');

  writeFileSync(join(f.mlx, 'Source/Cmlx/mlx-generated/metal/gated_delta_update.metal'), 'kernel void b() {}\n');
  git(f.mlx, 'commit', '-qam', 'two');
  f.pin();
  const moved = f.run();
  assert.equal(moved.status, 0, moved.stderr);
  assert.equal(f.builds().length, 2, 'new Metal sources must rebuild the cache');
  assert.notEqual(readFileSync(join(f.cache, 'key'), 'utf8'), key);
}));

test('reuses a valid cache without the xcodebuild checkout, but not after its sources change', () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  assert.equal(f.run().status, 0);
  writeFileSync(join(f.repo, '.build/xcode-mlx/SourcePackages/checkouts/mlx-swift/Source/Cmlx/mlx-generated/metal/gated_delta_update.h'),
    '#pragma once\n// edited\n');
  const edited = f.run();
  assert.equal(edited.status, 0, edited.stderr);
  assert.equal(f.builds().length, 2, 'an edited checkout at the pinned revision must rebuild');
  rmSync(join(f.repo, '.build/xcode-mlx'), {recursive: true, force: true});
  const reuse = f.run();
  assert.equal(reuse.status, 0, reuse.stderr);
  assert.equal(reuse.stdout, `.build/mlx/${bundle}\n`);
  assert.equal(f.builds().length, 2, 'a missing xcodebuild checkout must not force a rebuild');
}));

test('rebuilds a cache whose metallib lacks the required kernels', () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  assert.equal(f.run().status, 0);
  writeFileSync(join(f.cache, bundle, 'Contents/Resources/default.metallib'), metallib(['rmsfloat32']));
  const healed = f.run();
  assert.equal(healed.status, 0, healed.stderr);
  assert.match(healed.stderr, /lacks the MLX kernels: gated_delta_fused_chunk seq_gated_delta sdpa_vector steel_attention\./);
  assert.equal(f.builds().length, 2);
}));

test('a build without the required kernels fails and caches nothing', () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  writeFileSync(join(dir, 'default.metallib'), metallib(goodKernels.filter(k => !k.includes('gated_delta'))));
  const result = f.run();
  assert.equal(result.status, 1, result.stderr);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /lacks the MLX kernels: gated_delta_fused_chunk seq_gated_delta\./);
  assert.equal(existsSync(f.cache), false);
}));

test('a build from sources other than the pinned revision fails and caches nothing', () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  f.pin('a'.repeat(40));
  const result = f.run();
  assert.equal(result.status, 1, result.stderr);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, new RegExp(`compiled mlx-swift ${git(f.mlx, 'rev-parse', 'HEAD')} but Package.resolved pins a{40}`));
  assert.equal(existsSync(f.cache), false);
}));

test('a Metal Toolchain only xcodebuild can see still builds', () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  const result = f.run({XCRUN_STATUS: '1', METAL_COMPONENT: '1'});
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(f.builds(), ['seeded pinned']);
}));

for (const failing of [false, true]) test(`restores an existing workspace Package.resolved after ${failing ? 'a failed' : 'a'} build`, () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  mkdirSync(join(f.workspacePins, '..'), {recursive: true});
  writeFileSync(f.workspacePins, 'previous pins\n');
  const result = f.run(failing ? {XCODEBUILD_STATUS: '65'} : {});
  assert.equal(result.status, failing ? 65 : 0, result.stderr);
  assert.deepEqual(f.builds(), ['seeded pinned']);
  assert.equal(readFileSync(f.workspacePins, 'utf8'), 'previous pins\n');
  assert.equal(existsSync(f.cache), !failing);
  if (failing) assert.equal(result.stdout, '');
}));

test('removes the seeded workspace pins after a failed build', () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  const result = f.run({XCODEBUILD_STATUS: '65'});
  assert.equal(result.status, 65);
  assert.equal(existsSync(f.workspacePins), false);
  assert.equal(existsSync(f.cache), false);
}));

test('a missing Metal Toolchain fails before building', () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  const result = f.run({XCRUN_STATUS: '1', METAL_COMPONENT: ''});
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /xcodebuild -downloadComponent MetalToolchain/);
  assert.deepEqual(f.builds(), []);
}));

test('the cache lives under PORTAVOZ_SCRATCH when it is set', () => withDir('mlx-metallib-', dir => {
  const f = fixture(dir);
  const scratch = join(dir, 'scratch');
  const result = f.run({PORTAVOZ_SCRATCH: scratch});
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, `${scratch}/mlx/${bundle}\n`);
  assert.equal(existsSync(f.cache), false);
}));

test('--verify accepts only a Metal library holding every required kernel', () => withDir('mlx-verify-', dir => {
  const verify = (bytes, name = 'lib') => {
    if (bytes !== undefined) writeFileSync(join(dir, name), bytes);
    return spawnSync('/bin/bash', [builder, '--verify', join(dir, name)], {encoding: 'utf8'});
  };
  assert.equal(verify(metallib(goodKernels)).status, 0);
  for (const [bytes, error] of [[Buffer.alloc(0), /missing or empty/], [undefined, /missing or empty/],
    [Buffer.from(`ELF\0${goodKernels.join('\0')}`), /not a Metal library/],
    [metallib(goodKernels.slice(1)), /lacks the MLX kernels: gated_delta_fused_chunk\./],
    [metallib(['xseq_gated_delta', ...goodKernels.slice(2)]), /lacks the MLX kernels: gated_delta_fused_chunk seq_gated_delta\./]]) {
    const result = verify(bytes, bytes === undefined ? 'absent' : 'lib');
    assert.equal(result.status, 1, result.stderr);
    assert.match(result.stderr, error);
  }
}));

test('--source-hash follows Metal sources only and rejects a tree without them', () => withDir('mlx-hash-', dir => {
  const metal = join(dir, 'Source/Cmlx/mlx/mlx/backend/metal/kernels');
  mkdirSync(metal, {recursive: true});
  const hash = () => spawnSync('/bin/bash', [builder, '--source-hash', dir], {encoding: 'utf8'});
  const empty = hash();
  assert.equal(empty.status, 1);
  assert.equal(empty.stdout, '');
  assert.match(empty.stderr, /no Metal sources/);
  writeFileSync(join(metal, 'rms_norm.metal'), 'kernel void rms() {}\n');
  writeFileSync(join(dir, 'Source/Cmlx/host.cpp'), 'int x;\n');
  const first = hash().stdout;
  assert.match(first, /^[0-9a-f]{64}\n$/);
  writeFileSync(join(dir, 'Source/Cmlx/host.cpp'), 'int y;\n');
  assert.equal(hash().stdout, first, 'host C++ is not part of the metallib');
  writeFileSync(join(metal, 'rms_norm.metal'), 'kernel void rms2() {}\n');
  assert.notEqual(hash().stdout, first);
  writeFileSync(join(metal, 'rms_norm.metal'), 'kernel void rms() {}\n');
  writeFileSync(join(metal, 'utils.h'), '#pragma once\n');
  assert.notEqual(hash().stdout, first, 'a new shader header changes the key');
}));

function block(start, end) {
  const from = makeApp.indexOf(start);
  assert.ok(from >= 0, `make-app.sh no longer contains ${start}`);
  const to = makeApp.indexOf(end, from);
  assert.ok(to >= 0, `make-app.sh no longer contains ${end} after ${start}`);
  return makeApp.slice(from, to + end.length);
}

test('an exported CDPATH never pollutes stdout or breaks relative --source-hash', () => withDir('mlx-cdpath-', dir => {
  const f = fixture(dir);
  const built = f.run({CDPATH: '.', PORTAVOZ_SCRATCH: 'scratch'});
  assert.equal(built.status, 0, built.stderr);
  assert.equal(built.stdout, `scratch/mlx/${bundle}\n`);

  const relHash = spawnSync('/bin/bash', [builder, '--source-hash', 'mlx-swift'], {
    cwd: dir,
    encoding: 'utf8',
    env: {...process.env, CDPATH: '.'},
  });
  assert.equal(relHash.status, 0, relHash.stderr);
  assert.match(relHash.stdout, /^[0-9a-f]{64}\n$/);
}));

for (const config of ['release', 'debug']) test(`make-app ${config} ${config === 'release' ? 'fails before building' : 'warns'} without a valid metallib`, () => withDir('make-app-mlx-', dir => {
  mkdirSync(join(dir, 'scripts')); mkdirSync(join(dir, 'app/Contents/Resources'), {recursive: true});
  mkdirSync(join(dir, `cache/${bundle}`), {recursive: true});
  const calls = join(dir, 'calls');
  writeFileSync(join(dir, 'scripts/build-mlx-metallib.sh'), '#!/bin/sh\necho call >> "$CALLS"\n'
    + '[ -n "$METALLIB_OK" ] || { echo "error: lacks the MLX kernels" >&2; exit 1; }\necho cache/mlx-swift_Cmlx.bundle\n', {mode: 0o755});
  const early = block('MLX_BUNDLE=""\nif [[ "$CONFIG" == release ]]', '\nfi\n');
  const late = block('if [[ -z "$MLX_BUNDLE" ]]', 'cp -R "$MLX_BUNDLE" "$APP/Contents/Resources/"\nfi\n');
  const script = `set -euo pipefail\nCONFIG=${config}\nAPP=app\n${early}echo built\n${late}echo continued\n`;
  const run = env => {
    rmSync(calls, {force: true});
    const result = spawnSync('/bin/bash', ['-c', script], {cwd: dir, encoding: 'utf8', env: {...process.env, CALLS: calls, ...env}});
    return {...result, calls: readFileSync(calls, 'utf8').trim().split('\n').length};
  };
  const failed = run({});
  assert.equal(failed.calls, 1);
  assert.equal(existsSync(join(dir, `app/Contents/Resources/${bundle}`)), false);
  if (config === 'release') {
    assert.equal(failed.status, 69, failed.stderr);
    assert.match(failed.stderr, /a release needs a valid MLX metallib/);
    assert.equal(failed.stdout, '', 'a release must fail before building');
  } else {
    assert.equal(failed.status, 0, failed.stderr);
    assert.equal(failed.stdout, 'built\ncontinued\n');
    assert.match(failed.stderr, /warning: shipping without the MLX metallib/);
  }
  const shipped = run({METALLIB_OK: '1'});
  assert.equal(shipped.status, 0, shipped.stderr);
  assert.equal(shipped.calls, 1, 'the metallib step runs once');
  assert.equal(existsSync(join(dir, `app/Contents/Resources/${bundle}`)), true);
}));

test('make-app builds and locates products with the same native flags', () => withDir('make-app-swift-', dir => {
  const log = join(dir, 'swift.log');
  writeFileSync(join(dir, 'swift'), `#!/bin/sh
if [ "$2" = --help ]; then printf '        native            - Native Build System\\n' | grep -v "$HIDE_NATIVE"; exit 0; fi
echo "$*" >> "$SWIFT_LOG"
case " $* " in *" --show-bin-path "*) echo /products ;; esac
`, {mode: 0o755});
  const script = `set -euo pipefail\nCONFIG=release\n${block('SWIFT_BUILD_FLAGS=(', 'BIN_DIR="$(swift build --show-bin-path "${SWIFT_BUILD_FLAGS[@]}")"')}\necho "$BIN_DIR"\n`;
  const run = env => {
    rmSync(log, {force: true});
    const result = spawnSync('/bin/bash', ['-c', script], {cwd: dir, encoding: 'utf8',
      env: {...process.env, PATH: `${dir}:${process.env.PATH}`, SWIFT_LOG: log, HIDE_NATIVE: 'never-matches', ...env}});
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, '/products\n');
    return {calls: readFileSync(log, 'utf8').trim().split('\n'), stderr: result.stderr};
  };
  assert.deepEqual(run({PORTAVOZ_SCRATCH: '', PORTAVOZ_SWIFT_JOBS: ''}).calls, [
    'build --product portavoz-app -c release --build-system native',
    'build --show-bin-path -c release --build-system native']);
  assert.deepEqual(run({PORTAVOZ_SCRATCH: '/scratch', PORTAVOZ_SWIFT_JOBS: '6'}).calls, [
    'build --product portavoz-app -c release --build-system native --scratch-path /scratch --jobs 6',
    'build --show-bin-path -c release --build-system native --scratch-path /scratch --jobs 6']);
  const legacy = run({PORTAVOZ_SCRATCH: '', PORTAVOZ_SWIFT_JOBS: '', HIDE_NATIVE: 'native'});
  assert.deepEqual(legacy.calls, ['build --product portavoz-app -c release', 'build --show-bin-path -c release']);
  assert.match(legacy.stderr, /no native build system/);
}));

test('no build script names a mktemp template with a suffix after its X\'s', () => {
  // macOS mktemp randomizes only trailing X's, so `name.XXXXXX.plist` is one fixed path.
  const scripts = new URL('scripts/', root);
  for (const name of [...readdirSync(scripts).filter(n => n.endsWith('.sh')).map(n => `scripts/${n}`), 'Makefile']) {
    const text = readFileSync(new URL(name, root), 'utf8');
    for (const match of text.matchAll(/mktemp[^\n]*?X{3,}[^X\s"'`)]/g)) assert.fail(`${name}: ${match[0]}`);
  }
});

test('make-app gives every run its own temp plists and removes them', () => withDir('make-app-tmp-', dir => {
  const setup = block('MAKE_APP_TMP=', 'trap cleanup EXIT\n');
  const script = `set -euo pipefail\n${setup}touch "$ICON_PLIST" "$PROFILE_PLIST"\necho "$ICON_PLIST $PROFILE_PLIST"\n`;
  const runs = [0, 1].map(() => spawnSync('/bin/bash', ['-c', script], {encoding: 'utf8', env: {...process.env, TMPDIR: dir}}));
  const paths = runs.map(r => { assert.equal(r.status, 0, r.stderr); return r.stdout.trim().split(' '); });
  assert.notEqual(paths[0][0], paths[1][0]);
  for (const [icon, profile] of paths) {
    assert.match(icon, /\.plist$/); assert.match(profile, /\.plist$/);
    assert.equal(existsSync(icon), false, 'cleanup must remove the temp folder');
  }
  assert.deepEqual(readdirSync(dir), []);
}));

test('swift-jinja stays on 2.x until the embedded models\' chat templates are qualified on 3.x', () => {
  // swift-transformers also accepts 3.x, which renders some templates differently.
  const {pins} = JSON.parse(readFileSync(new URL('Package.resolved', root), 'utf8'));
  assert.match(pins.find(pin => pin.identity === 'swift-jinja')?.state.version ?? '', /^2\./);
});
