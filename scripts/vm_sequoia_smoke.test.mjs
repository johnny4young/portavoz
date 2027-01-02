import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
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
    assert.match(invocations[1], /--copy-in .*portavoz-resource-bench\.entitlements:smoke\/adhoc\.entitlements/);
    assert.match(invocations[1], /--env PORTAVOZ_RELEASE_COMMIT=/);
    assert.match(invocations[1], /--copy-out smoke\/out:/);
    assert.equal(invocations.some(line => /^(start|exec)\b/.test(line)), false);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

const writeReady = `[[ " $* " == *" -NSTreatUnknownArgumentsAsOpen NO "* && " $* " == *" -use-temp-store "* ]] || exit 1
while [[ $# -gt 0 && "$1" != "--services-ready-probe" ]]; do shift; done
echo portavoz-services-ready-v1 > "$2"`;

function runGuest(dir, {osVersion = '15.7', signature = 'adhoc', env = {}, appBody}) {
  const bin = join(dir, 'bin');
  mkdirSync(bin, {recursive: true});
  writeFileSync(join(bin, 'sw_vers'), `#!/usr/bin/env bash\necho ${osVersion}\n`, {mode: 0o755});
  writeFileSync(join(bin, 'codesign'), `#!/usr/bin/env bash
if [[ "$1" == "-dv" ]]; then echo "Signature=${signature}" >&2; else echo "$*" >> "${join(dir, 'codesign.log')}"; fi
`, {mode: 0o755});
  mkdirSync(join(dir, 'home/Library/Logs/DiagnosticReports'), {recursive: true});
  if (appBody) {
    mkdirSync(join(dir, 'smoke'), {recursive: true});
    const app = makeFakeBundle(join(dir, 'smoke'));
    writeFileSync(join(app, 'Contents/MacOS/portavoz-app'), `#!/usr/bin/env bash\n${appBody}\n`);
  }
  const res = spawnSync('bash', [GUEST], {
    cwd: dir,
    env: {...process.env, PATH: `${bin}:${process.env.PATH}`, HOME: join(dir, 'home'), PORTAVOZ_SMOKE_HOLD_SECONDS: '2', PORTAVOZ_SMOKE_READY_SECONDS: '2', ...env},
    encoding: 'utf8',
  });
  const receipt = join(dir, 'smoke/out/smoke-receipt.json');
  const log = join(dir, 'codesign.log');
  return {...res, signed: existsSync(log) ? readFileSync(log, 'utf8') : '', receipt: existsSync(receipt) ? JSON.parse(readFileSync(receipt, 'utf8')) : null};
}

const crashReport = '"$HOME/Library/Logs/DiagnosticReports/portavoz-app-2026-12-31-080000.ips"';
for (const {name, options, status, receipt} of [
  {
    name: 'passes an app that stays alive on a temporary store',
    options: {appBody: `${writeReady}\nexec sleep 30`},
    status: 0,
    receipt: {status: 'passed', servicesReady: true, stayedAlive: true, newCrashReports: 0},
  },
  {
    name: 'fails an app that stays alive without opening its services',
    options: {appBody: 'exec sleep 30'},
    status: 1,
    receipt: {status: 'failed', servicesReady: false, stayedAlive: true, newCrashReports: 0},
  },
  {
    name: 'refuses an app built from another commit',
    options: {env: {PORTAVOZ_RELEASE_COMMIT: 'a'.repeat(40)}, appBody: `${writeReady}\nexec sleep 30`},
    status: 65,
    receipt: null,
  },
  {
    name: 'fails an app that exits in the last second of the hold',
    options: {appBody: `${writeReady}\nsleep 1.5`},
    status: 1,
    receipt: {status: 'failed', servicesReady: true, stayedAlive: false, newCrashReports: 0},
  },
  {
    name: 'fails on a crash report named after the executable',
    options: {appBody: `${writeReady}\ntouch ${crashReport}\nexec sleep 30`},
    status: 1,
    receipt: {status: 'failed', servicesReady: true, stayedAlive: true, newCrashReports: 1},
  },
  {name: 'refuses a missing app', options: {}, status: 64, receipt: null},
  {name: 'refuses a system other than macOS 15', options: {osVersion: '26.1', appBody: 'exec sleep 30'}, status: 2, receipt: null},
]) {
  test(`guest smoke ${name}`, () => {
    const dir = mkdtempSync(join(tmpdir(), 'vm-sequoia-guest-'));
    try {
      const res = runGuest(dir, options);
      assert.equal(res.status, status, res.stderr);
      if (receipt) {
        const {status: outcome, servicesReady, stayedAlive, newCrashReports} = res.receipt;
        assert.deepEqual({status: outcome, servicesReady, stayedAlive, newCrashReports}, receipt);
      } else {
        assert.equal(res.receipt, null);
      }
    } finally {
      rmSync(dir, {recursive: true, force: true});
    }
  });
}

test('only an ad hoc copy is signed again without library validation', () => {
  for (const [signature, expected] of [['adhoc', /--sign - --entitlements smoke\/adhoc\.entitlements smoke\/Portavoz\.app/], ['size=9000', /^$/]]) {
    const dir = mkdtempSync(join(tmpdir(), 'vm-sequoia-guest-'));
    try {
      const res = runGuest(dir, {signature, appBody: `${writeReady}\nexec sleep 30`});
      assert.equal(res.status, 0, res.stderr);
      assert.match(res.signed, expected);
    } finally {
      rmSync(dir, {recursive: true, force: true});
    }
  }
  const read = path => readFileSync(join(ROOT, path), 'utf8');
  assert.doesNotMatch(read('scripts/make-app.sh'), /resource-bench|disable-library-validation/);
  for (const name of ['portavoz', 'portavoz-local']) {
    assert.doesNotMatch(read(`packaging/${name}.entitlements`), /disable-library-validation/);
  }
});

test('sequoia-smoke workflow stays manual, bounded, and runs the guest script on macos-15', () => {
  const workflow = readFileSync(join(ROOT, '.github/workflows/sequoia-smoke.yml'), 'utf8');
  assert.match(workflow, /^on:\n  workflow_dispatch:\n\npermissions:\n  contents: read\n/m);
  const jobs = workflow.split('\njobs:\n')[1].split(/^  (?=[a-z0-9-]+:$)/m).slice(1);
  assert.equal(jobs.length, 2);
  for (const job of jobs) assert.match(job, /^    timeout-minutes: \d+$/m);
  assert.match(jobs[1], /^    needs: build-app\n    runs-on: macos-15$/m);
  for (const job of jobs) assert.match(job, /^          PORTAVOZ_RELEASE_COMMIT: \$\{\{ github\.sha \}\}$/m);
  assert.match(jobs[1], /scripts\/vm-sequoia-guest-smoke\.sh/);
});
