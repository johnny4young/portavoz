import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync, writeFileSync, mkdtempSync, mkdirSync, rmSync, existsSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';

const root = new URL('../', import.meta.url);
const helper = fileURLToPath(new URL('scripts/swift-backdeploy-libs.sh', root));
const makeApp = readFileSync(new URL('scripts/make-app.sh', root), 'utf8');
const payload = readFileSync(new URL('scripts/verify-app-payload.sh', root), 'utf8');
const span = 'libswiftCompatibilitySpan.dylib';

function withDir(body) {
  const dir = mkdtempSync(join(tmpdir(), 'swift-backdeploy-'));
  try { return body(dir); } finally { rmSync(dir, {recursive: true, force: true}); }
}

// otool and xcrun stand-ins; otool answers from <OTOOL_FIXTURES>/<basename>.<kind>
// (not -L/-l suffixes: they collide on a case-insensitive volume).
function fixture(dir, {loads = [`@rpath/${span}`], rpaths = ['@executable_path/../Frameworks'], toolchain = {'6.2': span}} = {}) {
  const bin = join(dir, 'bin'), answers = join(dir, 'otool'), app = join(dir, 'Portavoz.app');
  const usr = join(dir, 'Toolchain/usr');
  for (const folder of [bin, answers, join(app, 'Contents/MacOS'), join(usr, 'bin')]) mkdirSync(folder, {recursive: true});
  writeFileSync(join(bin, 'otool'), `#!/bin/sh
case "$1" in -hv) s=header ;; -L) s=libraries ;; -l) s=commands ;; *) exit 2 ;; esac
answer="$OTOOL_FIXTURES/$(basename "$2").$s"
if [ -f "$answer" ]; then cat "$answer"; else echo "$2: is not an object file"; fi
`, {mode: 0o755});
  writeFileSync(join(bin, 'xcrun'), `#!/bin/sh
[ "$1 $2" = "--find swift" ] && echo "$FAKE_TOOLCHAIN/bin/swift"
`, {mode: 0o755});
  writeFileSync(join(app, 'Contents/MacOS/portavoz-app'), 'executable');
  writeFileSync(join(answers, 'portavoz-app.header'), 'MH_MAGIC_64 ARM64 ALL 0x00 EXECUTE 93 10760 PIE\n');
  writeFileSync(join(answers, 'portavoz-app.libraries'), ['portavoz-app:', '\t@rpath/Sparkle.framework/Versions/B/Sparkle (compatibility version 1.6.0)',
    '\t/usr/lib/swift/libswiftCore.dylib (compatibility version 1.0.0)', ...loads.map(l => `\t${l} (compatibility version 0.0.0)`)].join('\n') + '\n');
  writeFileSync(join(answers, 'portavoz-app.commands'), rpaths.map(p => `Load command 9\n          cmd LC_RPATH\n      cmdsize 32\n         path ${p} (offset 12)\n`).join(''));
  writeFileSync(join(answers, `${span}.header`), 'MH_MAGIC_64 ARM64 E USR00 DYLIB 19 2256 NOUNDEFS\n');
  for (const [version, name] of Object.entries(toolchain)) {
    mkdirSync(join(usr, `lib/swift-${version}/macosx`), {recursive: true});
    writeFileSync(join(usr, `lib/swift-${version}/macosx`, name), `swift ${version}`);
  }
  const run = mode => spawnSync('/bin/bash', [helper, mode, app], {encoding: 'utf8',
    env: {...process.env, PATH: `${bin}:${process.env.PATH}`, OTOOL_FIXTURES: answers, FAKE_TOOLCHAIN: usr}});
  return {app, run, embedded: join(app, 'Contents/Frameworks', span)};
}

test('verify rejects an app that loads a back-deployment library it does not embed', () => withDir(dir => {
  const result = fixture(dir).run('--verify');
  assert.equal(result.status, 65, result.stderr);
  assert.match(result.stderr, /does not embed libswiftCompatibilitySpan\.dylib; it would not launch on macOS 15/);
}));

test('embed copies the newest toolchain copy and then verifies', () => withDir(dir => {
  const f = fixture(dir, {toolchain: {'5.0': span, '6.2': span}});
  const result = f.run('--embed');
  assert.equal(result.status, 0, result.stderr);
  assert.equal(readFileSync(f.embedded, 'utf8'), 'swift 6.2');
  assert.equal(f.run('--verify').status, 0);
  assert.equal(existsSync(join(f.app, 'Contents/Frameworks/Sparkle.framework')), false, 'only libswift libraries are embedded');
}));

test('embed fails when the toolchain has no copy of a required library', () => withDir(dir => {
  const result = fixture(dir, {toolchain: {}}).run('--embed');
  assert.equal(result.status, 69, result.stderr);
  assert.match(result.stderr, /no back-deployment copy of libswiftCompatibilitySpan\.dylib/);
}));

test('verify requires an rpath that resolves into Contents/Frameworks', () => withDir(dir => {
  const f = fixture(dir, {rpaths: ['/usr/lib/swift', '@loader_path']});
  assert.equal(f.run('--embed').status, 65);
  assert.match(f.run('--verify').stderr, /has no @executable_path\/\.\.\/Frameworks rpath/);
}));

test('verify rejects a non-Mach-O embedded copy and a non-Mach-O executable', () => withDir(dir => {
  const f = fixture(dir);
  mkdirSync(join(f.app, 'Contents/Frameworks'));
  writeFileSync(join(f.app, 'Contents/Frameworks', 'libswiftCompatibilitySpan.dylib'), 'text');
  rmSync(join(dir, 'otool', `${span}.header`));
  assert.equal(f.run('--verify').status, 65);
  rmSync(join(dir, 'otool', 'portavoz-app.header'));
  const result = f.run('--verify');
  assert.equal(result.status, 65);
  assert.match(result.stderr, /is not a Mach-O executable/);
}));

test('an executable without @rpath Swift libraries needs nothing embedded', () => withDir(dir => {
  const f = fixture(dir, {loads: [], rpaths: []});
  assert.equal(f.run('--verify').status, 0);
  assert.equal(f.run('--embed').status, 0);
}));

test('packaging embeds after stripping and signs the copies before the app; the payload gate verifies them', () => {
  const embed = makeApp.indexOf('scripts/swift-backdeploy-libs.sh --embed "$APP"');
  assert.ok(embed > makeApp.indexOf('strip -x -S'), 'embed after the executable is final');
  assert.ok(embed < makeApp.indexOf('chmod -R u+rwX,go+rX,go-w "$APP"'));
  const signLibs = makeApp.indexOf('"$APP"/Contents/Frameworks/libswift*.dylib');
  assert.ok(signLibs > embed && signLibs < makeApp.indexOf('--entitlements "$SIGN_ENTITLEMENTS" "$APP"'));
  assert.match(payload, /scripts\/swift-backdeploy-libs\.sh" --verify "\$APP"/);
  assert.ok(payload.indexOf('swift-backdeploy-libs.sh') < payload.indexOf('--bundled-assets-status'),
    'the static check runs before the launch the build Mac would satisfy');
});
