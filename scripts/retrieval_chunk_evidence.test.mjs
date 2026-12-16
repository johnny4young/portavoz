import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join} from 'node:path';
import * as evidence from './retrieval_chunk_evidence.mjs';

function makeDiagnostics(turnCount, boundaryCount, vectorizedTurnCount) {
  return {
    turnCount,
    vectorizedTurnCount,
    joinedBoundaryCount: 0,
    languageTransitionBoundaryCount: 0,
    unavailableLanguageBoundaryCount: 0,
    resourceBoundaryCount: 0,
    similarityBoundaryCount: boundaryCount,
  };
}

function makeResources(call) {
  return {
    wallMilliseconds: 1.0 + call,
    processCPUMilliseconds: 0.5 + call,
    baselinePhysicalFootprintBytes: 100,
    peakPhysicalFootprintBytes: 120 + call,
    incrementalPeakPhysicalFootprintBytes: 20 + call,
    endingPhysicalFootprintBytes: 110,
  };
}

function createFakeRunner({
  dirty = false,
  driftRole = null,
  hostDriftRole = null,
  semanticVectorCount = 240,
  dirtyStatusCall = null,
  fixtureDigest = null,
} = {}) {
  const calls = [];
  const roleCalls = new Map();
  const commit = 'a'.repeat(40);
  let statusCalls = 0;
  const result = (returncode, stdout = '', stderr = '') => ({returncode, stdout, stderr});

  const makeObservation = (command, role, call) => {
    const semantic = role === 'semantic-boundary';
    const unitMap = {
      segment: 480,
      'speaker-turn': 240,
      'conversation-window': 120,
      'semantic-boundary': 240,
    };
    let units = unitMap[role];
    if (role === driftRole && call > 1) units += 1;
    const diagnostics = semantic ? makeDiagnostics(240, 180, semanticVectorCount) : null;
    const resources = makeResources(call);
    const targetUnits = {
      segment: 8,
      'speaker-turn': 4,
      'conversation-window': 2,
      'semantic-boundary': 4,
    }[role];
    const corrections = evidence.SCENARIOS.map((scenario, index) => {
      const inputSegments = scenario === 'structural-split' ? 9 : scenario === 'structural-merge' ? 7 : 8;
      const correctionTurns = role === 'segment' ? inputSegments : 4;
      const correction = {
        scenario,
        inputSegmentCount: inputSegments,
        resultingUnitCount: targetUnits,
        sourceReferenceCount: inputSegments,
        turnCount: correctionTurns,
        retainedUnitCount: index < 2 ? targetUnits : Math.max(0, targetUnits - 1),
        candidateEmbeddingUpsertCount: index < 2 ? 0 : 1,
        removedUnitCount: 0,
        resources,
      };
      if (semantic) {
        correction.diagnostics = makeDiagnostics(4, 3, 4);
      }
      return correction;
    });
    const adapter = evidence.FIXED_ADAPTERS[role] ?? `semantic-v1.${'d'.repeat(64)}`;
    const construction = {
      resultingUnitCount: units,
      sourceReferenceCount: 480,
      turnCount: role === 'segment' ? 480 : 240,
      resources,
    };
    if (semantic) construction.diagnostics = diagnostics;
    return {
      schemaVersion: 2,
      kind: 'retrieval-chunk-resource-correction-observation',
      authority: 'research-resource-correction-only',
      contentPolicy: 'content-free',
      lifecycle: 'warm-candidate-construction-and-one-meeting-rebuild-only',
      assetDownloadPolicy: 'never',
      productComposition: 'unchanged',
      candidateSelection: 'not-evaluated',
      performanceDecision: 'not-evaluated',
      subject: {
        build: command[command.indexOf('--build') + 1],
        sourceCommit: command[command.indexOf('--commit') + 1],
        fixtureGeneration: 'public-bilingual-homogeneous-v1',
        fixtureSHA256: command[command.indexOf('--fixture-sha256') + 1],
        toolchainSHA256: command[command.indexOf('--toolchain-sha256') + 1],
        hostProfile: command[command.indexOf('--host-profile') + 1],
        retrievalUnit: role,
        adapter,
      },
      host: {
        operatingSystem: 'macOS 26.5.2',
        architecture: 'arm64',
        processorCount: role === hostDriftRole ? 17 : 16,
        physicalMemoryBytes: 36_000_000_000,
        evidenceScope: 'single-development-host',
      },
      preparation: {
        scope: 'outside-resource-samples',
        semanticProposalAdmissionCount: semantic ? 1 : 0,
        englishVectorWarmupCount: semantic ? 1 : 0,
        spanishVectorWarmupCount: semantic ? 1 : 0,
      },
      corpus: {
        contentSource: 'public-synthetic-only',
        userLibraryAccess: 'none',
        meetingCount: 60,
        sourceSegmentCount: 480,
        homogeneousEnglishTurnCount: 120,
        homogeneousSpanishTurnCount: 120,
      },
      construction,
      corrections,
    };
  };

  const runner = (command, root) => {
    calls.push(command);
    if (command[0] === 'git' && command[1] === 'status') {
      statusCalls += 1;
      const isDirty = dirty || statusCalls === dirtyStatusCall;
      return result(0, isDirty ? ' M dirty.swift\n' : '');
    }
    if (command[0] === 'git' && command[1] === 'rev-parse' && command[2] === 'HEAD') {
      return result(0, `${commit}\n`);
    }
    if (command[0] === 'git' && command[1] === 'check-ignore' && command[2] === '--quiet') {
      return result(0);
    }
    if (command.length > 2 && command[1].endsWith('retrieval_chunk_resource_fixture.mjs')) {
      const digest = fixtureDigest
        ?? createHash('sha256').update(readFileSync(join(dirname(root), 'fixture.json'))).digest('hex');
      return result(0, `${digest}\n`);
    }
    if (command[0] === 'xcrun' && command[1] === 'swiftc' && command[2] === '--version') {
      return result(0, 'Apple Swift version 6.2.3\n');
    }
    if (command[0] === 'swift' && command[1] === 'build' && command[2] === '-c') {
      const cli = join(root, '.build', 'release', 'portavoz-cli');
      mkdirSync(dirname(cli), {recursive: true});
      writeFileSync(cli, 'fixture', 'utf8');
      return result(0);
    }
    if (command.length > 0 && command[0].endsWith('portavoz-cli')) {
      const role = command[command.indexOf('--retrieval-unit') + 1];
      const output = command[command.indexOf('--output') + 1];
      const call = (roleCalls.get(role) ?? 0) + 1;
      roleCalls.set(role, call);
      const document = makeObservation(command, role, call);
      writeFileSync(output, `${JSON.stringify(document)}\n`, 'utf8');
      return result(0);
    }
    return result(64, '', `unexpected command: ${JSON.stringify(command)}`);
  };
  runner.calls = calls;
  runner.observation = makeObservation;
  return runner;
}

function withWorkspace(fn) {
  const base = realpathSync(mkdtempSync(join(tmpdir(), 'retrieval-chunk-evidence-')));
  try {
    const root = join(base, 'repository');
    mkdirSync(join(root, 'scripts'), {recursive: true});
    writeFileSync(join(root, 'scripts', 'retrieval_chunk_resource_fixture.mjs'), 'fixture', 'utf8');
    const fixture = join(base, 'fixture.json');
    writeFileSync(fixture, '{}\n', 'utf8');
    const output = join(base, 'private-evidence');
    return fn({base, root, fixture, output});
  } finally {
    rmSync(base, {recursive: true, force: true});
  }
}

const SAMPLE_COMMAND = [
  'portavoz-cli', '--build', 'test', '--commit', 'a'.repeat(40),
  '--fixture-sha256', 'b'.repeat(64),
  '--toolchain-sha256', 'c'.repeat(64),
  '--host-profile', 'reference',
];

test('collects rotated owner-only matrix with full bilingual coverage', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner();

    const receiptPath = evidence.collectEvidence(root, fixture, output, 'search4b+d354', 'reference', {runner});

    assert.equal(receiptPath, join(output, 'receipt.json'));
    assert.equal(statSync(output).mode & 0o777, 0o700);
    const entries = readdirSync(output);
    assert.equal(entries.length, 13);
    for (const name of entries) {
      assert.equal(statSync(join(output, name)).mode & 0o777, 0o600);
    }
    const receipt = JSON.parse(readFileSync(receiptPath, 'utf8'));
    assert.equal(receipt.schemaVersion, 2);
    assert.equal(receipt.outcome, 'review-required');
    assert.deepEqual(receipt.blockingReasons, []);
    assert.equal(receipt.fixtureGeneration, 'public-bilingual-homogeneous-v1');
    assert.equal(receipt.corpusCoverage.homogeneousEnglishTurnCount, 120);
    assert.equal(receipt.corpusCoverage.homogeneousSpanishTurnCount, 120);
    assert.equal(receipt.candidateSelection, 'not-evaluated');
    const cliCalls = runner.calls.filter(call => call[0].endsWith('portavoz-cli'));
    assert.equal(cliCalls.length, 12);
    assert.deepEqual(
      cliCalls.map(call => call[call.indexOf('--retrieval-unit') + 1]),
      [
        'segment', 'speaker-turn', 'conversation-window', 'semantic-boundary',
        'speaker-turn', 'conversation-window', 'semantic-boundary', 'segment',
        'conversation-window', 'semantic-boundary', 'segment', 'speaker-turn',
      ],
    );
  });
});

test('rejects dirty source before build', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner({dirty: true});

    assert.throws(
      () => evidence.collectEvidence(root, fixture, output, 'search4b+d354', 'reference', {runner}),
      error => error instanceof evidence.RetrievalChunkEvidenceError && /worktree must be clean/.test(error.message),
    );
    assert.equal(existsSync(output), false);
    assert.ok(!runner.calls.some(call => call[0] === 'swift'));
  });
});

test('binds observations to digest returned by fixture verifier', () => {
  withWorkspace(({root, fixture, output}) => {
    const verifiedDigest = 'f'.repeat(64);
    const runner = createFakeRunner({fixtureDigest: verifiedDigest});

    const receiptPath = evidence.collectEvidence(root, fixture, output, 'search4b+d354', 'reference', {runner});

    const receipt = JSON.parse(readFileSync(receiptPath, 'utf8'));
    assert.equal(receipt.fixtureSHA256, verifiedDigest);
    for (const call of runner.calls) {
      if (call.length > 0 && call[0].endsWith('portavoz-cli')) {
        assert.equal(call[call.indexOf('--fixture-sha256') + 1], verifiedDigest);
      }
    }
  });
});

test('rejects source drift after build and before publication', () => {
  withWorkspace(({base, root, fixture}) => {
    for (const dirtyStatusCall of [2, 3]) {
      const output = join(base, `private-evidence-${dirtyStatusCall}`);
      const runner = createFakeRunner({dirtyStatusCall});
      assert.throws(
        () => evidence.collectEvidence(root, fixture, output, 'search4b+d354', 'reference', {runner}),
        error => error instanceof evidence.RetrievalChunkEvidenceError && /worktree must be clean/.test(error.message),
      );
      assert.equal(existsSync(output), false);
    }
  });
});

test('complete matrix blocks incomplete semantic vector coverage', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner({semanticVectorCount: 239});

    const receiptPath = evidence.collectEvidence(root, fixture, output, 'search4b+d354', 'reference', {runner});

    const receipt = JSON.parse(readFileSync(receiptPath, 'utf8'));
    assert.equal(receipt.outcome, 'blocked');
    assert.deepEqual(receipt.blockingReasons, ['public-fixture-semantic-vector-coverage-incomplete']);
  });
});

test('removes staging when structural observations drift', () => {
  withWorkspace(({base, root, fixture, output}) => {
    const runner = createFakeRunner({driftRole: 'conversation-window'});

    assert.throws(
      () => evidence.collectEvidence(root, fixture, output, 'search4b+d354', 'reference', {runner}),
      error => error instanceof evidence.RetrievalChunkEvidenceError
        && /structural observations drifted/.test(error.message),
    );
    assert.equal(existsSync(output), false);
    assert.ok(!readdirSync(base).some(name => name.startsWith('.private-evidence.partial.')));
  });
});

test('rejects host identity drift across roles', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner({hostDriftRole: 'speaker-turn'});

    assert.throws(
      () => evidence.collectEvidence(root, fixture, output, 'search4b+d354', 'reference', {runner}),
      error => error instanceof evidence.RetrievalChunkEvidenceError
        && /host identity drifted across retrieval roles/.test(error.message),
    );
    assert.equal(existsSync(output), false);
  });
});

test('rejects payload keys', () => {
  const runner = createFakeRunner();
  const document = runner.observation(SAMPLE_COMMAND, 'segment', 1);
  document.text = 'private';

  assert.throws(
    () => evidence.validateObservation(document, {
      role: 'segment',
      build: 'test',
      commit: 'a'.repeat(40),
      fixtureSha256: 'b'.repeat(64),
      toolchainSha256: 'c'.repeat(64),
      hostProfile: 'reference',
    }),
    error => error instanceof evidence.RetrievalChunkEvidenceError && /invalid shape/.test(error.message),
  );
});

test('nonsemantic shape matches Swift optional encoding', () => {
  const runner = createFakeRunner();
  const document = runner.observation(SAMPLE_COMMAND, 'segment', 1);

  assert.ok(!Object.hasOwn(document.construction, 'diagnostics'));
  assert.ok(document.corrections.every(correction => !Object.hasOwn(correction, 'diagnostics')));
  const validated = evidence.validateObservation(document, {
    role: 'segment',
    build: 'test',
    commit: 'a'.repeat(40),
    fixtureSha256: 'b'.repeat(64),
    toolchainSha256: 'c'.repeat(64),
    hostProfile: 'reference',
  });
  assert.equal(validated.subject.retrievalUnit, 'segment');

  document.construction.diagnostics = null;
  assert.throws(
    () => evidence.validateObservation(document, {
      role: 'segment',
      build: 'test',
      commit: 'a'.repeat(40),
      fixtureSha256: 'b'.repeat(64),
      toolchainSha256: 'c'.repeat(64),
      hostProfile: 'reference',
    }),
    error => error instanceof evidence.RetrievalChunkEvidenceError && /invalid shape/.test(error.message),
  );
});

test('rejects forged fixture generation and semantic preparation', () => {
  const runner = createFakeRunner();
  const forgedGen = runner.observation(SAMPLE_COMMAND, 'semantic-boundary', 1);
  forgedGen.subject.fixtureGeneration = 'public-synthetic-v2';
  assert.throws(
    () => evidence.validateObservation(forgedGen, {
      role: 'semantic-boundary',
      build: 'test',
      commit: 'a'.repeat(40),
      fixtureSha256: 'b'.repeat(64),
      toolchainSha256: 'c'.repeat(64),
      hostProfile: 'reference',
    }),
    error => error instanceof evidence.RetrievalChunkEvidenceError && /fixtureGeneration mismatch/.test(error.message),
  );

  const forgedPrep = runner.observation(SAMPLE_COMMAND, 'semantic-boundary', 1);
  forgedPrep.preparation.spanishVectorWarmupCount = 0;
  assert.throws(
    () => evidence.validateObservation(forgedPrep, {
      role: 'semantic-boundary',
      build: 'test',
      commit: 'a'.repeat(40),
      fixtureSha256: 'b'.repeat(64),
      toolchainSha256: 'c'.repeat(64),
      hostProfile: 'reference',
    }),
    error => error instanceof evidence.RetrievalChunkEvidenceError && /preparation does not match/.test(error.message),
  );
});

test('observation loader rejects duplicate keys', () => {
  withWorkspace(({base}) => {
    const path = join(base, 'duplicate-observation.json');
    writeFileSync(path, '{"schemaVersion":2,"schemaVersion":2}\n', 'utf8');

    assert.throws(
      () => evidence.loadJsonFile(path, 'test observation'),
      error => error instanceof evidence.RetrievalChunkEvidenceError && /duplicate key: schemaVersion/.test(error.message),
    );
  });
});

test('rejects Sequoia host', () => {
  const runner = createFakeRunner();
  const document = runner.observation(SAMPLE_COMMAND, 'segment', 1);
  document.host.operatingSystem = 'macOS 15.7.4';

  assert.throws(
    () => evidence.validateObservation(document, {
      role: 'segment',
      build: 'test',
      commit: 'a'.repeat(40),
      fixtureSha256: 'b'.repeat(64),
      toolchainSha256: 'c'.repeat(64),
      hostProfile: 'reference',
    }),
    error => error instanceof evidence.RetrievalChunkEvidenceError && /host must be supported Tahoe/.test(error.message),
  );
});

test('rejects host profile and equivalent correction forgery', () => {
  const runner = createFakeRunner();
  const lowMem = runner.observation(SAMPLE_COMMAND, 'segment', 1);
  lowMem.host.physicalMemoryBytes = 8 * evidence.GIBIBYTE;
  assert.throws(
    () => evidence.validateObservation(lowMem, {
      role: 'segment',
      build: 'test',
      commit: 'a'.repeat(40),
      fixtureSha256: 'b'.repeat(64),
      toolchainSha256: 'c'.repeat(64),
      hostProfile: 'reference',
    }),
    error => error instanceof evidence.RetrievalChunkEvidenceError
      && /physical memory does not match host profile/.test(error.message),
  );

  const rebuilt = runner.observation(SAMPLE_COMMAND, 'segment', 1);
  rebuilt.corrections[1].retainedUnitCount -= 1;
  rebuilt.corrections[1].candidateEmbeddingUpsertCount = 1;
  assert.throws(
    () => evidence.validateObservation(rebuilt, {
      role: 'segment',
      build: 'test',
      commit: 'a'.repeat(40),
      fixtureSha256: 'b'.repeat(64),
      toolchainSha256: 'c'.repeat(64),
      hostProfile: 'reference',
    }),
    error => error instanceof evidence.RetrievalChunkEvidenceError && /rebuilt equivalent units/.test(error.message),
  );
});
