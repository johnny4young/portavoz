import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const ROOT = fileURLToPath(new URL('..', import.meta.url));
const RUNNER = join(ROOT, 'scripts/run-vm-sequoia-smoke.sh');
const GUEST = join(ROOT, 'scripts/vm-sequoia-guest-smoke.sh');
const WORKFLOW = join(ROOT, '.github/workflows/sequoia-smoke.yml');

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
  assert.match(guest, /env -u PORTAVOZ_UI_TEST_DATABASE_PATH "\$app\/Contents\/MacOS\/portavoz-app" -use-temp-store/);
  assert.match(guest, /sequoia-vm-smoke-receipt/);
  assert.match(guest, /newCrashReports/);
  assert.match(guest, /-iname 'portavoz\*\.ips'/);
  assert.match(guest, /\/Library\/Logs\/DiagnosticReports/);
  assert.match(guest, /trap cleanup EXIT/);
  assert.match(guest, /trap 'exit 143' TERM/);
  assert.match(guest, /xattr -dr com\.apple\.quarantine -- "\$app"/);
  assert.match(guest, /app="smoke\/Portavoz\.app"/);
  assert.match(guest, /out_dir="smoke\/out"/);
  assert.match(guest, /hold_seconds="\$\{PORTAVOZ_SMOKE_HOLD_SECONDS:-6\}"/);
  assert.doesNotMatch(guest, /cat >"\$out_dir\/smoke-receipt\.json" <<EOF/);
});

test('guest smoke script validates CLI flags, refuses release app, and fails closed on invalid bundles', () => {
  const dir = mkdtempSync(join(tmpdir(), 'vm-sequoia-guest-'));
  try {
    const out = join(dir, 'out');
    let res = spawnSync(GUEST, ['--help'], {encoding: 'utf8'});
    assert.equal(res.status, 0, res.stderr);
    assert.match(res.stderr, /--app/);
    assert.match(res.stderr, /--out/);
    assert.match(res.stderr, /--hold-seconds/);

    for (const args of [
      ['--bogus'],
      ['--app'],
      ['--out'],
      ['--hold-seconds'],
      ['--hold-seconds', '0'],
      ['--hold-seconds', '08'],
      ['--hold-seconds', '010'],
      ['--hold-seconds', '121'],
      ['--hold-seconds', 'abc'],
      ['--app', '/Applications/Portavoz.app', '--out', out],
      ['--app', '/Applications//Portavoz.app', '--out', out],
      ['--app', '/Applications/./Portavoz.app', '--out', out],
      ['--app', '/Applications/Portavoz.app/Contents', '--out', out],
      ['--app', join(dir, 'Missing.app'), '--out', out],
    ]) {
      res = spawnSync(GUEST, args, {encoding: 'utf8'});
      assert.equal(res.status, 64, `expected exit 64 for ${args.join(' ')}, got ${res.status}: ${res.stderr}`);
      assert.doesNotMatch(res.stderr, /value too great for base/);
    }

    if (existsSync('/Applications/Portavoz.app')) {
      const link = join(dir, 'ReleaseLink.app');
      symlinkSync('/Applications/Portavoz.app', link);
      res = spawnSync(GUEST, ['--app', link, '--out', out], {encoding: 'utf8'});
      assert.equal(res.status, 64, `expected exit 64 for symlink to release app, got ${res.status}: ${res.stderr}`);
      assert.match(res.stderr, /Refusing to operate on the installed release copy/);
    }

    const noPlist = join(dir, 'NoPlist.app');
    mkdirSync(join(noPlist, 'Contents/MacOS'), {recursive: true});
    const npBin = join(noPlist, 'Contents/MacOS/portavoz-app');
    writeFileSync(npBin, '#!/usr/bin/env bash\nexit 0\n');
    chmodSync(npBin, 0o755);
    res = spawnSync(GUEST, ['--app', noPlist, '--out', out], {encoding: 'utf8'});
    assert.equal(res.status, 64);

    const nonExec = join(dir, 'NonExec.app');
    mkdirSync(join(nonExec, 'Contents/MacOS'), {recursive: true});
    writeFileSync(join(nonExec, 'Contents/Info.plist'), '<plist version="1.0"><dict/></plist>\n');
    writeFileSync(join(nonExec, 'Contents/MacOS/portavoz-app'), '#!/usr/bin/env bash\nexit 0\n');
    chmodSync(join(nonExec, 'Contents/MacOS/portavoz-app'), 0o644);
    res = spawnSync(GUEST, ['--app', nonExec, '--out', out], {encoding: 'utf8'});
    assert.equal(res.status, 64);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('sequoia-smoke workflow is manual, SHA-pinned, runs on hosted macos-15, and fails closed', () => {
  assert.equal(existsSync(WORKFLOW), true, 'missing .github/workflows/sequoia-smoke.yml');
  const workflow = readFileSync(WORKFLOW, 'utf8');

  assert.match(workflow, /^on:\n  workflow_dispatch:\s*$/m);
  assert.doesNotMatch(workflow, /^\s+(schedule|push|pull_request|pull_request_target):/m);
  assert.doesNotMatch(workflow, /secrets:\s*inherit/);
  assert.match(workflow, /^permissions:\n  contents: read\s*$/m);
  assert.match(workflow, /group:\s*sequoia-smoke-\$\{\{\s*github\.ref\s*\}\}/);

  const usesLines = [...workflow.matchAll(/uses:\s*([^\s#]+)/g)].map(m => m[1]);
  assert.ok(usesLines.length >= 4, 'expected pinned checkout, setup-node, upload-artifact, and download-artifact');
  for (const ref of usesLines) {
    assert.match(ref, /@[0-9a-f]{40}$/, `action is not pinned to a 40-char SHA: ${ref}`);
  }
  const persistMatches = workflow.match(/persist-credentials:\s*false/g) ?? [];
  assert.equal(persistMatches.length, 2, 'expected persist-credentials: false on both checkout steps');

  const buildJob = workflow.split('\n  build-app:\n')[1]?.split('\n  smoke-macos-15:\n')[0] ?? '';
  const smokeJob = workflow.split('\n  smoke-macos-15:\n')[1] ?? '';
  assert.ok(buildJob.length > 0, 'missing build-app job');
  assert.ok(smokeJob.length > 0, 'missing smoke-macos-15 job');

  assert.match(buildJob, /timeout-minutes:\s*\d+/);
  assert.match(buildJob, /scripts\/install-ci-xcodegen\.sh/);
  assert.match(buildJob, /ci_local_cache\.mjs mlx-key/);
  assert.match(buildJob, /scripts\/make-app\.sh/);
  assert.match(buildJob, /scripts\/swift-backdeploy-libs\.sh --verify/);
  assert.match(buildJob, /COPYFILE_DISABLE=1 tar -cf/);
  assert.match(buildJob, /if-no-files-found:\s*error/);
  assert.match(buildJob, /retention-days:\s*1/);

  assert.match(smokeJob, /runs-on:\s*macos-15\s*$/m);
  assert.match(smokeJob, /timeout-minutes:\s*\d+/);
  assert.match(smokeJob, /needs:\s*build-app/);
  assert.match(smokeJob, /actions\/download-artifact@/);
  assert.match(smokeJob, /rm -rf "\$RUNNER_TEMP\/app"/);
  assert.match(smokeJob, /codesign --verify --deep --strict "\$RUNNER_TEMP\/app\/Portavoz\.app"/);
  assert.match(smokeJob, /scripts\/swift-backdeploy-libs\.sh --verify/);
  assert.match(smokeJob, /scripts\/vm-sequoia-guest-smoke\.sh[\s\\]+--app /);
  assert.match(smokeJob, /--out /);
  assert.match(smokeJob, /--hold-seconds /);
  assert.match(smokeJob, /smoke-receipt\.json/);
  assert.match(smokeJob, /schemaVersion/);
  assert.match(smokeJob, /arch[^\n]*arm64/);
  assert.match(smokeJob, /bundleIdentifier[^\n]*app\.portavoz\.mac/);
  assert.match(smokeJob, /status[^\n]*passed/);
});

test('guest smoke receipt verifier rejects bad schemaVersion, arch, bundleIdentifier, and extra keys', () => {
  const workflow = readFileSync(WORKFLOW, 'utf8');
  const scriptMatch = workflow.match(/node -e '\n([\s\S]*?)\n          '/);
  assert.ok(scriptMatch, 'missing inline receipt verifier script');
  const verifier = scriptMatch[1];

  const dir = mkdtempSync(join(tmpdir(), 'vm-sequoia-receipt-'));
  try {
    mkdirSync(join(dir, 'sequoia-out'), {recursive: true});
    const receiptPath = join(dir, 'sequoia-out/smoke-receipt.json');
    const valid = {
      schemaVersion: 1,
      kind: 'sequoia-vm-smoke-receipt',
      status: 'passed',
      osVersion: '15.4',
      osBuild: '24E248',
      arch: 'arm64',
      bundleIdentifier: 'app.portavoz.mac',
      shortVersion: '2.6.0',
      bundleVersion: '1',
      holdSeconds: 8,
      stayedAlive: true,
      newCrashReports: 0,
    };
    const runVerify = obj => {
      writeFileSync(receiptPath, JSON.stringify(obj));
      return spawnSync(process.execPath, ['-e', verifier], {
        env: {...process.env, RUNNER_TEMP: dir},
        encoding: 'utf8',
      });
    };

    assert.equal(runVerify(valid).status, 0);
    for (const bad of [
      {...valid, schemaVersion: 2},
      {...valid, arch: 'x86_64'},
      {...valid, osVersion: '26.0'},
      {...valid, bundleIdentifier: 'com.evil.app'},
      {...valid, stayedAlive: false},
      {...valid, newCrashReports: 1},
      {...valid, extraKey: 'leak'},
    ]) {
      assert.equal(runVerify(bad).status, 1, `expected failure for ${JSON.stringify(bad)}`);
    }
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('guest smoke helpers match lowercase crash reports, escape JSON safely, and reap child on SIGTERM', () => {
  const dir = mkdtempSync(join(tmpdir(), 'vm-sequoia-helpers-'));
  try {
    const guest = readFileSync(GUEST, 'utf8');
    const crashFn = guest.match(/count_crash_reports\(\) \{[\s\S]*?\n\}/)?.[0];
    const termFn = guest.match(/terminate_app\(\) \{[\s\S]*?\n\}/)?.[0];
    const cleanupFn = guest.match(/cleanup\(\) \{[\s\S]*?\n\}/)?.[0];
    const receiptFn = guest.match(/write_receipt\(\) \{[\s\S]*?\n\}\n(?=\nwhile )/)?.[0];
    assert.ok(crashFn && termFn && cleanupFn && receiptFn, 'missing helper functions in guest smoke script');

    const fakeHome = join(dir, 'home');
    const diag = join(fakeHome, 'Library/Logs/DiagnosticReports');
    mkdirSync(diag, {recursive: true});
    writeFileSync(join(diag, 'portavoz-app-2026-12-31-080000.ips'), '{}');
    writeFileSync(join(diag, 'Portavoz-2026-12-31-080001.ips'), '{}');
    writeFileSync(join(diag, 'other-2026-12-31-080002.ips'), '{}');

    const countRes = spawnSync('/bin/bash', ['-c', `${crashFn}\ncount_crash_reports`], {
      env: {...process.env, HOME: fakeHome},
      encoding: 'utf8',
    });
    assert.equal(countRes.status, 0, countRes.stderr);
    assert.ok(Number(countRes.stdout.trim()) >= 2, `expected >=2 matching crash reports, got ${countRes.stdout}`);

    const receiptPath = join(dir, 'receipt.json');
    const jsonRes = spawnSync('/bin/bash', ['-c', `${receiptFn}\nwrite_receipt "$1"`, '_', receiptPath], {
      env: {
        ...process.env,
        SMOKE_STATUS: 'passed',
        SMOKE_OS_VERSION: '15.4',
        SMOKE_OS_BUILD: '24E248',
        SMOKE_ARCH: 'arm64',
        SMOKE_BUNDLE_ID: 'app.portavoz."evil\\test',
        SMOKE_SHORT_VERSION: '2.6.0\nline2',
        SMOKE_BUNDLE_VERSION: '1',
        SMOKE_HOLD_SECONDS: '8',
        SMOKE_STAYED_ALIVE: 'true',
        SMOKE_NEW_CRASHES: '0',
      },
      encoding: 'utf8',
    });
    assert.equal(jsonRes.status, 0, jsonRes.stderr);
    const parsed = JSON.parse(readFileSync(receiptPath, 'utf8'));
    assert.equal(parsed.bundleIdentifier, 'app.portavoz."evil\\test');
    assert.equal(parsed.shortVersion, '2.6.0\nline2');
    assert.equal(parsed.schemaVersion, 1);

    const pidFile = join(dir, 'child.pid');
    const driverPath = join(dir, 'trap-driver.sh');
    writeFileSync(driverPath, `#!/usr/bin/env bash
set -euo pipefail
app_pid=""
${termFn}
${cleanupFn}
trap cleanup EXIT
trap 'exit 143' TERM
sleep 30 &
app_pid=$!
echo "$app_pid" > "$1"
wait "$app_pid" || true
`, {mode: 0o755});
    const trapRes = spawnSync('/bin/bash', ['-c', `
      "$1" "$2" &
      driver=$!
      for _ in {1..50}; do [[ -s "$2" ]] && break; sleep 0.05; done
      child=$(cat "$2")
      kill -TERM "$driver"
      rc=0
      wait "$driver" || rc=$?
      sleep 0.2
      if kill -0 "$child" 2>/dev/null; then kill -KILL "$child" 2>/dev/null || true; echo "LEAKED"; exit 1; fi
      echo "REAPED rc=$rc"
    `, '_', driverPath, pidFile], {encoding: 'utf8'});
    assert.equal(trapRes.status, 0, trapRes.stdout + trapRes.stderr);
    assert.match(trapRes.stdout, /REAPED rc=143/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
