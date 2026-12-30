import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const ROOT = fileURLToPath(new URL('..', import.meta.url));
const RUNNER = join(ROOT, 'scripts/run-vm-sequoia-smoke.sh');
const GUEST = join(ROOT, 'scripts/vm-sequoia-guest-smoke.sh');

function makeFakeBundle(dir) {
  const app = join(dir, 'Portavoz.app');
  mkdirSync(join(app, 'Contents/MacOS'), {recursive: true});
  writeFileSync(join(app, 'Contents/Info.plist'), '<plist version="1.0"><dict/></plist>\n');
  const bin = join(app, 'Contents/MacOS/portavoz-app');
  writeFileSync(bin, '#!/usr/bin/env bash\nexit 0\n');
  chmodSync(bin, 0o755);
  return app;
}

function makeFakeVmpal(dir, {state = 'stopped', argsLog}) {
  const cli = join(dir, 'fake-vmpal');
  writeFileSync(cli, `#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "${argsLog}"
if [[ "$1" == "info" ]]; then
  echo "Name: $2"
  echo "State: ${state}"
  exit 0
fi
if [[ "$1" == "run" ]]; then
  exit 0
fi
echo "Unexpected subcommand: $1" >&2
exit 99
`);
  chmodSync(cli, 0o755);
  return cli;
}

test('run-vm-sequoia-smoke refuses the installed release app and invalid bundles', () => {
  const dir = mkdtempSync(join(tmpdir(), 'vm-sequoia-smoke-'));
  try {
    let res = spawnSync(RUNNER, ['--app', '/Applications/Portavoz.app'], {encoding: 'utf8'});
    assert.equal(res.status, 64);
    assert.match(res.stderr, /Refusing to operate on the installed release copy/);

    res = spawnSync(RUNNER, ['--app', join(dir, 'Missing.app')], {encoding: 'utf8'});
    assert.equal(res.status, 64);
    assert.match(res.stderr, /App bundle not found/);

    const badApp = join(dir, 'Broken.app');
    mkdirSync(badApp);
    res = spawnSync(RUNNER, ['--app', badApp], {encoding: 'utf8'});
    assert.equal(res.status, 64);
    assert.match(res.stderr, /Invalid Portavoz app bundle/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('run-vm-sequoia-smoke requires a stopped golden VM and uses isolated background CoW run', () => {
  const dir = mkdtempSync(join(tmpdir(), 'vm-sequoia-smoke-'));
  try {
    const app = makeFakeBundle(dir);
    const out = join(dir, 'out');
    const runningLog = join(dir, 'running.log');
    const runningCli = makeFakeVmpal(dir, {state: 'running', argsLog: runningLog});

    let res = spawnSync(RUNNER, ['--app', app, '--output', out, '--vm', 'macos15-sequoia'], {
      env: {...process.env, VMPAL_CLI: runningCli},
      encoding: 'utf8',
    });
    assert.equal(res.status, 2);
    assert.match(res.stderr, /must be stopped before cloning/);

    const okLog = join(dir, 'ok.log');
    const okCli = makeFakeVmpal(dir, {state: 'stopped', argsLog: okLog});
    res = spawnSync(RUNNER, ['--app', app, '--output', out, '--vm', 'macos15-sequoia', '--hold-seconds', '4'], {
      env: {...process.env, VMPAL_CLI: okCli},
      encoding: 'utf8',
    });
    assert.equal(res.status, 0, res.stdout + res.stderr);
    const invocations = readFileSync(okLog, 'utf8').trim().split('\n');
    assert.equal(invocations.length, 2);
    assert.match(invocations[0], /^info macos15-sequoia$/);
    assert.match(invocations[1], /^run macos15-sequoia /);
    assert.match(invocations[1], /--in-background/);
    assert.match(invocations[1], /--isolated/);
    assert.match(invocations[1], /--env PORTAVOZ_SMOKE_HOLD_SECONDS=4/);
    assert.match(invocations[1], /--copy-in .*Portavoz\.app:smoke\/Portavoz\.app/);
    assert.match(invocations[1], /--copy-out smoke\/out:/);
    assert.equal(invocations.some(line => /^(start|exec)\b/.test(line)), false);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('guest smoke script enforces macOS 15, temporary store isolation, and content-free receipt', () => {
  const guest = readFileSync(GUEST, 'utf8');
  assert.match(guest, /"\$os_version" != 15\.\*/);
  assert.match(guest, /portavoz-app" -use-temp-store/);
  assert.match(guest, /"kind": "sequoia-vm-smoke-receipt"/);
  assert.match(guest, /"newCrashReports": \$new_crashes/);
});
