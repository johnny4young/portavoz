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

// Stand-ins for otool, install_name_tool and xcrun. The executable's load
// commands live in <dir>/state.json so install_name_tool edits what otool reports.
function fixture(dir, {loads = [`@rpath/${span}`], rpaths = ['@executable_path/../Frameworks'], toolchain = {'6.2': span},
  frameworks = {FoundationModels: 'weak', Speech: 'weak', AppKit: 'strong'}} = {}) {
  const bin = join(dir, 'bin'), app = join(dir, 'Portavoz.app'), state = join(dir, 'state.json');
  const usr = join(dir, 'Toolchain/usr');
  for (const folder of [bin, join(app, 'Contents/MacOS'), join(usr, 'bin')]) mkdirSync(folder, {recursive: true});
  writeFileSync(state, JSON.stringify({rpaths, frameworks, executable: true, dylibHeader: true}));
  writeFileSync(join(bin, 'otool'), `#!${process.execPath}
const fs = require('node:fs'), path = require('node:path');
const [flag, file] = process.argv.slice(2), s = JSON.parse(fs.readFileSync(process.env.FAKE_STATE, 'utf8'));
const name = path.basename(file), exe = name === 'portavoz-app' && s.executable;
const out = text => process.stdout.write(text + '\\n');
if (flag === '-hv' && exe) out('MH_MAGIC_64 ARM64 ALL 0x00 EXECUTE 93 10760 PIE');
else if (flag === '-hv' && name.startsWith('libswift') && s.dylibHeader) out('MH_MAGIC_64 ARM64 E USR00 DYLIB 19 2256 NOUNDEFS');
else if (flag === '-L' && exe) out([file + ':', '\\t@rpath/Sparkle.framework/Versions/B/Sparkle (compatibility version 1.6.0)',
  '\\t/usr/lib/swift/libswiftCore.dylib (compatibility version 1.0.0)',
  ...JSON.parse(process.env.FAKE_LOADS).map(l => '\\t' + l + ' (compatibility version 0.0.0)')].join('\\n'));
else if (flag === '-l' && exe) out([
  ...Object.entries(s.frameworks).map(([f, kind]) => \`          cmd \${kind === 'weak' ? 'LC_LOAD_WEAK_DYLIB' : 'LC_LOAD_DYLIB'}\\n      cmdsize 88\\n         name /System/Library/Frameworks/\${f}.framework/Versions/A/\${f} (offset 24)\`),
  ...s.rpaths.map(p => \`          cmd LC_RPATH\\n      cmdsize 32\\n         path \${p} (offset 12)\`)].join('\\n'));
else out(file + ': is not an object file');
`, {mode: 0o755});
  writeFileSync(join(bin, 'install_name_tool'), `#!${process.execPath}
const fs = require('node:fs'), [flag, value] = process.argv.slice(2), file = process.env.FAKE_STATE;
const s = JSON.parse(fs.readFileSync(file, 'utf8'));
if (flag === '-delete_rpath') s.rpaths = s.rpaths.filter(p => p !== value);
else if (flag === '-add_rpath') s.rpaths.push(value);
else process.exit(2);
fs.writeFileSync(file, JSON.stringify(s));
`, {mode: 0o755});
  writeFileSync(join(bin, 'xcrun'), `#!/bin/sh
[ "$1 $2" = "--find swift" ] && echo "$FAKE_TOOLCHAIN/bin/swift"
`, {mode: 0o755});
  writeFileSync(join(app, 'Contents/MacOS/portavoz-app'), 'executable');
  for (const [version, name] of Object.entries(toolchain)) {
    mkdirSync(join(usr, `lib/swift-${version}/macosx`), {recursive: true});
    writeFileSync(join(usr, `lib/swift-${version}/macosx`, name), `swift ${version}`);
  }
  const run = mode => spawnSync('/bin/bash', [helper, mode, app], {encoding: 'utf8',
    env: {...process.env, PATH: `${bin}:${process.env.PATH}`, FAKE_STATE: state, FAKE_LOADS: JSON.stringify(loads), FAKE_TOOLCHAIN: usr}});
  const edit = change => writeFileSync(state, JSON.stringify(change(JSON.parse(readFileSync(state, 'utf8')))));
  const rpathsNow = () => JSON.parse(readFileSync(state, 'utf8')).rpaths;
  return {app, run, edit, rpathsNow, embedded: join(app, 'Contents/Frameworks', span)};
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

test('verify requires an rpath that resolves into Contents/Frameworks, which embed adds', () => withDir(dir => {
  const f = fixture(dir, {rpaths: ['/usr/lib/swift', '@loader_path']});
  mkdirSync(join(f.app, 'Contents/Frameworks'));
  writeFileSync(f.embedded, 'dylib');
  assert.match(f.run('--verify').stderr, /has no @executable_path\/\.\.\/Frameworks rpath/);
  assert.equal(f.run('--embed').status, 0);
  assert.deepEqual(f.rpathsNow(), ['/usr/lib/swift', '@loader_path', '@executable_path/../Frameworks']);
}));

test('verify rejects a non-Mach-O embedded copy and a non-Mach-O executable', () => withDir(dir => {
  const f = fixture(dir);
  mkdirSync(join(f.app, 'Contents/Frameworks'));
  writeFileSync(f.embedded, 'text');
  f.edit(s => ({...s, dylibHeader: false}));
  assert.equal(f.run('--verify').status, 65);
  f.edit(s => ({...s, executable: false}));
  const result = f.run('--verify');
  assert.equal(result.status, 65);
  assert.match(result.stderr, /is not a Mach-O executable/);
}));

test('verify rejects a strong link to a framework macOS 15 lacks', () => withDir(dir => {
  for (const framework of ['FoundationModels', 'CoreAI', 'Speech']) {
    const f = fixture(join(dir, framework), {loads: [], frameworks: {AppKit: 'strong', [framework]: 'strong'}});
    const result = f.run('--verify');
    assert.equal(result.status, 65, framework);
    assert.match(result.stderr, new RegExp(`links ${framework} strongly; it would not launch on macOS 15`));
    f.edit(s => ({...s, frameworks: {...s.frameworks, [framework]: 'weak'}}));
    assert.equal(f.run('--verify').status, 0, framework);
  }
}));

test('embed drops absolute toolchain rpaths that verify rejects', () => withDir(dir => {
  const xcode = '/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift-6.2/macosx';
  const f = fixture(dir, {rpaths: ['/usr/lib/swift', '@loader_path', xcode, '@executable_path/../Frameworks']});
  mkdirSync(join(f.app, 'Contents/Frameworks'));
  writeFileSync(f.embedded, 'dylib');
  const rejected = f.run('--verify');
  assert.equal(rejected.status, 65);
  assert.match(rejected.stderr, /absolute rpaths outside \/usr\/lib\/swift: \/Applications\/Xcode\.app/);
  const embedded = f.run('--embed');
  assert.equal(embedded.status, 0, embedded.stderr);
  assert.deepEqual(f.rpathsNow(), ['/usr/lib/swift', '@loader_path', '@executable_path/../Frameworks']);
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
