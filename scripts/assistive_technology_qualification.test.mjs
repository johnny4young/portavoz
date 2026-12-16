import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {
  chmodSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import {spawn} from 'node:child_process';
import {tmpdir} from 'node:os';
import {basename, dirname, join, resolve} from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';

import * as assistive from './assistive_technology_qualification.mjs';
import * as reliability from './release_reliability.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const VERSION = '1.0.0';
const BUILD = '202608260001';
const COMMIT = 'a'.repeat(40);
const TIMESTAMP = '2026-08-26T12:00:00Z';

function deterministicUuid(seed) {
  const hex = createHash('sha256').update(seed).digest('hex');
  const part1 = hex.slice(0, 8);
  const part2 = hex.slice(8, 12);
  const part3 = `4${hex.slice(13, 16)}`;
  const part4 = `${['8', '9', 'a', 'b'][Number.parseInt(hex[16], 16) % 4]}${hex.slice(17, 20)}`;
  const part5 = hex.slice(20, 32);
  return `${part1}-${part2}-${part3}-${part4}-${part5}`;
}

function makeFixture() {
  const contractDocument = JSON.parse(readFileSync(assistive.DEFAULT_CONTRACT, 'utf8'));
  const [contract, contractDigest] = assistive.loadContract();
  const release = {version: VERSION, build: BUILD, commit: COMMIT};
  const app = {
    bundleIdentifier: 'app.portavoz.mac.dev',
    executableSHA256: '1'.repeat(64),
    infoPlistSHA256: '2'.repeat(64),
    codeResourcesSHA256: '3'.repeat(64),
    signingKind: 'developer-id',
    signingTeamScopeSHA256: '4'.repeat(64),
  };
  const manifest = {
    schemaVersion: 1,
    kind: 'assistive-technology-qualification-run',
    runID: '11111111-1111-4111-8111-111111111111',
    createdAt: TIMESTAMP,
    release,
    contractSHA256: contractDigest,
    candidateReceiptSHA256: '5'.repeat(64),
    app,
    runNonce: '6'.repeat(64),
  };
  return {contractDocument, contract, contractDigest, release, app, manifest};
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'assistive-qualification-test-'));
  let result;
  try {
    result = fn(dir);
  } catch (error) {
    rmSync(dir, {recursive: true, force: true});
    throw error;
  }
  if (result && typeof result.then === 'function') {
    return result.finally(() => rmSync(dir, {recursive: true, force: true}));
  }
  rmSync(dir, {recursive: true, force: true});
  return result;
}

function captureStream() {
  const chunks = [];
  return {
    write(chunk) {
      chunks.push(String(chunk));
      return true;
    },
    value() {
      return chunks.join('');
    },
  };
}

function writeCandidateReceipt(filePath, release) {
  const document = {
    schemaVersion: 1,
    kind: 'qualification',
    scope: 'candidate-automation',
    collectedAt: TIMESTAMP,
    release,
    proofs: reliability.QUALIFICATION_RECEIPTS['candidate-automation'].proofs.map((proof) => ({
      id: proof,
      state: 'pass',
    })),
  };
  writeFileSync(filePath, JSON.stringify(document));
  chmodSync(filePath, 0o600);
  return filePath;
}

function xmlEscape(text) {
  return String(text)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

function makeCandidateApp(root) {
  const app = join(root, 'Portavoz Dev.app');
  const macos = join(app, 'Contents', 'MacOS');
  const signature = join(app, 'Contents', '_CodeSignature');
  mkdirSync(macos, {recursive: true});
  mkdirSync(signature, {recursive: true});
  const info = {
    CFBundleIdentifier: 'app.portavoz.mac.dev',
    CFBundleDisplayName: 'Portavoz Dev',
    CFBundleName: 'Portavoz Dev',
    CFBundleExecutable: 'Portavoz',
    CFBundleShortVersionString: VERSION,
    CFBundleVersion: BUILD,
    PortavozSourceCommit: COMMIT,
  };
  const plistEntries = Object.entries(info)
    .map(([key, value]) => `  <key>${xmlEscape(key)}</key>\n  <string>${xmlEscape(value)}</string>`)
    .join('\n');
  const plistXml =
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    + `<plist version="1.0">\n<dict>\n${plistEntries}\n</dict>\n</plist>\n`;
  writeFileSync(join(app, 'Contents', 'Info.plist'), plistXml, 'utf8');
  const executable = join(macos, 'Portavoz');
  writeFileSync(executable, Buffer.from('candidate executable'));
  chmodSync(executable, 0o755);
  writeFileSync(join(signature, 'CodeResources'), Buffer.from('candidate seal'));
  return app;
}

function systemObservation(major = 26, host = '7'.repeat(64)) {
  return {
    hostScopeSHA256: host,
    os: {
      major,
      minor: major === 15 ? 6 : 0,
      patch: 0,
      build: major === 15 ? '24G90' : '25A123',
      architecture: 'arm64',
    },
  };
}

function rewriteOwnerJson(filePath, document) {
  writeFileSync(filePath, JSON.stringify(document));
  chmodSync(filePath, 0o600);
}

function startBoundaries(fixture, appInfo, overrides = {}) {
  return {
    loadRunImpl: () => [fixture.manifest, fixture.contract, fixture.contractDigest],
    requireExactCheckoutImpl: () => {},
    ensureAppMatchesManifestImpl: () => appInfo,
    currentSystemObservationImpl: () => systemObservation(),
    requireTechnologyActiveImpl: () => ({
      authority: 'human-observed',
      systemObserved: null,
    }),
    runningCandidatePidsImpl: () => [],
    processIdentityImpl: () => 'Wed Aug 26 12:00:00 2026',
    stdout: captureStream(),
    ...overrides,
  };
}

function materializeActiveLocale(fixture, root, technology, locale) {
  if (!existsSync(root)) {
    mkdirSync(root, {mode: 0o700});
  }
  chmodSync(root, 0o700);
  const platform = 'tahoe';
  const proof = assistive.proofFor(fixture.contract, technology, platform);
  const cellPath = assistive.prepareCellDirectories(root, proof);
  const activation =
    technology === 'voiceover'
      ? {authority: 'nsworkspace-and-human', systemObserved: true}
      : {authority: 'human-observed', systemObserved: null};
  const cell = {
    schemaVersion: 1,
    kind: 'assistive-technology-cell',
    createdAt: TIMESTAMP,
    runID: fixture.manifest.runID,
    proof,
    technology,
    platform,
    release: fixture.release,
    contractSHA256: fixture.contractDigest,
    candidateReceiptSHA256: fixture.manifest.candidateReceiptSHA256,
    app: fixture.app,
    cellNonce: deterministicUuid(`cell:${proof}`),
    hostScopeSHA256: '7'.repeat(64),
    os: systemObservation().os,
  };
  assistive.atomicWriteJson(join(cellPath, 'cell.json'), cell);
  const session = {
    schemaVersion: 1,
    kind: 'assistive-technology-locale-session',
    startedAt: TIMESTAMP,
    runID: fixture.manifest.runID,
    proof,
    technology,
    platform,
    locale,
    release: fixture.release,
    contractSHA256: fixture.contractDigest,
    candidateReceiptSHA256: fixture.manifest.candidateReceiptSHA256,
    app: fixture.app,
    cellNonce: cell.cellNonce,
    processNonce: deterministicUuid(`process:${proof}-${locale}`),
    processID: 4312,
    processStarted: 'Wed Aug 26 12:00:00 2026',
    seedReadySHA256: assistive.sha256Bytes(Buffer.alloc(0)),
    activation,
  };
  assistive.atomicWriteJson(assistive.sessionPath(cellPath, locale), session);
  const runtime = assistive.runtimePath(cellPath, locale);
  mkdirSync(runtime, {mode: 0o700});
  const appInfo = {
    path: join(dirname(root), 'Portavoz Dev.app'),
    executable: join(dirname(root), 'Portavoz Dev.app', 'Contents', 'MacOS', 'Portavoz'),
    release: fixture.release,
    identity: fixture.app,
  };
  return {
    root,
    cellPath,
    cell,
    session,
    appInfo,
    technology,
    locale,
    system: systemObservation(),
  };
}

function activeBoundaries(fixture, context, overrides = {}) {
  return {
    loadActiveContextImpl: () => [
      fixture.manifest,
      fixture.contract,
      context.appInfo,
      context.system,
      context.cell,
      context.cellPath,
    ],
    requireExactCheckoutImpl: () => {},
    requireTechnologyActiveImpl: () => context.session.activation,
    stdout: captureStream(),
    ...overrides,
  };
}

function observeArgs(context, checkpoint, outcome) {
  return {
    evidenceRoot: context.root,
    app: context.appInfo.path,
    technology: context.technology,
    locale: context.locale,
    checkpoint,
    outcome,
    confirmTechnologyActive: context.technology,
    confirmObservation: `${checkpoint}:${outcome}`,
  };
}

function writeAllObservations(fixture, context, manifest = fixture.manifest) {
  let predecessor = null;
  for (const checkpoint of fixture.contract.checkpoints) {
    const document = {
      schemaVersion: 1,
      kind: 'assistive-technology-observation',
      collectedAt: TIMESTAMP,
      runID: manifest.runID,
      proof: context.cell.proof,
      technology: context.technology,
      platform: context.cell.platform,
      locale: context.locale,
      checkpoint: checkpoint.id,
      sequence: checkpoint.sequence,
      state: 'pass',
      observationAuthority: context.session.activation.authority,
      release: fixture.release,
      contractSHA256: fixture.contractDigest,
      candidateReceiptSHA256: manifest.candidateReceiptSHA256,
      app: fixture.app,
      cellNonce: context.cell.cellNonce,
      processNonce: context.session.processNonce,
      hostScopeSHA256: context.cell.hostScopeSHA256,
      os: context.cell.os,
      predecessorSHA256: predecessor,
    };
    const target = assistive.receiptPath(
      context.cellPath,
      context.locale,
      checkpoint.sequence,
      checkpoint.id,
    );
    assistive.atomicWriteJson(target, document);
    predecessor = assistive.sha256File(target);
  }
  return predecessor;
}

function materializeCompleteRun(fixture, root, tahoeHost = '8'.repeat(64)) {
  const candidate = writeCandidateReceipt(join(root, 'candidate.json'), fixture.release);
  const evidence = join(root, 'evidence');
  mkdirSync(evidence, {mode: 0o700});
  const manifest = structuredClone(fixture.manifest);
  manifest.candidateReceiptSHA256 = assistive.sha256File(candidate);
  assistive.atomicWriteJson(join(evidence, 'run.json'), manifest);
  let cellIndex = 0;
  let processIndex = 0;
  for (const technology of ['voiceover', 'voice-control']) {
    for (const [platform, major, host] of [['tahoe', 26, tahoeHost]]) {
      cellIndex += 1;
      const proof = assistive.proofFor(fixture.contract, technology, platform);
      const cellPath = assistive.prepareCellDirectories(evidence, proof);
      const operatingSystem = systemObservation(major, host).os;
      const cell = {
        schemaVersion: 1,
        kind: 'assistive-technology-cell',
        createdAt: TIMESTAMP,
        runID: manifest.runID,
        proof,
        technology,
        platform,
        release: fixture.release,
        contractSHA256: fixture.contractDigest,
        candidateReceiptSHA256: manifest.candidateReceiptSHA256,
        app: fixture.app,
        cellNonce: deterministicUuid(`cell-${cellIndex}`),
        hostScopeSHA256: host,
        os: operatingSystem,
      };
      assistive.atomicWriteJson(join(cellPath, 'cell.json'), cell);
      for (const locale of assistive.EXPECTED_LOCALE_IDS) {
        processIndex += 1;
        const activation =
          technology === 'voiceover'
            ? {authority: 'nsworkspace-and-human', systemObserved: true}
            : {authority: 'human-observed', systemObserved: null};
        const session = {
          schemaVersion: 1,
          kind: 'assistive-technology-locale-session',
          startedAt: TIMESTAMP,
          runID: manifest.runID,
          proof,
          technology,
          platform,
          locale,
          release: fixture.release,
          contractSHA256: fixture.contractDigest,
          candidateReceiptSHA256: manifest.candidateReceiptSHA256,
          app: fixture.app,
          cellNonce: cell.cellNonce,
          processNonce: deterministicUuid(`process-${processIndex}`),
          processID: 4000 + processIndex,
          processStarted: `Wed Aug 26 12:00:${String(processIndex).padStart(2, '0')} 2026`,
          seedReadySHA256: assistive.sha256Bytes(Buffer.alloc(0)),
          activation,
        };
        const sessionFile = assistive.sessionPath(cellPath, locale);
        assistive.atomicWriteJson(sessionFile, session);
        const context = {
          cellPath,
          cell,
          session,
          technology,
          locale,
        };
        const lastDigest = writeAllObservations(fixture, context, manifest);
        const completion = {
          schemaVersion: 1,
          kind: 'assistive-technology-locale-completion',
          completedAt: TIMESTAMP,
          runID: manifest.runID,
          proof,
          technology,
          platform,
          locale,
          release: fixture.release,
          contractSHA256: fixture.contractDigest,
          candidateReceiptSHA256: manifest.candidateReceiptSHA256,
          app: fixture.app,
          cellNonce: cell.cellNonce,
          processNonce: session.processNonce,
          sessionSHA256: assistive.sha256File(sessionFile),
          lastObservationSHA256: lastDigest,
          appExited: true,
        };
        assistive.atomicWriteJson(assistive.completionPath(cellPath, locale), completion);
      }
    }
  }
  return [evidence, candidate];
}

test('contract freezes tahoe cells, English journey, and real XCUITest selectors', () => {
  const {contract} = makeFixture();
  assert.deepEqual(
    contract.platforms.map((row) => [row.id, row.minimumMajor, row.maximumMajor]),
    assistive.EXPECTED_PLATFORMS,
  );
  assert.deepEqual(assistive.EXPECTED_PLATFORMS, [['tahoe', 26, null]]);
  assert.deepEqual(
    contract.technologies.map((row) => row.id),
    ['voiceover', 'voice-control'],
  );
  assert.deepEqual(
    contract.locales.map((row) => row.id),
    ['en'],
  );
  assert.deepEqual(assistive.EXPECTED_LOCALES, [['en', 'en_US']]);
  assert.deepEqual(
    contract.checkpoints.map((row) => [row.id, row.automationSelectors]),
    assistive.EXPECTED_CHECKPOINTS,
  );
  const proofs = new Set();
  for (const technology of ['voiceover', 'voice-control']) {
    for (const platform of ['tahoe']) {
      proofs.add(assistive.proofFor(contract, technology, platform));
    }
  }
  assert.deepEqual(
    proofs,
    new Set(reliability.QUALIFICATION_RECEIPTS['assistive-technology'].proofs),
  );
  const uiTestsDir = join(ROOT, 'Tests', 'PortavozUITests');
  const swiftFiles = readdirSync(uiTestsDir)
    .filter((name) => name.endsWith('.swift'))
    .map((name) => readFileSync(join(uiTestsDir, name), 'utf8'));
  for (const [, selectors] of assistive.EXPECTED_CHECKPOINTS) {
    for (const selector of selectors) {
      const [, className, method] = selector.split('/');
      const matches = swiftFiles.filter(
        (text) => text.includes(`final class ${className}`) && text.includes(`func ${method}(`),
      );
      assert.equal(matches.length, 1, selector);
    }
  }
});

test('contract rejects duplicate or weakened matrix rows', () => {
  const {contractDocument} = makeFixture();

  const duplicatePlatform = structuredClone(contractDocument);
  duplicatePlatform.platforms.push(structuredClone(duplicatePlatform.platforms[0]));
  assert.throws(
    () => assistive.validateContract(duplicatePlatform),
    /platform matrix/,
  );

  const legacyPlatform = structuredClone(contractDocument);
  legacyPlatform.platforms.unshift({id: 'sequoia', minimumMajor: 15, maximumMajor: 15});
  assert.throws(
    () => assistive.validateContract(legacyPlatform),
    /platform matrix/,
  );

  const loweredFloor = structuredClone(contractDocument);
  loweredFloor.platforms[0].minimumMajor = 15;
  assert.throws(
    () => assistive.validateContract(loweredFloor),
    /platform matrix/,
  );

  const duplicateTechnology = structuredClone(contractDocument);
  duplicateTechnology.technologies[1].id = 'voiceover';
  duplicateTechnology.technologies[1].activationAuthority = 'nsworkspace-and-human';
  assert.throws(
    () => assistive.validateContract(duplicateTechnology),
    /technology matrix/,
  );

  const reducedJourney = structuredClone(contractDocument);
  reducedJourney.checkpoints = reducedJourney.checkpoints.slice(0, 1);
  assert.throws(
    () => assistive.validateContract(reducedJourney),
    /fixed assistive journey/,
  );
});

test('contract rejects any Spanish locale step', () => {
  const {contractDocument} = makeFixture();
  const spanish = {id: 'es', appleLocale: 'es_ES'};
  for (const [locales, pattern] of [
    [[{id: 'en', appleLocale: 'en_US'}, spanish], /must be English only/],
    [[spanish, {id: 'en', appleLocale: 'en_US'}], /must be English only/],
    [[spanish], /must be exactly EN/],
    [[{id: 'en', appleLocale: 'es_ES'}], /must be exactly EN/],
  ]) {
    const document = structuredClone(contractDocument);
    document.locales = locales;
    assert.throws(() => assistive.validateContract(document), pattern);
  }
});

test('contract rejects duplicate selector and noncontiguous sequence', () => {
  const {contractDocument} = makeFixture();

  const duplicate = structuredClone(contractDocument);
  duplicate.checkpoints[1].automationSelectors[0] =
    duplicate.checkpoints[0].automationSelectors[0];
  assert.throws(
    () => assistive.validateContract(duplicate),
    /repeats automation selector/,
  );

  const noncontiguous = structuredClone(contractDocument);
  noncontiguous.checkpoints[1].sequence = 9;
  assert.throws(
    () => assistive.validateContract(noncontiguous),
    /contiguous and ordered/,
  );
});

test('candidate receipt requires owner-only complete candidate gate', () => {
  const {release} = makeFixture();
  withTempDir((root) => {
    const receipt = writeCandidateReceipt(join(root, 'candidate.json'), release);
    const [document, parsedRelease] = assistive.validateCandidateReceipt(receipt);
    assert.deepEqual(parsedRelease, release);
    assert.equal(document.scope, 'candidate-automation');

    chmodSync(receipt, 0o644);
    assert.throws(
      () => assistive.validateCandidateReceipt(receipt),
      /mode 0600/,
    );
  });
});

test('atomic write is owner-only and never clobbers', () => {
  withTempDir((root) => {
    const output = join(root, 'receipt.json');
    assistive.atomicWriteJson(output, {state: 'pass'});
    assert.equal(statSync(output).mode & 0o7777, 0o600);
    assert.throws(
      () => assistive.atomicWriteJson(output, {state: 'fail'}),
      /already exists/,
    );
    assert.deepEqual(JSON.parse(readFileSync(output, 'utf8')), {state: 'pass'});
  });
});

test('initialize binds exact candidate bytes and rejects root symlink', () => {
  const {release, app} = makeFixture();
  withTempDir((root) => {
    const candidate = writeCandidateReceipt(join(root, 'candidate.json'), release);
    const evidence = join(root, 'evidence');
    const appPath = join(root, 'Portavoz Dev.app');
    const appInfo = {
      path: appPath,
      executable: join(appPath, 'Contents', 'MacOS', 'Portavoz'),
      release,
      identity: app,
    };
    const checkoutCalls = [];
    assistive.initialize(
      {
        evidenceRoot: evidence,
        candidateReceipt: candidate,
        app: appPath,
        version: VERSION,
        build: BUILD,
        commit: COMMIT,
      },
      {
        requireExactCheckoutImpl: (commit) => checkoutCalls.push(commit),
        inspectCandidateAppImpl: () => appInfo,
        stdout: captureStream(),
      },
    );
    const manifest = JSON.parse(readFileSync(join(evidence, 'run.json'), 'utf8'));
    assert.deepEqual(manifest.release, release);
    assert.equal(manifest.candidateReceiptSHA256, assistive.sha256File(candidate));
    assert.deepEqual(manifest.app, app);
    assert.equal(existsSync(join(evidence, 'cells')), false);
    assert.deepEqual(checkoutCalls, [COMMIT]);

    const linked = join(root, 'linked-evidence');
    const target = join(root, 'empty-target');
    mkdirSync(target, {mode: 0o700});
    symlinkSync(target, linked);
    assert.throws(
      () =>
        assistive.initialize(
          {
            evidenceRoot: linked,
            candidateReceipt: candidate,
            app: appPath,
            version: VERSION,
            build: BUILD,
            commit: COMMIT,
          },
          {
            requireExactCheckoutImpl: () => {},
            inspectCandidateAppImpl: () => appInfo,
            stdout: captureStream(),
          },
        ),
      /must be a directory/,
    );
  });
});

test('authority pair publication is atomic and non-overwriting', () => {
  withTempDir((root) => {
    const output = join(root, 'authority');
    const authority = {kind: 'assistive-technology-authority'};
    const receipt = {kind: 'qualification'};

    assert.throws(
      () =>
        assistive.publishAuthority(output, authority, receipt, {
          atomicWriteJsonImpl: (targetPath, doc) => {
            if (basename(targetPath) === 'qualification.json') {
              const error = new Error('simulated publication failure');
              error.code = 'EIO';
              throw error;
            }
            assistive.atomicWriteJson(targetPath, doc);
          },
        }),
      /simulated publication failure/,
    );
    assert.equal(existsSync(output), false);
    assert.deepEqual(
      readdirSync(root).filter((name) => name.startsWith('.authority.')),
      [],
    );

    assistive.publishAuthority(output, authority, receipt);
    assert.throws(
      () => assistive.publishAuthority(output, authority, receipt),
      /must be absent/,
    );
    assert.deepEqual(JSON.parse(readFileSync(join(output, 'authority.json'), 'utf8')), authority);
    assert.deepEqual(JSON.parse(readFileSync(join(output, 'qualification.json'), 'utf8')), receipt);
  });
});

test('candidate app requires Dev identity, Developer ID, and exact seals', () => {
  const {release} = makeFixture();
  withTempDir((root) => {
    const app = makeCandidateApp(root);
    const runner = (command, options) => {
      assert.ok(Object.prototype.hasOwnProperty.call(options, 'timeout'));
      if (command.includes('-dvvv')) {
        return {
          status: 0,
          signal: null,
          stdout: '',
          stderr:
            'Authority=Developer ID Application: Example (TEAM123456)\n'
            + 'TeamIdentifier=TEAM123456\n',
        };
      }
      return {status: 0, signal: null, stdout: '', stderr: ''};
    };

    const first = assistive.inspectCandidateApp(app, 'a'.repeat(64), {runner});
    const second = assistive.inspectCandidateApp(app, 'b'.repeat(64), {runner});
    assert.deepEqual(first.release, release);
    assert.notEqual(
      first.identity.signingTeamScopeSHA256,
      second.identity.signingTeamScopeSHA256,
    );
    for (const key of ['executableSHA256', 'infoPlistSHA256', 'codeResourcesSHA256']) {
      assert.match(first.identity[key], /^[0-9a-f]{64}$/);
    }

    const adhocRunner = (command) => ({
      status: 0,
      signal: null,
      stdout: '',
      stderr: command.includes('-dvvv') ? 'TeamIdentifier=TEAM123456\n' : '',
    });
    assert.throws(
      () => assistive.inspectCandidateApp(app, 'a'.repeat(64), {runner: adhocRunner}),
      /real Developer ID/,
    );
  });
});

test('candidate app refuses stable app and caller symlink', () => {
  assert.throws(
    () => assistive.inspectCandidateApp('/Applications/Portavoz.app', 'a'.repeat(64)),
    /never inspect/,
  );

  withTempDir((root) => {
    const app = makeCandidateApp(root);
    const link = join(root, 'Linked.app');
    symlinkSync(app, link);
    assert.throws(
      () => assistive.inspectCandidateApp(link, 'a'.repeat(64)),
      /absolute real path/,
    );
  });
});

test('VoiceOver requires system and human while Voice Control is human-only', () => {
  assert.deepEqual(
    assistive.requireTechnologyActive('voiceover', 'voiceover', {
      voiceoverProbe: () => true,
    }),
    {authority: 'nsworkspace-and-human', systemObserved: true},
  );
  assert.throws(
    () =>
      assistive.requireTechnologyActive('voiceover', 'voiceover', {
        voiceoverProbe: () => false,
      }),
    /not running/,
  );
  assert.deepEqual(
    assistive.requireTechnologyActive('voice-control', 'voice-control', {
      voiceoverProbe: () => false,
    }),
    {authority: 'human-observed', systemObserved: null},
  );
  assert.throws(
    () => assistive.requireTechnologyActive('voice-control', 'voiceover'),
    /confirm-technology-active/,
  );
});

test('system observation is arm64, exact build, and run-scoped', () => {
  const runner = (command, options) => {
    assert.equal(options.timeout, 15);
    const tail = command[command.length - 1];
    let stdout;
    if (tail === '-productVersion') {
      stdout = '26.0.1\n';
    } else if (tail === '-buildVersion') {
      stdout = '25A123\n';
    } else if (tail === '-m') {
      stdout = 'arm64\n';
    } else {
      stdout = '    "IOPlatformUUID" = "11111111-1111-4111-8111-111111111111"\n';
    }
    return {status: 0, signal: null, stdout, stderr: ''};
  };

  const first = assistive.currentSystemObservation('a'.repeat(64), {runner});
  const second = assistive.currentSystemObservation('b'.repeat(64), {runner});
  assert.equal(first.os.major, 26);
  assert.equal(first.os.build, '25A123');
  assert.notEqual(first.hostScopeSHA256, second.hostScopeSHA256);
});

test('launch environment removes inherited test and Portavoz state', () => {
  const {contract} = makeFixture();
  withTempDir((directory) => {
    const environment = assistive.launchEnvironment(directory, {
      env: {
        PORTAVOZ_PRIVATE: 'forbidden',
        TEST_RUNNER_PRIVATE: 'forbidden',
        XCTestConfigurationFilePath: 'forbidden',
        SAFE_PARENT: 'preserved',
      },
    });
    assert.equal(environment.SAFE_PARENT, 'preserved');
    assert.equal(Object.prototype.hasOwnProperty.call(environment, 'PORTAVOZ_PRIVATE'), false);
    assert.equal(Object.prototype.hasOwnProperty.call(environment, 'TEST_RUNNER_PRIVATE'), false);
    assert.equal(
      Object.prototype.hasOwnProperty.call(environment, 'XCTestConfigurationFilePath'),
      false,
    );
    assert.deepEqual(
      new Set(contract.launch.environmentKeys),
      new Set(
        Object.keys(environment).filter((key) => key.startsWith('PORTAVOZ_') || key === 'TMPDIR'),
      ),
    );
  });
});

test('startLocale launches one exact disposable public seed', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const root = join(directory, 'evidence');
    mkdirSync(root, {mode: 0o700});
    const executable = join(directory, 'Portavoz Dev');
    const appInfo = {
      path: join(directory, 'Portavoz Dev.app'),
      executable,
      release: fixture.release,
      identity: fixture.app,
    };
    let capturedCommand = null;
    let capturedEnvironment = null;
    const spawnProcess = (command, {env}) => {
      capturedCommand = command;
      capturedEnvironment = env;
      writeFileSync(env.PORTAVOZ_UI_TEST_SEED_READY_PATH, '');
      return {
        pid: 4312,
        exitCode: null,
        signalCode: null,
        unref() {},
      };
    };

    await assistive.startLocale(
      {
        evidenceRoot: root,
        app: appInfo.path,
        technology: 'voice-control',
        locale: 'en',
        confirmTechnologyActive: 'voice-control',
      },
      startBoundaries(fixture, appInfo, {
        spawnProcess,
        env: {PORTAVOZ_PRIVATE: 'forbidden', SAFE_PARENT: 'preserved'},
      }),
    );

    const cell = assistive.cellRoot(root, 'voice-control-tahoe');
    const session = JSON.parse(readFileSync(assistive.sessionPath(cell, 'en'), 'utf8'));
    assert.equal(session.locale, 'en');
    assert.equal(session.activation.authority, 'human-observed');
    assert.equal(capturedCommand[0], executable);
    assert.deepEqual(capturedCommand.slice(1), assistive.launchArguments(fixture.contract, 'en'));
    assert.equal(
      Object.prototype.hasOwnProperty.call(capturedEnvironment, 'PORTAVOZ_PRIVATE'),
      false,
    );
    assert.equal(capturedEnvironment.SAFE_PARENT, 'preserved');
    assert.equal(statSync(assistive.runtimePath(cell, 'en')).isDirectory(), true);
    assert.equal(existsSync(join(root, '.start-locale.lock')), false);
  });
});

test('startLocale serializes globally before launching', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const root = join(directory, 'evidence');
    mkdirSync(root, {mode: 0o700});
    const appInfo = {
      path: join(directory, 'Portavoz Dev.app'),
      executable: join(directory, 'Portavoz Dev'),
      release: fixture.release,
      identity: fixture.app,
    };
    const lock = join(root, '.start-locale.lock');
    writeFileSync(lock, '');
    chmodSync(lock, 0o600);

    await assert.rejects(
      () =>
        assistive.startLocale(
          {
            evidenceRoot: root,
            app: appInfo.path,
            technology: 'voice-control',
            locale: 'en',
            confirmTechnologyActive: 'voice-control',
          },
          startBoundaries(fixture, appInfo),
        ),
      /start-locale is already in progress/,
    );
  });
});

test('startLocale rejects a Spanish session', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const root = join(directory, 'evidence');
    mkdirSync(root, {mode: 0o700});
    const appInfo = {
      path: join(directory, 'Portavoz Dev.app'),
      executable: join(directory, 'Portavoz Dev'),
      release: fixture.release,
      identity: fixture.app,
    };
    let launched = false;
    await assert.rejects(
      () =>
        assistive.startLocale(
          {
            evidenceRoot: root,
            app: appInfo.path,
            technology: 'voice-control',
            locale: 'es',
            confirmTechnologyActive: 'voice-control',
          },
          startBoundaries(fixture, appInfo, {
            spawnProcess: () => {
              launched = true;
              throw new Error('must not launch');
            },
          }),
        ),
      /locale is not in the contract/,
    );
    assert.equal(launched, false);
    assert.equal(
      existsSync(assistive.sessionPath(assistive.cellRoot(root, 'voice-control-tahoe'), 'es')),
      false,
    );
  });
});

test('failed launch preserves runtime when graceful cleanup times out', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const root = join(directory, 'evidence');
    mkdirSync(root, {mode: 0o700});
    const appInfo = {
      path: join(directory, 'Portavoz Dev.app'),
      executable: join(directory, 'Portavoz Dev'),
      release: fixture.release,
      identity: fixture.app,
    };
    const killCalls = [];
    const spawnProcess = (_command, {env}) => {
      writeFileSync(env.PORTAVOZ_UI_TEST_SEED_READY_PATH, '');
      return {
        pid: 4312,
        poll() {
          return null;
        },
        wait() {
          throw new assistive.CommandError('timed out', {timedOut: true});
        },
      };
    };

    await assert.rejects(
      () =>
        assistive.startLocale(
          {
            evidenceRoot: root,
            app: appInfo.path,
            technology: 'voice-control',
            locale: 'en',
            confirmTechnologyActive: 'voice-control',
          },
          startBoundaries(fixture, appInfo, {
            spawnProcess,
            processIdentityImpl: () => {
              throw new assistive.AssistiveQualificationError('simulated identity failure');
            },
            killProcess: (pid, sig) => killCalls.push([pid, sig]),
          }),
        ),
      /graceful cleanup/,
    );

    assert.deepEqual(killCalls, [[4312, 'SIGTERM']]);
    const cell = assistive.cellRoot(root, 'voice-control-tahoe');
    assert.equal(
      statSync(assistive.runtimePath(cell, 'en')).isDirectory(),
      true,
      'scratch state must remain for diagnosis while the process may be alive',
    );
    assert.equal(existsSync(assistive.sessionPath(cell, 'en')), false);
  });
});

test('observations are ordered, content-free, and digest-chained', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const context = materializeActiveLocale(fixture, directory, 'voice-control', 'en');
    const first = fixture.contract.checkpoints[0].id;
    const second = fixture.contract.checkpoints[1].id;
    const deps = activeBoundaries(fixture, context);

    await assistive.observeCheckpoint(observeArgs(context, first, 'pass'), deps);
    await assert.rejects(
      () =>
        assistive.observeCheckpoint(
          observeArgs(context, fixture.contract.checkpoints[2].id, 'pass'),
          deps,
        ),
      /next checkpoint/,
    );
    await assistive.observeCheckpoint(observeArgs(context, second, 'pass'), deps);

    const firstPath = assistive.receiptPath(context.cellPath, 'en', 1, first);
    const secondDocument = JSON.parse(
      readFileSync(assistive.receiptPath(context.cellPath, 'en', 2, second), 'utf8'),
    );
    assert.equal(secondDocument.predecessorSHA256, assistive.sha256File(firstPath));
    assistive.validateNoContentKeys(secondDocument, 'observation');
  });
});

test('failed observation is immutable and closes only owned process', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const context = materializeActiveLocale(fixture, directory, 'voice-control', 'en');
    const checkpoint = fixture.contract.checkpoints[0].id;
    const terminateCalls = [];
    const deps = activeBoundaries(fixture, context, {
      terminateOwnedProcessImpl: (...args) => {
        terminateCalls.push(args);
      },
    });

    await assistive.observeCheckpoint(observeArgs(context, checkpoint, 'fail'), deps);
    assert.deepEqual(terminateCalls, [
      [
        context.session.processID,
        context.appInfo.executable,
        context.session.processStarted,
        fixture.contract.limits.processExitTimeoutSeconds,
      ],
    ]);
    assert.equal(existsSync(assistive.runtimePath(context.cellPath, 'en')), false);

    await assert.rejects(
      () =>
        assistive.observeCheckpoint(
          observeArgs(context, fixture.contract.checkpoints[1].id, 'pass'),
          deps,
        ),
      /immutable/,
    );
  });
});

test('finish requires every pass and writes digest-bound completion', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const context = materializeActiveLocale(fixture, directory, 'voiceover', 'en');
    writeAllObservations(fixture, context);
    const terminateCalls = [];
    await assistive.finishLocale(
      {
        evidenceRoot: context.root,
        app: context.appInfo.path,
        technology: 'voiceover',
        locale: 'en',
        confirmTechnologyActive: 'voiceover',
      },
      activeBoundaries(fixture, context, {
        terminateOwnedProcessImpl: (...args) => terminateCalls.push(args),
      }),
    );

    const completionFile = assistive.completionPath(context.cellPath, 'en');
    const completion = JSON.parse(readFileSync(completionFile, 'utf8'));
    assert.equal(completion.appExited, true);
    assert.equal(
      completion.sessionSHA256,
      assistive.sha256File(assistive.sessionPath(context.cellPath, 'en')),
    );
    assert.equal(terminateCalls.length, 1);
    assert.equal(existsSync(assistive.runtimePath(context.cellPath, 'en')), false);
  });
});

test('publication rejects symlink or non-owner parent without chmod', () => {
  withTempDir((root) => {
    const weakParent = join(root, 'weak');
    mkdirSync(weakParent, {mode: 0o755});
    chmodSync(weakParent, 0o755);
    assert.throws(
      () => assistive.publishAuthority(join(weakParent, 'authority'), {a: 1}, {b: 2}),
      /mode 0700/,
    );
    assert.equal(statSync(weakParent).mode & 0o7777, 0o755);

    const target = join(root, 'target');
    const link = join(root, 'linked-output');
    symlinkSync(target, link);
    assert.throws(
      () => assistive.publishAuthority(link, {a: 1}, {b: 2}),
      /must not be a symlink/,
    );
  });
});

test('finalize requires complete Tahoe matrix and publishes pair', () => {
  const fixture = makeFixture();
  withTempDir((root) => {
    const [evidence, candidate] = materializeCompleteRun(fixture, root);
    const output = join(root, 'assistive-authority');
    assistive.finalize(
      {
        evidenceRoot: evidence,
        candidateReceipt: candidate,
        output,
      },
      {
        requireExactCheckoutImpl: () => {},
        stdout: captureStream(),
      },
    );

    const authority = JSON.parse(readFileSync(join(output, 'authority.json'), 'utf8'));
    const receipt = JSON.parse(readFileSync(join(output, 'qualification.json'), 'utf8'));
    assert.equal(authority.kind, 'assistive-technology-authority');
    assert.deepEqual(
      authority.cells.map((cell) => cell.proof),
      reliability.QUALIFICATION_RECEIPTS['assistive-technology'].proofs,
    );
    assert.equal(receipt.authoritySHA256, reliability.canonicalDocumentSha256(authority));
    const [validated, release, scope, proofs] = reliability.validateQualificationReceipt(
      receipt,
      'assistive qualification',
    );
    assert.deepEqual(validated, receipt);
    assert.deepEqual(release, fixture.release);
    assert.equal(scope, 'assistive-technology');
    assert.equal(Object.values(proofs).every((state) => state === 'pass'), true);
    assert.equal(statSync(output).mode & 0o7777, 0o700);
    assert.equal(statSync(join(output, 'authority.json')).mode & 0o7777, 0o600);
  });
});

test('macOS 15 host cannot start or satisfy an assistive cell', async () => {
  const fixture = makeFixture();
  assert.throws(
    () => assistive.platformForMajor(fixture.contract, 15),
    /Tahoe or newer/,
  );

  await withTempDir(async (directory) => {
    const root = join(directory, 'evidence');
    mkdirSync(root, {mode: 0o700});
    const appInfo = {
      path: join(directory, 'Portavoz Dev.app'),
      executable: join(directory, 'Portavoz Dev'),
      release: fixture.release,
      identity: fixture.app,
    };
    let launched = false;
    await assert.rejects(
      () =>
        assistive.startLocale(
          {
            evidenceRoot: root,
            app: appInfo.path,
            technology: 'voice-control',
            locale: 'en',
            confirmTechnologyActive: 'voice-control',
          },
          startBoundaries(fixture, appInfo, {
            currentSystemObservationImpl: () => systemObservation(15),
            spawnProcess: () => {
              launched = true;
              throw new Error('must not launch');
            },
          }),
        ),
      /Tahoe or newer/,
    );
    assert.equal(launched, false);
  });

  withTempDir((root) => {
    const [evidence, candidate] = materializeCompleteRun(fixture, root);
    const cellPath = join(assistive.cellRoot(evidence, 'voiceover-tahoe'), 'cell.json');
    const cell = JSON.parse(readFileSync(cellPath, 'utf8'));
    cell.os = systemObservation(15).os;
    rewriteOwnerJson(cellPath, cell);
    assert.throws(
      () =>
        assistive.finalize(
          {
            evidenceRoot: evidence,
            candidateReceipt: candidate,
            output: join(root, 'authority'),
          },
          {requireExactCheckoutImpl: () => {}, stdout: captureStream()},
        ),
      /Tahoe or newer/,
    );
  });
});

test('finalize rejects a stray Spanish session', () => {
  const fixture = makeFixture();
  withTempDir((root) => {
    const [evidence, candidate] = materializeCompleteRun(fixture, root);
    const cell = assistive.cellRoot(evidence, 'voiceover-tahoe');
    const english = assistive.sessionPath(cell, 'en');
    const spanish = assistive.sessionPath(cell, 'es');
    writeFileSync(spanish, readFileSync(english));
    chmodSync(spanish, 0o600);
    assert.throws(
      () =>
        assistive.finalize(
          {
            evidenceRoot: evidence,
            candidateReceipt: candidate,
            output: join(root, 'authority-spanish'),
          },
          {requireExactCheckoutImpl: () => {}, stdout: captureStream()},
        ),
      /unexpected evidence/,
    );
    assert.equal(existsSync(join(root, 'authority-spanish')), false);
  });
});

test('finalize rejects extra evidence and duplicate process nonce', () => {
  const fixture = makeFixture();
  withTempDir((root) => {
    const [evidence, candidate] = materializeCompleteRun(fixture, root);
    const extra = join(assistive.cellRoot(evidence, 'voiceover-tahoe'), 'extra');
    writeFileSync(extra, 'unexpected');
    chmodSync(extra, 0o600);
    assert.throws(
      () =>
        assistive.finalize(
          {
            evidenceRoot: evidence,
            candidateReceipt: candidate,
            output: join(root, 'authority-extra'),
          },
          {requireExactCheckoutImpl: () => {}, stdout: captureStream()},
        ),
      /unexpected evidence/,
    );
  });

  withTempDir((root) => {
    const [evidence, candidate] = materializeCompleteRun(fixture, root);
    const first = assistive.sessionPath(assistive.cellRoot(evidence, 'voiceover-tahoe'), 'en');
    const second = assistive.sessionPath(assistive.cellRoot(evidence, 'voice-control-tahoe'), 'en');
    const firstDocument = JSON.parse(readFileSync(first, 'utf8'));
    const secondDocument = JSON.parse(readFileSync(second, 'utf8'));
    secondDocument.processNonce = firstDocument.processNonce;
    rewriteOwnerJson(second, secondDocument);
    const secondCell = dirname(dirname(second));
    let predecessor = null;
    for (const checkpoint of fixture.contract.checkpoints) {
      const observationPath = assistive.receiptPath(
        secondCell,
        'en',
        checkpoint.sequence,
        checkpoint.id,
      );
      const observation = JSON.parse(readFileSync(observationPath, 'utf8'));
      observation.processNonce = firstDocument.processNonce;
      observation.predecessorSHA256 = predecessor;
      rewriteOwnerJson(observationPath, observation);
      predecessor = assistive.sha256File(observationPath);
    }
    const completion = assistive.completionPath(secondCell, 'en');
    const completionDocument = JSON.parse(readFileSync(completion, 'utf8'));
    completionDocument.processNonce = firstDocument.processNonce;
    completionDocument.sessionSHA256 = assistive.sha256File(second);
    completionDocument.lastObservationSHA256 = predecessor;
    rewriteOwnerJson(completion, completionDocument);

    assert.throws(
      () =>
        assistive.finalize(
          {
            evidenceRoot: evidence,
            candidateReceipt: candidate,
            output: join(root, 'authority-duplicate'),
          },
          {requireExactCheckoutImpl: () => {}, stdout: captureStream()},
        ),
      /unique app process/,
    );
  });
});

test('status never reports PASS for a tampered completion', () => {
  const fixture = makeFixture();
  withTempDir((root) => {
    const [evidence] = materializeCompleteRun(fixture, root);
    const completion = assistive.completionPath(
      assistive.cellRoot(evidence, 'voiceover-tahoe'),
      'en',
    );
    const completionDocument = JSON.parse(readFileSync(completion, 'utf8'));
    completionDocument.sessionSHA256 = '9'.repeat(64);
    rewriteOwnerJson(completion, completionDocument);

    const output = captureStream();
    assistive.status({evidenceRoot: evidence}, {stdout: output});
    assert.ok(output.value().includes('INVALID voiceover-tahoe'));
    assert.equal(output.value().includes('PASS    voiceover-tahoe/en'), false);
  });
});

test('process inspection and graceful termination enforce exact executable identity', async () => {
  await withTempDir(async (root) => {
    const executable = join(root, 'Portavoz Dev.app', 'Contents', 'MacOS', 'Portavoz');
    mkdirSync(dirname(executable), {recursive: true});
    writeFileSync(executable, 'bin');

    const matches = assistive.runningCandidatePids(executable, {
      runner: () => ({
        status: 0,
        signal: null,
        stdout: `p202\nftxt\nn${executable}\n`,
        stderr: '',
      }),
      procPidpathImpl: () => executable,
    });
    assert.deepEqual(matches, [202]);

    const started = assistive.processIdentity(202, executable, {
      procPidpathImpl: () => executable,
      runner: () => ({status: 0, signal: null, stdout: 'Wed Aug 26 12:00:00 2026\n', stderr: ''}),
    });
    assert.equal(started, 'Wed Aug 26 12:00:00 2026');

    let checks = 0;
    const signals = [];
    await assistive.terminateOwnedProcess(202, executable, started, 5, {
      processIdentityImpl: () => started,
      procPidpathImpl: () => {
        checks += 1;
        return checks >= 2 ? null : executable;
      },
      killProcess: (pid, sig) => signals.push([pid, sig]),
      sleep: async () => {},
    });
    assert.deepEqual(signals, [[202, 'SIGTERM']]);
    assert.equal(checks, 2);
  });
});

test('CLI main handles status and fails closed with exit 1 on errors', async () => {
  const fixture = makeFixture();
  await withTempDir(async (root) => {
    const [evidence] = materializeCompleteRun(fixture, root);
    const stdout = captureStream();
    const stderr = captureStream();
    const exitCode = await assistive.main(['status', '--evidence-root', evidence], {
      stdout,
      stderr,
    });
    assert.equal(exitCode, 0);
    assert.equal(stderr.value(), '');
    assert.ok(stdout.value().includes('PASS    voiceover-tahoe/en'));
    assert.ok(stdout.value().includes('PASS    voice-control-tahoe/en'));

    const errOut = captureStream();
    const badCode = await assistive.main(['status', '--evidence-root', join(root, 'missing')], {
      stdout: captureStream(),
      stderr: errOut,
    });
    assert.equal(badCode, 1);
    assert.match(errOut.value(), /^assistive qualification failed:/);
  });
});

const DARWIN = process.platform === 'darwin';

function lsofResult(stdout, status = 0, stderr = '') {
  return {status, signal: null, stdout, stderr};
}

function spawnSleeper(argv0) {
  const child = spawn('/bin/sleep', ['30'], {argv0, stdio: 'ignore'});
  return child;
}

async function waitForExec(pid, expected) {
  for (let attempt = 0; attempt < 50; attempt += 1) {
    if (assistive.procPidpath(pid) === expected) {
      return;
    }
    await new Promise((done) => setTimeout(done, 20));
  }
  throw new Error(`process ${pid} never mapped ${expected}`);
}

test('executable lookup reads the first kernel txt mapping and fails closed', () => {
  const calls = [];
  const runner = (command) => {
    calls.push(command);
    return lsofResult('p202\nftxt\nn/bin/sleep\nftxt\nn/usr/lib/dyld\n');
  };
  assert.equal(assistive.procPidpath(202, {runner, platform: 'darwin'}), '/bin/sleep');
  assert.deepEqual(calls[0], ['/usr/sbin/lsof', '-w', '-a', '-p', '202', '-d', 'txt', '-Fn']);
  assert.equal(
    assistive.procPidpath(202, {runner: () => lsofResult('', 1), platform: 'darwin'}),
    null,
  );
  assert.throws(
    () => assistive.procPidpath(202, {runner: () => lsofResult('p202\n'), platform: 'darwin'}),
    /executable lookup failed/,
  );
  assert.throws(
    () => assistive.procPidpath(202, {runner: () => lsofResult('', 1, 'lsof: boom'), platform: 'darwin'}),
    /executable lookup failed/,
  );
  assert.equal(assistive.procPidpath(undefined, {runner, platform: 'darwin'}), null);
});

test('running candidate lookup is kernel-backed and fails closed', async () => {
  await withTempDir(async (root) => {
    const executable = join(root, 'Portavoz Dev');
    writeFileSync(executable, 'bin');
    const calls = [];
    const matches = assistive.runningCandidatePids(executable, {
      runner: (command) => {
        calls.push(command);
        return lsofResult(`p101\nftxt\nn${executable}\np202\nftxt\nn${executable}\n`);
      },
      procPidpathImpl: (pid) => (pid === 202 ? executable : '/usr/bin/other'),
    });
    assert.deepEqual(matches, [202]);
    assert.deepEqual(calls[0], ['/usr/sbin/lsof', '-w', '-a', '-d', 'txt', '-Fpn', '--', executable]);
    assert.deepEqual(
      assistive.runningCandidatePids(executable, {
        runner: () => lsofResult('', 1),
        procPidpathImpl: () => executable,
      }),
      [],
    );
    assert.throws(
      () =>
        assistive.runningCandidatePids(executable, {
          runner: () => lsofResult('', 1, 'lsof: status error'),
          procPidpathImpl: () => executable,
        }),
      /candidate process lookup failed/,
    );
  });
});

test('spoofed argv0 is never the candidate and relative argv0 is still found', {skip: !DARWIN}, async () => {
  await withTempDir(async (root) => {
    const executable = join(root, 'Portavoz Dev.app', 'Contents', 'MacOS', 'Portavoz Dev');
    mkdirSync(dirname(executable), {recursive: true});
    writeFileSync(executable, 'bin');
    const spoofed = spawnSleeper(executable);
    const relative = spawnSleeper('sleep-relative');
    try {
      await waitForExec(spoofed.pid, '/bin/sleep');
      await waitForExec(relative.pid, '/bin/sleep');
      assert.throws(
        () => assistive.processIdentity(spoofed.pid, executable),
        /another executable/,
      );
      assert.deepEqual(assistive.runningCandidatePids(executable), []);
      assert.ok(assistive.runningCandidatePids('/bin/sleep').includes(relative.pid));
      const started = assistive.processIdentity(spoofed.pid, '/bin/sleep');
      await assert.rejects(
        () => assistive.terminateOwnedProcess(spoofed.pid, executable, started, 1),
        /another executable/,
      );
      assert.equal(spoofed.exitCode, null);
      assert.equal(spoofed.signalCode, null);
    } finally {
      spoofed.kill('SIGKILL');
      relative.kill('SIGKILL');
    }
  });
});

test('termination refuses a different executable or a changed start time', async () => {
  const executable = '/Applications/Portavoz Dev.app/Contents/MacOS/Portavoz Dev';
  const signals = [];
  const killProcess = (pid, sig) => signals.push([pid, sig]);
  const identityWith = (path, started) => (pid, exe) =>
    assistive.processIdentity(pid, exe, {
      procPidpathImpl: () => path,
      runner: () => lsofResult(`${started}\n`),
    });
  await assert.rejects(
    () =>
      assistive.terminateOwnedProcess(4312, executable, 'Wed Aug 26 12:00:00 2026', 1, {
        processIdentityImpl: identityWith('/usr/bin/other', 'Wed Aug 26 12:00:00 2026'),
        killProcess,
      }),
    /another executable/,
  );
  await assert.rejects(
    () =>
      assistive.terminateOwnedProcess(4312, executable, 'Wed Aug 26 12:00:00 2026', 1, {
        processIdentityImpl: identityWith(executable, 'Thu Aug 27 09:00:00 2026'),
        killProcess,
      }),
    /identity changed/,
  );
  assert.deepEqual(signals, []);
});

test('interrupted startLocale kills the owned child and removes runtime and lock', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const root = join(directory, 'evidence');
    mkdirSync(root, {mode: 0o700});
    const appInfo = {
      path: join(directory, 'Portavoz Dev.app'),
      executable: join(directory, 'Portavoz Dev'),
      release: fixture.release,
      identity: fixture.app,
    };
    const killCalls = [];
    let running = true;
    const spawnProcess = () => ({
      pid: 4312,
      poll: () => (running ? null : 0),
      wait: () => 0,
    });
    const args = {
      evidenceRoot: root,
      app: appInfo.path,
      technology: 'voice-control',
      locale: 'en',
      confirmTechnologyActive: 'voice-control',
    };
    await assert.rejects(
      () =>
        assistive.startLocale(
          args,
          startBoundaries(fixture, appInfo, {
            spawnProcess,
            sleep: async () => {
              throw new assistive.AssistiveInterruptedError('SIGINT');
            },
            killProcess: (pid, sig) => {
              killCalls.push([pid, sig]);
              running = false;
            },
          }),
        ),
      assistive.AssistiveInterruptedError,
    );
    assert.deepEqual(killCalls, [[4312, 'SIGTERM']]);
    const cell = assistive.cellRoot(root, 'voice-control-tahoe');
    assert.equal(existsSync(assistive.runtimePath(cell, 'en')), false);
    assert.equal(existsSync(join(root, '.start-locale.lock')), false);
    const stderr = captureStream();
    assert.equal(
      await assistive.runGuarded(
        () => {
          throw new assistive.AssistiveInterruptedError('SIGTERM');
        },
        {stderr},
      ),
      143,
    );
    assert.match(stderr.value(), /interrupted by SIGTERM/);
  });
});

for (const [signal, code] of [['SIGINT', 130], ['SIGTERM', 143]]) {
  test(`CLI process releases its reservation on ${signal} and exits ${code}`, async () => {
    await withTempDir(async (directory) => {
      chmodSync(directory, 0o700);
      const moduleUrl = new URL('./assistive_technology_qualification.mjs', import.meta.url).href;
      const script = join(directory, 'child.mjs');
      writeFileSync(
        script,
        [
          `import {writeFileSync} from 'node:fs';`,
          `import * as a from ${JSON.stringify(moduleUrl)};`,
          `const dir = process.argv[2];`,
          `a.installInterruptHandlers();`,
          `process.exitCode = await a.runGuarded(() => a.exclusiveReservation(dir, 'start-locale', async () => {`,
          `  writeFileSync(dir + '/ready', '');`,
          `  await a.interruptibleSleep(30000);`,
          `}));`,
        ].join('\n'),
      );
      const child = spawn(process.execPath, [script, directory], {stdio: ['ignore', 'ignore', 'pipe']});
      let stderr = '';
      child.stderr.on('data', (chunk) => {
        stderr += chunk;
      });
      for (let attempt = 0; attempt < 250 && !existsSync(join(directory, 'ready')); attempt += 1) {
        await new Promise((done) => setTimeout(done, 20));
      }
      assert.equal(existsSync(join(directory, '.start-locale.lock')), true);
      child.kill(signal);
      const exitCode = await new Promise((done) => child.on('exit', (status) => done(status)));
      assert.equal(exitCode, code, stderr);
      assert.equal(existsSync(join(directory, '.start-locale.lock')), false);
      assert.match(stderr, new RegExp(`interrupted by ${signal}`));
    });
  });
}

test('startLocale treats a spawn failure as a launch failure and cleans up', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const root = join(directory, 'evidence');
    mkdirSync(root, {mode: 0o700});
    const appInfo = {
      path: join(directory, 'Portavoz Dev.app'),
      executable: join(directory, 'missing', 'Portavoz Dev'),
      release: fixture.release,
      identity: fixture.app,
    };
    const killCalls = [];
    const boundaries = startBoundaries(fixture, appInfo, {
      killProcess: (pid, sig) => killCalls.push([pid, sig]),
    });
    delete boundaries.spawnProcess;
    await assert.rejects(
      () =>
        assistive.startLocale(
          {
            evidenceRoot: root,
            app: appInfo.path,
            technology: 'voice-control',
            locale: 'en',
            confirmTechnologyActive: 'voice-control',
          },
          boundaries,
        ),
      /candidate app could not be launched/,
    );
    assert.deepEqual(killCalls, []);
    const cell = assistive.cellRoot(root, 'voice-control-tahoe');
    assert.equal(existsSync(assistive.runtimePath(cell, 'en')), false);
    assert.equal(existsSync(join(root, '.start-locale.lock')), false);
  });
});

test('loadJson rejects invalid UTF-8, float-shaped and unsafe integers', async () => {
  await withTempDir(async (root) => {
    const target = join(root, 'doc.json');
    const load = (bytes, options) => {
      rmSync(target, {force: true});
      writeFileSync(target, bytes);
      return assistive.loadJson(target, 'doc', options);
    };
    assert.throws(
      () => load(Buffer.from([0x7b, 0x22, 0x61, 0x22, 0x3a, 0x22, 0xff, 0xfe, 0x22, 0x7d])),
      /not valid JSON/,
    );
    assert.throws(() => load('{"schemaVersion":1.0}'), /not valid JSON/);
    assert.throws(() => load('{"schemaVersion":1e0}'), /not valid JSON/);
    assert.throws(() => load('{"schemaVersion":9007199254740993}'), /not valid JSON/);
    assert.deepEqual(load('{"schemaVersion":1}'), {schemaVersion: 1});
    assert.deepEqual(load('{"elapsedSeconds":1.5}', {integersOnly: false}), {elapsedSeconds: 1.5});
    assert.throws(() => assistive.exactInteger(2 ** 53, 'n'), /integer/);
    assert.throws(() => assistive.exactInteger(1.5, 'n'), /integer/);
    assert.equal(assistive.exactInteger(Number.MAX_SAFE_INTEGER, 'n'), Number.MAX_SAFE_INTEGER);
  });
});

test('canonicalJson rejects non-finite numbers and undefined', () => {
  for (const value of [NaN, Infinity, -Infinity, undefined]) {
    assert.throws(() => assistive.canonicalJson({value}), /not canonical JSON/);
    assert.throws(() => assistive.canonicalJson([value]), /not canonical JSON/);
  }
  assert.equal(assistive.canonicalJson({b: 1, a: [true, null]}).toString(), '{"a":[true,null],"b":1}');
});

test('observation chain rejects a tampered predecessor and reordered receipts', async () => {
  const fixture = makeFixture();
  await withTempDir(async (directory) => {
    const context = materializeActiveLocale(fixture, directory, 'voice-control', 'en');
    const [first, second] = fixture.contract.checkpoints;
    const deps = activeBoundaries(fixture, context);
    await assistive.observeCheckpoint(observeArgs(context, first.id, 'pass'), deps);
    await assistive.observeCheckpoint(observeArgs(context, second.id, 'pass'), deps);
    const firstPath = assistive.receiptPath(context.cellPath, 'en', first.sequence, first.id);
    const secondPath = assistive.receiptPath(context.cellPath, 'en', second.sequence, second.id);
    const collect = () =>
      assistive.collectObservations(context.cellPath, 'en', {
        manifest: fixture.manifest,
        cellDocument: context.cell,
        session: context.session,
        contract: fixture.contract,
        requireComplete: false,
      });
    assert.equal(collect()[0].length, 2);

    const firstBytes = readFileSync(firstPath);
    const secondBytes = readFileSync(secondPath);
    const tampered = JSON.parse(secondBytes);
    tampered.predecessorSHA256 = '9'.repeat(64);
    rmSync(secondPath);
    rewriteOwnerJson(secondPath, tampered);
    assert.throws(collect, /chain breaks/);

    rmSync(firstPath);
    rmSync(secondPath);
    writeFileSync(firstPath, secondBytes, {mode: 0o600});
    writeFileSync(secondPath, firstBytes, {mode: 0o600});
    assert.throws(collect, /differs|chain breaks/);
  });
});
