import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {randomUUID} from 'node:crypto';
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmdirSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import {homedir, tmpdir} from 'node:os';
import {basename, dirname, join, resolve} from 'node:path';
import {test} from 'node:test';
import {fileURLToPath} from 'node:url';
import * as MODULE from './production_sync_qualification.mjs';

const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const SCRIPT = resolve(dirname(fileURLToPath(import.meta.url)), 'production_sync_qualification.mjs');

function silentIo() {
  const out = [];
  return {
    stdout: {write: chunk => out.push(chunk)},
    out,
  };
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'production-sync-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function escapeXml(value) {
  return String(value)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
}

function buildInfoPlist(entries) {
  const rows = Object.entries(entries)
    .map(([key, value]) => `  <key>${escapeXml(key)}</key>\n  <string>${escapeXml(value)}</string>`)
    .join('\n');
  return `<?xml version="1.0" encoding="UTF-8"?>\n`
    + `<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n`
    + `<plist version="1.0">\n<dict>\n${rows}\n</dict>\n</plist>\n`;
}

function headCommit() {
  return spawnSync('git', ['rev-parse', 'HEAD'], {cwd: REPOSITORY, encoding: 'utf8'}).stdout.trim();
}

function makeLifecycle(phase, accountStatus, enabled, seed, {pending = 0, queued = 0, retrying = 0, failed = 0} = {}) {
  return {
    phase,
    accountStatus,
    isEnabled: enabled,
    initialSeedState: seed,
    pendingLocalChanges: pending,
    queuedTransfers: queued,
    retryingTransfers: retrying,
    failedTransfers: failed,
  };
}

function makeManifest(digest, contract) {
  return {
    schemaVersion: 1,
    kind: 'production-sync-qualification-run',
    runID: randomUUID(),
    createdAt: '2026-08-25T12:00:00Z',
    release: {
      version: '1.0.0',
      build: '202608250001',
      commit: headCommit(),
    },
    contractSHA256: digest,
    executableSHA256: '3'.repeat(64),
    codeResourcesSHA256: '5'.repeat(64),
    provisioningProfileSHA256: '6'.repeat(64),
    runNonce: '4'.repeat(64),
    corpus: {
      sha256: contract.corpus.sha256,
      meetingID: randomUUID(),
      speakerIDs: [randomUUID(), randomUUID()],
      segmentIDs: [randomUUID(), randomUUID()],
    },
  };
}

function makeApp(root) {
  const app = join(realpathSync(root), 'Portavoz Sync Qualification.app');
  const resources = join(app, 'Contents', 'Resources');
  const executableDir = join(app, 'Contents', 'MacOS');
  mkdirSync(resources, {recursive: true});
  mkdirSync(executableDir, {recursive: true});
  const executable = join(executableDir, 'portavoz-app');
  writeFileSync(executable, Buffer.from('exact qualification executable'));
  chmodSync(executable, 0o755);
  const codeResources = join(app, 'Contents', '_CodeSignature', 'CodeResources');
  mkdirSync(dirname(codeResources), {recursive: true});
  writeFileSync(codeResources, Buffer.from('exact sealed resources'));
  writeFileSync(join(app, 'Contents', 'embedded.provisionprofile'), Buffer.from('exact production profile'));
  const release = {
    version: '1.0.0',
    build: '202608250001',
    commit: headCommit(),
  };
  writeFileSync(
    join(app, 'Contents', 'Info.plist'),
    buildInfoPlist({
      CFBundleIdentifier: 'app.portavoz.mac',
      CFBundleDisplayName: 'Portavoz Sync Qualification',
      CFBundleName: 'Portavoz Sync Qualification',
      CFBundleExecutable: 'portavoz-app',
      CFBundleShortVersionString: release.version,
      CFBundleVersion: release.build,
      PortavozSourceCommit: release.commit,
    }),
    'utf8',
  );
  writeFileSync(join(resources, 'production-sync-qualification.json'), readFileSync(MODULE.DEFAULT_CONTRACT));
  return [app, release];
}

function makeReceipt(manifest, stage) {
  const key = `${stage.role}.${stage.id}`;
  const state = MODULE.EXPECTED_CORPUS_STATE[key];
  let live;
  let deleted;
  if (state === 'absent') {
    [live, deleted] = [0, 0];
  } else if (state === 'deleted') {
    [live, deleted] = [0, 1];
  } else {
    [live, deleted] = [1, 0];
  }
  let lifecycle;
  let account;
  if (key === 'a.prepare-existing') {
    lifecycle = makeLifecycle('localOnly', 'unknown', false, 'blocked');
    account = null;
  } else if (key === 'a.offline-prepare') {
    lifecycle = makeLifecycle('pending', 'available', true, 'complete', {pending: 1});
    account = '1'.repeat(64);
  } else if (key === 'a.offline-attempt') {
    lifecycle = makeLifecycle('failed', 'available', true, 'complete', {pending: 1, queued: 1});
    account = '1'.repeat(64);
  } else if (key === 'a.observe-signout') {
    lifecycle = makeLifecycle('paused', 'signedOut', true, 'blocked');
    account = '1'.repeat(64);
  } else if (key === 'a.observe-account-switch' || key === 'a.observe-account-restore') {
    lifecycle = makeLifecycle('localOnly', 'available', false, 'blocked');
    account = key.endsWith('switch') ? '2'.repeat(64) : '1'.repeat(64);
  } else if (key === 'a.pause' || key === 'b.pause') {
    lifecycle = makeLifecycle('localOnly', 'available', false, 'blocked');
    account = '1'.repeat(64);
  } else if (key === 'a.remove-device' || key === 'b.remove-device') {
    lifecycle = makeLifecycle('localOnly', 'unknown', false, 'blocked');
    account = '1'.repeat(64);
  } else {
    let initial = 'notRequested';
    if (
      stage.role === 'a'
      && key !== 'a.enable'
      && key !== 'a.enable-switched-account'
      && key !== 'a.enable-restored-account'
    ) {
      initial = 'complete';
    }
    lifecycle = makeLifecycle('synchronized', 'available', true, initial);
    account = key === 'a.enable-switched-account' ? '2'.repeat(64) : '1'.repeat(64);
  }
  return {
    schemaVersion: 1,
    kind: 'production-sync-stage',
    collectedAt: '2026-08-25T12:00:00Z',
    runID: manifest.runID,
    contractSHA256: manifest.contractSHA256,
    release: manifest.release,
    executableSHA256: manifest.executableSHA256,
    codeResourcesSHA256: manifest.codeResourcesSHA256,
    provisioningProfileSHA256: manifest.provisioningProfileSHA256,
    role: stage.role,
    stage: stage.id,
    roleSequence: stage.roleSequence,
    processNonce: randomUUID(),
    hostScopeSHA256: stage.role === 'a' ? 'a'.repeat(64) : 'b'.repeat(64),
    accountScopeSHA256: account,
    predecessorSHA256: null,
    liveStageMarkerSHA256: null,
    corpus: {
      sha256: manifest.corpus.sha256,
      state,
      liveMeetings: live,
      deletedMeetings: deleted,
    },
    lifecycle,
    pushWakes: key === 'b.await-push' ? 1 : 0,
    os: {
      major: 26,
      minor: stage.role === 'a' ? 1 : 0,
      patch: 1,
      build: stage.role === 'a' ? '25B78' : '25A362',
      architecture: 'arm64',
    },
  };
}

function makeLiveStageMarker(manifest, waiter) {
  return {
    schemaVersion: 1,
    kind: 'production-sync-live-stage',
    collectedAt: '2026-08-25T11:59:59Z',
    runID: manifest.runID,
    contractSHA256: manifest.contractSHA256,
    release: manifest.release,
    executableSHA256: manifest.executableSHA256,
    codeResourcesSHA256: manifest.codeResourcesSHA256,
    provisioningProfileSHA256: manifest.provisioningProfileSHA256,
    role: 'b',
    stage: 'await-push',
    processNonce: waiter.processNonce,
    hostScopeSHA256: waiter.hostScopeSHA256,
  };
}

function rewriteReceipts(evidence, contract, receipts) {
  const receiptsRoot = join(evidence, 'receipts');
  if (existsSync(receiptsRoot)) {
    for (const roleDir of readdirSync(receiptsRoot)) {
      const fullRole = join(receiptsRoot, roleDir);
      for (const file of readdirSync(fullRole)) {
        if (file.endsWith('.json')) {
          unlinkSync(join(fullRole, file));
        }
      }
    }
  }
  for (const role of contract.roles) {
    let predecessor = null;
    const roleStages = contract.stages
      .filter(stage => stage.role === role)
      .sort((left, right) => left.roleSequence - right.roleSequence);
    for (const stage of roleStages) {
      const key = `${role}.${stage.id}`;
      const receipt = receipts[key];
      receipt.predecessorSHA256 = predecessor;
      const filePath = MODULE.receiptPath(evidence, role, stage.roleSequence, stage.id);
      MODULE.atomicWriteJson(filePath, receipt);
      predecessor = MODULE.sha256File(filePath);
    }
  }
}

function makeEvidence(root) {
  const evidence = join(root, 'evidence');
  mkdirSync(evidence, {mode: 0o700});
  chmodSync(evidence, 0o700);
  const [contract, digest] = MODULE.loadContract();
  const manifest = makeManifest(digest, contract);
  MODULE.atomicWriteJson(join(evidence, 'run.json'), manifest);
  const receipts = {};
  for (const stage of contract.stages) {
    receipts[`${stage.role}.${stage.id}`] = makeReceipt(manifest, stage);
  }
  const marker = makeLiveStageMarker(manifest, receipts['b.await-push']);
  const markerPath = MODULE.liveStageMarkerPath(evidence, 'b.await-push');
  MODULE.atomicWriteJson(markerPath, marker);
  const markerDigest = MODULE.sha256File(markerPath);
  receipts['a.push-source'].liveStageMarkerSHA256 = markerDigest;
  receipts['b.await-push'].liveStageMarkerSHA256 = markerDigest;
  rewriteReceipts(evidence, contract, receipts);
  return {evidence, manifest, contract, receipts};
}

function assertFinalizerMutationFails(mutate, pattern) {
  withTempDir(root => {
    const {evidence, contract, receipts} = makeEvidence(root);
    mutate(receipts);
    rewriteReceipts(evidence, contract, receipts);
    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output: join(root, 'output')},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError && pattern.test(error.message),
    );
  });
}

test('exact checkout includes untracked source', () => {
  const source = readFileSync(SCRIPT, 'utf8');
  assert.ok(source.includes('--untracked-files=all'));
  assert.ok(!source.includes('--untracked-files=no'));
});

test('contract is finite, bilingual and contiguous', () => {
  const [contract, digest] = MODULE.loadContract();
  assert.deepEqual(contract.roles, ['a', 'b']);
  assert.deepEqual(contract.corpus.languages, ['en', 'es']);
  assert.equal(contract.stages.length, 27);
  assert.deepEqual(MODULE.stageCatalog(contract)['b.await-push'].requires, ['b.receive-retry']);
  assert.equal(MODULE.stageCatalog(contract)['a.push-source'].requiresLiveStage, 'b.await-push');
  assert.equal(MODULE.stageCatalog(contract)['a.offline-attempt'].externalAction, 'disable-network');
  assert.match(digest, /^[0-9a-f]{64}$/);
  for (const [role, count] of [['a', 18], ['b', 9]]) {
    assert.deepEqual(
      contract.stages
        .filter(stage => stage.role === role)
        .map(stage => stage.roleSequence)
        .sort((left, right) => left - right),
      Array.from({length: count}, (_, index) => index + 1),
    );
  }
});

test('initializes exact owner-only manifest from bundle', () => {
  withTempDir(root => {
    const [app, release] = makeApp(root);
    const workspace = join(root, 'workspace');
    let checkedCommit = null;
    MODULE.initialize(
      {app, workspace, version: release.version, build: release.build, commit: release.commit},
      {checkout: commit => { checkedCommit = commit; }, stdout: silentIo().stdout},
    );

    assert.equal(checkedCommit, release.commit);
    const manifestPath = join(workspace, 'run.json');
    MODULE.requireOwnerDirectory(workspace, 'workspace');
    MODULE.requireOwnerOnly(manifestPath, 'manifest');
    const manifest = MODULE.validateManifest(MODULE.loadJson(manifestPath, 'manifest'));
    assert.deepEqual(manifest.release, release);
    assert.equal(manifest.executableSHA256, MODULE.sha256File(join(app, 'Contents', 'MacOS', 'portavoz-app')));
    assert.equal(
      manifest.codeResourcesSHA256,
      MODULE.sha256File(join(app, 'Contents', '_CodeSignature', 'CodeResources')),
    );
    assert.equal(
      manifest.provisioningProfileSHA256,
      MODULE.sha256File(join(app, 'Contents', 'embedded.provisionprofile')),
    );
    const ids = [manifest.corpus.meetingID, ...manifest.corpus.speakerIDs, ...manifest.corpus.segmentIDs];
    assert.equal(new Set(ids).size, 5);
  });
});

test('stage rejects signature or profile drift before app launch', () => {
  for (const [relativePath, pattern] of [
    [join('Contents', '_CodeSignature', 'CodeResources'), /code resources differ/],
    [join('Contents', 'embedded.provisionprofile'), /provisioning profile differs/],
  ]) {
    withTempDir(root => {
      const [app, release] = makeApp(root);
      const workspace = join(root, 'workspace');
      MODULE.initialize(
        {app, workspace, version: release.version, build: release.build, commit: release.commit},
        {checkout: () => {}, stdout: silentIo().stdout},
      );
      writeFileSync(join(app, relativePath), Buffer.from('drifted after manifest'));

      let launched = false;
      assert.throws(
        () => MODULE.runStage(
          {app, workspace, role: 'a', stage: 'prepare-existing', timeout: null},
          {runProcess: () => { launched = true; return {status: 0}; }, stdout: silentIo().stdout},
        ),
        error => error instanceof MODULE.ProductionSyncQualificationError && pattern.test(error.message),
      );
      assert.equal(launched, false);
    });
  }
});

test('initializer rejects contract drift', () => {
  withTempDir(root => {
    const [app, release] = makeApp(root);
    const resource = join(app, 'Contents', 'Resources', 'production-sync-qualification.json');
    const document = JSON.parse(readFileSync(resource, 'utf8'));
    document.limits.maximumPushWakes = 9;
    writeFileSync(resource, JSON.stringify(document), 'utf8');

    assert.throws(
      () => MODULE.initialize(
        {app, workspace: join(root, 'workspace'), version: release.version, build: release.build, commit: release.commit},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError
        && /contract digest is not the frozen contract/.test(error.message),
    );
  });
});

test('initializer rejects nonempty workspace', () => {
  withTempDir(root => {
    const [app, release] = makeApp(root);
    const workspace = join(root, 'workspace');
    mkdirSync(workspace);
    writeFileSync(join(workspace, 'private.sqlite'), Buffer.from('do not overwrite'));

    assert.throws(
      () => MODULE.initialize(
        {app, workspace, version: release.version, build: release.build, commit: release.commit},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError && /absent or empty/.test(error.message),
    );
  });
});

test('stage workspace must be a strict home or temp descendant', () => {
  assert.throws(
    () => MODULE.requireStageWorkspaceLocation(realpathSync(homedir())),
    error => error instanceof MODULE.ProductionSyncQualificationError
      && /must be below home or the temporary directory/.test(error.message),
  );
  assert.throws(
    () => MODULE.requireStageWorkspaceLocation('/Volumes/external-run'),
    error => error instanceof MODULE.ProductionSyncQualificationError
      && /must be below home or the temporary directory/.test(error.message),
  );
  MODULE.requireStageWorkspaceLocation(join(realpathSync(tmpdir()), 'portavoz-sync-run'));
});

test('stage directory tree is owner-only and rejects symlink escape', () => {
  withTempDir(root => {
    const workspace = join(root, 'workspace');
    mkdirSync(workspace, {mode: 0o700});
    chmodSync(workspace, 0o700);

    const shell = MODULE.prepareStageDirectories(workspace, 'a');
    assert.equal(shell, join(workspace, 'app-shell', 'a'));
    for (const dir of [
      join(workspace, 'roles'),
      join(workspace, 'roles', 'a'),
      join(workspace, 'receipts'),
      join(workspace, 'receipts', 'a'),
      join(workspace, 'receipts', 'b'),
      join(workspace, 'live'),
      join(workspace, 'app-shell'),
      join(workspace, 'app-shell', 'a'),
    ]) {
      MODULE.requireOwnerDirectory(dir, dir);
    }

    const outside = join(root, 'outside');
    mkdirSync(outside, {mode: 0o700});
    chmodSync(outside, 0o700);
    const roles = join(workspace, 'roles');
    rmdirSync(join(roles, 'a'));
    rmdirSync(roles);
    symlinkSync(outside, roles, 'dir');
    assert.throws(
      () => MODULE.prepareStageDirectories(workspace, 'a'),
      error => error instanceof MODULE.ProductionSyncQualificationError && /must not be a symbolic link/.test(error.message),
    );
  });
});

test('contract rejects duplicate and orphaned stages', () => {
  const [contract] = MODULE.loadContract();

  const duplicate = structuredClone(contract);
  duplicate.stages.push(structuredClone(duplicate.stages[0]));
  assert.throws(() => MODULE.validateContract(duplicate), error => error instanceof MODULE.ProductionSyncQualificationError);

  const orphaned = structuredClone(contract);
  orphaned.stages[0].requires = ['b.unknown'];
  assert.throws(() => MODULE.validateContract(orphaned), error => error instanceof MODULE.ProductionSyncQualificationError);

  const repeated = structuredClone(contract);
  repeated.stages[1].requires = [...repeated.stages[1].requires, ...repeated.stages[1].requires];
  assert.throws(
    () => MODULE.validateContract(repeated),
    error => error instanceof MODULE.ProductionSyncQualificationError && /repeats a requirement/.test(error.message),
  );

  const cyclic = structuredClone(contract);
  cyclic.stages[0].requires = ['a.enable'];
  assert.throws(
    () => MODULE.validateContract(cyclic),
    error => error instanceof MODULE.ProductionSyncQualificationError && /cyclic/.test(error.message),
  );
});

test('stage refuses to launch before required receipt exists', () => {
  withTempDir(root => {
    const [app, release] = makeApp(root);
    const workspace = join(root, 'workspace');
    MODULE.initialize(
      {app, workspace, version: release.version, build: release.build, commit: release.commit},
      {checkout: () => {}, stdout: silentIo().stdout},
    );

    let launched = false;
    assert.throws(
      () => MODULE.runStage(
        {app, workspace, role: 'a', stage: 'enable', timeout: null},
        {runProcess: () => { launched = true; return {status: 0}; }, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError
        && /requires completed receipt a\.prepare-existing/.test(error.message),
    );
    assert.equal(launched, false);
  });
});

test('external actions require exact confirmation without becoming proof', () => {
  const [contract] = MODULE.loadContract();
  const catalog = MODULE.stageCatalog(contract);

  assert.throws(
    () => MODULE.validateExternalAction('a.offline-attempt', catalog['a.offline-attempt'], null),
    error => error instanceof MODULE.ProductionSyncQualificationError
      && /requires --confirm-external-action disable-network/.test(error.message),
  );
  MODULE.validateExternalAction('a.offline-attempt', catalog['a.offline-attempt'], 'disable-network');
  assert.throws(
    () => MODULE.validateExternalAction('a.enable', catalog['a.enable'], 'disable-network'),
    error => error instanceof MODULE.ProductionSyncQualificationError
      && /accepts no external-action confirmation/.test(error.message),
  );
});

test('stage environment drops every inherited portavoz override', () => {
  const database = '/private/tmp/workspace/app-shell/a/exact.sqlite';
  const environment = MODULE.qualificationEnvironment(database, {
    PATH: '/usr/bin:/bin',
    PORTAVOZ_RESET_APP_LANGUAGE: '1',
    PORTAVOZ_AUDIO_ROOT: '/private/library',
    PORTAVOZ_UI_TEST_DATABASE_PATH: '/private/other.sqlite',
  });
  assert.equal(environment.PATH, '/usr/bin:/bin');
  assert.equal(environment.PORTAVOZ_UI_TEST_DATABASE_PATH, database);
  assert.deepEqual(
    Object.keys(environment).filter(key => key.startsWith('PORTAVOZ_')),
    ['PORTAVOZ_UI_TEST_DATABASE_PATH'],
  );
});

test('stage reservation prevents duplicate processes and cleans up', () => {
  withTempDir(workspace => {
    const reservation = join(workspace, '.production-sync-a-enable.lock');
    writeFileSync(reservation, 'content-free reservation', 'utf8');
    assert.throws(
      () => MODULE.withStageReservation(workspace, 'a', 'enable', () => {
        assert.fail('an existing reservation must prevent entry');
      }),
      error => error instanceof MODULE.ProductionSyncQualificationError && /stage a\.enable is already running/.test(error.message),
    );

    unlinkSync(reservation);
    assert.throws(
      () => MODULE.withStageReservation(workspace, 'a', 'enable', () => {
        assert.equal(existsSync(reservation), true);
        assert.equal(statSync(reservation).mode & 0o777, 0o600);
        throw new Error('simulated crash');
      }),
      /simulated crash/,
    );
    assert.equal(existsSync(reservation), false);
  });
});

test('complete real-app receipt matrix finalizes admission', () => {
  withTempDir(root => {
    const {evidence, manifest} = makeEvidence(root);
    const output = join(root, 'output');
    let checkedCommit = null;

    MODULE.finalize(
      {evidenceRoot: evidence, output},
      {checkout: commit => { checkedCommit = commit; }, stdout: silentIo().stdout},
    );

    assert.equal(checkedCommit, manifest.release.commit);
    const qualification = MODULE.loadJson(join(output, 'qualification.json'), 'qualification');
    const [, release, scope, proofs] = MODULE.releaseReliability.validateQualificationReceipt(
      qualification,
      'qualification',
    );
    assert.deepEqual(release, manifest.release);
    assert.equal(scope, 'production-sync');
    assert.deepEqual(proofs, {admission: 'pass'});
    const authority = MODULE.loadJson(join(output, 'authority.json'), 'authority');
    assert.equal(
      qualification.authoritySHA256,
      MODULE.releaseReliability.canonicalDocumentSha256(authority),
    );
    assert.equal(authority.stages.length, 27);
    assert.equal(new Set(authority.hostScopes).size, 2);
    assert.notEqual(authority.accountScopes.original, authority.accountScopes.switched);
    const liveMarkerDigest = MODULE.sha256File(MODULE.liveStageMarkerPath(evidence, 'b.await-push'));
    assert.equal(authority.liveStageMarkerSHA256, liveMarkerDigest);
    assert.match(liveMarkerDigest, /^[0-9a-f]{64}$/);
    MODULE.requireOwnerOnly(join(output, 'qualification.json'), 'qualification');
    MODULE.requireOwnerOnly(join(output, 'authority.json'), 'authority');
  });
});

test('missing stage cannot finalize', () => {
  withTempDir(root => {
    const {evidence, contract} = makeEvidence(root);
    const stage = MODULE.stageCatalog(contract)['b.await-push'];
    unlinkSync(MODULE.receiptPath(evidence, 'b', stage.roleSequence, 'await-push'));

    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output: join(root, 'output')},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError && /missing stage receipt/.test(error.message),
    );
  });
});

test('missing live push marker cannot finalize', () => {
  withTempDir(root => {
    const {evidence} = makeEvidence(root);
    unlinkSync(MODULE.liveStageMarkerPath(evidence, 'b.await-push'));

    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output: join(root, 'output')},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError
        && /live-stage marker b\.await-push must be a regular file/.test(error.message),
    );
  });
});

test('push receipt must bind the live waiting process', () => {
  assertFinalizerMutationFails(
    receipts => { receipts['a.push-source'].liveStageMarkerSHA256 = 'f'.repeat(64); },
    /push-source did not consume the live await-push marker/,
  );
});

test('same host scope for both roles cannot finalize', () => {
  assertFinalizerMutationFails(
    receipts => {
      for (const receipt of Object.values(receipts)) {
        receipt.hostScopeSHA256 = 'a'.repeat(64);
      }
    },
    /two distinct Mac host scopes/,
  );
});

test('same account cannot satisfy account switch', () => {
  assertFinalizerMutationFails(
    receipts => {
      const original = receipts['a.enable'].accountScopeSHA256;
      receipts['a.observe-account-switch'].accountScopeSHA256 = original;
      receipts['a.enable-switched-account'].accountScopeSHA256 = original;
    },
    /another account/,
  );
});

test('inconsistent switched account cannot finalize', () => {
  assertFinalizerMutationFails(
    receipts => { receipts['a.enable-switched-account'].accountScopeSHA256 = 'e'.repeat(64); },
    /switched iCloud account scope is inconsistent/,
  );
});

test('role cannot change operating system mid-run', () => {
  assertFinalizerMutationFails(
    receipts => { receipts['b.pause'].os.build = '25A363'; },
    /role b changed operating system/,
  );
});

test('sequoia role cannot finalize', () => {
  assertFinalizerMutationFails(
    receipts => {
      for (const receipt of Object.values(receipts)) {
        if (receipt.role === 'a') {
          Object.assign(receipt.os, {major: 15, minor: 7, patch: 1, build: '24G90'});
        }
      }
    },
    /is not Tahoe or newer/,
  );
});

test('unsupported macOS major cannot finalize', () => {
  assertFinalizerMutationFails(
    receipts => { receipts['a.enable'].os.major = 25; },
    /is not Tahoe or newer/,
  );
});

test('broken predecessor chain cannot finalize', () => {
  withTempDir(root => {
    const {evidence, contract, receipts} = makeEvidence(root);
    const descriptor = MODULE.stageCatalog(contract)['a.edit-a'];
    const filePath = MODULE.receiptPath(evidence, 'a', descriptor.roleSequence, descriptor.id);
    receipts['a.edit-a'].predecessorSHA256 = 'f'.repeat(64);
    MODULE.atomicWriteJson(filePath, receipts['a.edit-a']);

    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output: join(root, 'output')},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError && /stage chain breaks/.test(error.message),
    );
  });
});

test('reused process cannot claim relaunch', () => {
  assertFinalizerMutationFails(
    receipts => { receipts['a.retry-relaunch'].processNonce = receipts['a.offline-attempt'].processNonce; },
    /distinct app process/,
  );
});

test('content-bearing receipt is rejected', () => {
  assertFinalizerMutationFails(
    receipts => { receipts['b.receive-existing'].transcript = 'private words'; },
    /forbidden content key transcript/,
  );
});

test('receipt with unknown field is rejected', () => {
  assertFinalizerMutationFails(
    receipts => { receipts['b.receive-existing'].unexpected = true; },
    /invalid shape/,
  );
});

test('wrong corpus state is rejected', () => {
  assertFinalizerMutationFails(
    receipts => { receipts['b.receive-existing'].corpus.state = 'editA'; },
    /wrong corpus state/,
  );
});

test('green offline attempt is rejected', () => {
  assertFinalizerMutationFails(
    receipts => {
      Object.assign(receipts['a.offline-attempt'].lifecycle, {
        phase: 'synchronized',
        pendingLocalChanges: 0,
        queuedTransfers: 0,
      });
    },
    /offline attempt did not fail or retry/,
  );
});

test('silent push requires a real wake', () => {
  assertFinalizerMutationFails(
    receipts => { receipts['b.await-push'].pushWakes = 0; },
    /lacks an APNs wake/,
  );
});

test('unexpected receipt file is rejected', () => {
  withTempDir(root => {
    const {evidence} = makeEvidence(root);
    MODULE.atomicWriteJson(join(evidence, 'receipts', 'a', '99-forged.json'), {schemaVersion: 1});
    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output: join(root, 'output')},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError && /unexpected stage receipts/.test(error.message),
    );
  });
});

test('unexpected empty evidence directory is rejected', () => {
  withTempDir(root => {
    const {evidence} = makeEvidence(root);
    mkdirSync(join(evidence, 'unclaimed'), {mode: 0o700});
    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output: join(root, 'output')},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError && /unexpected files/.test(error.message),
    );
  });
});

test('non-owner receipt is rejected', () => {
  withTempDir(root => {
    const {evidence, contract} = makeEvidence(root);
    const stage = MODULE.stageCatalog(contract)['a.edit-a'];
    chmodSync(MODULE.receiptPath(evidence, 'a', stage.roleSequence, 'edit-a'), 0o644);
    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output: join(root, 'output')},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError && /mode 0600/.test(error.message),
    );
  });
});

test('non-owner evidence root is rejected before finalization', () => {
  withTempDir(root => {
    const {evidence} = makeEvidence(root);
    chmodSync(evidence, 0o755);
    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output: join(root, 'output')},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError
        && /evidence root must have mode 0700/.test(error.message),
    );
  });
});

test('status lists every missing stage without minting receipt', () => {
  withTempDir(root => {
    chmodSync(root, 0o700);
    const [contract, digest] = MODULE.loadContract();
    MODULE.atomicWriteJson(join(root, 'run.json'), makeManifest(digest, contract));
    const io = silentIo();

    MODULE.status({evidenceRoot: root}, {stdout: io.stdout});

    const lines = io.out.join('').trim().split('\n');
    assert.equal(lines.length, contract.stages.length);
    assert.ok(lines.every(line => line.startsWith('MISSING')));
    assert.equal(existsSync(join(root, 'qualification.json')), false);
  });
});

test('status rejects an existing malformed receipt', () => {
  withTempDir(root => {
    const {evidence, contract} = makeEvidence(root);
    const descriptor = MODULE.stageCatalog(contract)['a.enable'];
    const filePath = MODULE.receiptPath(evidence, 'a', descriptor.roleSequence, descriptor.id);
    const document = MODULE.loadJson(filePath, 'receipt');
    document.stage = 'forged';
    MODULE.atomicWriteJson(filePath, document);

    const io = silentIo();
    assert.throws(
      () => MODULE.status({evidenceRoot: evidence}, {stdout: io.stdout}),
      error => error instanceof MODULE.ProductionSyncQualificationError
        && /invalid stage receipts: a\.enable/.test(error.message),
    );
    const lines = io.out.join('').trim().split('\n');
    assert.ok(lines.includes('INVALID a.enable'));
  });
});

test('finalizer publishes both files or neither', () => {
  withTempDir(root => {
    const {evidence} = makeEvidence(root);
    const output = join(root, 'output');
    const failSecond = (filePath, document) => {
      if (basename(filePath) === 'qualification.json') {
        const error = new Error('simulated publication failure');
        error.code = 'EIO';
        throw error;
      }
      MODULE.atomicWriteJson(filePath, document);
    };

    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output},
        {checkout: () => {}, writeJsonImpl: failSecond, stdout: silentIo().stdout},
      ),
      /simulated publication failure/,
    );
    assert.equal(existsSync(output), false);
    assert.deepEqual(readdirSync(root).filter(entry => entry.startsWith('.output.')), []);
  });
});

test('finalizer rejects existing or concurrently reserved output', () => {
  withTempDir(root => {
    const {evidence} = makeEvidence(root);
    const output = join(root, 'output');
    mkdirSync(output);

    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError && /output must be absent/.test(error.message),
    );

    rmdirSync(output);
    const lock = join(root, '.output.publish.lock');
    writeFileSync(lock, 'content-free reservation', 'utf8');
    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError
        && /publication is already in progress/.test(error.message),
    );
    assert.equal(existsSync(output), false);
    assert.equal(existsSync(lock), true);
  });
});

test('finalizer cannot publish inside its evidence root', () => {
  withTempDir(root => {
    const {evidence} = makeEvidence(root);
    assert.throws(
      () => MODULE.finalize(
        {evidenceRoot: evidence, output: join(evidence, 'authority')},
        {checkout: () => {}, stdout: silentIo().stdout},
      ),
      error => error instanceof MODULE.ProductionSyncQualificationError
        && /output must be outside the evidence root/.test(error.message),
    );
  });
});
