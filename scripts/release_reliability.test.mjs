import assert from 'node:assert/strict';
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join} from 'node:path';
import {test} from 'node:test';
import * as reliability from './release_reliability.mjs';

const VERSION = '1.0.0';
const BUILD = '202607280001';
const COMMIT = 'a'.repeat(40);

function silentIo() {
  const out = [];
  const err = [];
  return {
    stdout: {write: chunk => out.push(chunk)},
    stderr: {write: chunk => err.push(chunk)},
    out,
    err,
  };
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'release-reliability-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function evaluateArgs(deterministic, distribution, field, output, qualification = []) {
  const args = [
    'evaluate',
    '--version',
    VERSION,
    '--build',
    BUILD,
    '--commit',
    COMMIT,
    '--output',
    output,
  ];
  if (deterministic !== null) {
    args.push('--deterministic-receipt', deterministic);
  }
  if (distribution !== null) {
    args.push('--distribution-receipt', distribution);
  }
  for (const receipt of qualification) {
    args.push('--qualification-receipt', receipt);
  }
  for (const evidence of field) {
    args.push('--field-evidence', evidence);
  }
  return args;
}

function writeDeterministic(root, commit = COMMIT) {
  const filePath = join(root, 'deterministic.json');
  writeFileSync(
    filePath,
    JSON.stringify({
      schemaVersion: 1,
      kind: 'deterministic',
      collectedAt: '2026-07-28T12:00:00Z',
      release: {version: VERSION, build: BUILD, commit},
      proofs: reliability.DETERMINISTIC_PROOFS.map(identifier => ({id: identifier, state: 'pass'})),
    }),
  );
  return filePath;
}

function writeDistribution(root) {
  const filePath = join(root, 'distribution.json');
  writeFileSync(
    filePath,
    JSON.stringify({
      schemaVersion: 1,
      kind: 'distribution',
      collectedAt: '2026-07-28T12:05:00Z',
      release: {version: VERSION, build: BUILD, commit: COMMIT},
      artifact: {sha256: 'c'.repeat(64)},
      proofs: [{id: 'distribution', state: 'pass'}],
    }),
  );
  return filePath;
}

function writeQualification(root, scope, {commit = COMMIT, name = null} = {}) {
  const release = {version: VERSION, build: BUILD, commit};
  const descriptor = reliability.QUALIFICATION_RECEIPTS[scope];
  const payload = {
    schemaVersion: 1,
    kind: 'qualification',
    scope,
    collectedAt: '2026-07-28T12:07:00Z',
    release,
    proofs: descriptor.proofs.map(identifier => ({id: identifier, state: 'pass'})),
  };
  let filePath;
  if (descriptor.authorityKind) {
    const evidence = join(root, name ?? scope);
    mkdirSync(evidence);
    const authority = {
      schemaVersion: 1,
      kind: descriptor.authorityKind,
      collectedAt: payload.collectedAt,
      release,
    };
    writeFileSync(join(evidence, 'authority.json'), JSON.stringify(authority));
    payload.authoritySHA256 = reliability.canonicalDocumentSha256(authority);
    filePath = join(evidence, 'qualification.json');
  } else {
    filePath = join(root, `${name ?? scope}.json`);
  }
  writeFileSync(filePath, JSON.stringify(payload));
  return filePath;
}

function writeCompleteQualification(root) {
  return Object.keys(reliability.QUALIFICATION_RECEIPTS).map(scope => writeQualification(root, scope));
}

function writeField(root, name, fixture, osMajor) {
  const directory = join(root, name);
  mkdirSync(directory);
  const payload = {
    protocolVersion: 2,
    collectedAt: '2026-07-28T12:10:00Z',
    fixture,
    meetingReference: 'meeting-0123456789ab',
    outcome: 'pass',
    evidence: reliability.FIXTURE_EVIDENCE[fixture].map(identifier => ({
      id: identifier,
      subsystem: reliability.EVIDENCE_SUBSYSTEMS[identifier],
      state: 'pass',
    })),
    elapsedSeconds: null,
    app: {version: VERSION, build: BUILD},
    macOS: {productVersion: `${osMajor}.5`, buildVersion: '25F70'},
    supportReports: {
      beforeRefine: {
        formatVersion: 2,
        generatedAt: '2026-07-28T12:00:00Z',
        meetingCount: 1,
        selectedMeeting: {
          lifecycleState: 'captured',
          transcriptRevision: 1,
          audioAssetCount: 2,
          segmentCount: 1,
          processingJobCount: 1,
        },
      },
      afterRefine: fixture === 'mixed-language'
        ? {
          formatVersion: 2,
          generatedAt: '2026-07-28T12:05:00Z',
          meetingCount: 1,
          selectedMeeting: {
            lifecycleState: 'captured',
            transcriptRevision: 2,
            audioAssetCount: 2,
            segmentCount: 1,
            processingJobCount: 1,
          },
        }
        : null,
    },
  };
  writeFileSync(join(directory, 'manifest.json'), JSON.stringify(payload));
  return directory;
}

function writeCompleteFieldEvidence(root) {
  return [
    writeField(root, 'built-in-26', 'built-in-speaker-mic', 26),
    writeField(root, 'airpods-26', 'airpods', 26),
    writeField(root, 'callback', 'source-callback-interruption', 26),
    writeField(root, 'long-call', 'long-call', 26),
    writeField(root, 'model-cold', 'model-cold-start', 26),
    writeField(root, 'mixed', 'mixed-language', 26),
  ];
}

test('complete evidence passes and preserves proof classes', () => {
  withTempDir(root => {
    const deterministic = writeDeterministic(root);
    const distribution = writeDistribution(root);
    const qualification = writeCompleteQualification(root);
    const field = writeCompleteFieldEvidence(root);
    const output = join(root, 'scorecard');

    const result = reliability.mainFromArgs(
      evaluateArgs(deterministic, distribution, field, output, qualification),
      silentIo(),
    );

    assert.equal(result, 0);
    const scorecard = JSON.parse(readFileSync(join(output, 'readiness.json'), 'utf8'));
    assert.equal(scorecard.outcome, 'pass');
    assert.deepEqual(
      new Set(scorecard.proofs.map(proof => proof.class)),
      new Set([
        'deterministic-automated',
        'candidate-automated',
        'source-integration',
        'signed-build',
        'production-sync',
        'real-hardware',
        'assistive-technology',
        'user-field',
      ]),
    );
    assert.equal(scorecard.artifact.sha256, 'c'.repeat(64));
    const rendered = readFileSync(join(output, 'readiness.md'), 'utf8');
    assert.ok(!rendered.includes('meeting-0123456789ab'));
    assert.equal(statSync(join(output, 'readiness.json')).mode & 0o777, 0o600);
  });
});

test('missing evidence blocks without becoming an error', () => {
  withTempDir(root => {
    const output = join(root, 'scorecard');
    const result = reliability.mainFromArgs(
      ['evaluate', '--version', VERSION, '--build', BUILD, '--commit', COMMIT, '--output', output],
      silentIo(),
    );

    assert.equal(result, 1);
    const scorecard = JSON.parse(readFileSync(join(output, 'readiness.json'), 'utf8'));
    assert.equal(scorecard.outcome, 'blocked');
    assert.ok(scorecard.proofs.every(proof => proof.state === 'missing'));
  });
});

test('missing default receipt paths still produce a scorecard', () => {
  withTempDir(root => {
    const output = join(root, 'scorecard');
    const result = reliability.mainFromArgs(
      evaluateArgs(join(root, 'missing-deterministic.json'), join(root, 'missing-distribution.json'), [], output),
      silentIo(),
    );

    assert.equal(result, 1);
    const scorecard = JSON.parse(readFileSync(join(output, 'readiness.json'), 'utf8'));
    assert.equal(scorecard.outcome, 'blocked');
    assert.equal(
      scorecard.proofs.find(proof => proof.id === 'signed.distribution').state,
      'missing',
    );
  });
});

test('failed field fixture remains release blocking', () => {
  withTempDir(root => {
    const deterministic = writeDeterministic(root);
    const distribution = writeDistribution(root);
    const field = writeCompleteFieldEvidence(root);
    const manifestPath = join(field[0], 'manifest.json');
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
    manifest.outcome = 'fail';
    manifest.evidence[0].state = 'fail';
    writeFileSync(manifestPath, JSON.stringify(manifest));

    const output = join(root, 'scorecard');
    const result = reliability.mainFromArgs(evaluateArgs(deterministic, distribution, field, output), silentIo());

    assert.equal(result, 1);
    const scorecard = JSON.parse(readFileSync(join(output, 'readiness.json'), 'utf8'));
    assert.equal(scorecard.proofs.find(item => item.id === 'hardware.built-in.tahoe').state, 'fail');
  });
});

test('mismatched deterministic commit is rejected', () => {
  withTempDir(root => {
    const deterministic = writeDeterministic(root, 'b'.repeat(40));
    assert.throws(
      () => reliability.evaluateNamespace(evaluateArgs(deterministic, null, [], join(root, 'scorecard')), silentIo()),
      error => error instanceof reliability.ReliabilityError && /does not match requested release/.test(error.message),
    );
  });
});

test('mismatched qualification commit is rejected', () => {
  withTempDir(root => {
    const qualification = writeQualification(root, 'candidate-automation', {commit: 'b'.repeat(40)});
    assert.throws(
      () => reliability.evaluateNamespace(
        evaluateArgs(null, null, [], join(root, 'scorecard'), [qualification]),
        silentIo(),
      ),
      error => error instanceof reliability.ReliabilityError && /does not match requested release/.test(error.message),
    );
  });
});

test('repeated qualification scope is rejected', () => {
  withTempDir(root => {
    const first = writeQualification(root, 'candidate-automation', {name: 'candidate-a'});
    const second = writeQualification(root, 'candidate-automation', {name: 'candidate-b'});
    assert.throws(
      () => reliability.evaluateNamespace(
        evaluateArgs(null, null, [], join(root, 'scorecard'), [first, second]),
        silentIo(),
      ),
      error => error instanceof reliability.ReliabilityError && /repeat scope: candidate-automation/.test(error.message),
    );
  });
});

test('authority-owned qualification requires its sibling', () => {
  withTempDir(root => {
    const receipt = writeQualification(root, 'production-sync');
    unlinkSync(join(dirname(receipt), 'authority.json'));
    assert.throws(
      () => reliability.evaluateNamespace(
        evaluateArgs(null, null, [], join(root, 'scorecard'), [receipt]),
        silentIo(),
      ),
      error => error instanceof reliability.ReliabilityError
        && /qualification receipt 1 authority not found/.test(error.message),
    );
  });
});

test('assistive qualification requires its exact authority sibling', () => {
  withTempDir(root => {
    const receipt = writeQualification(root, 'assistive-technology');
    unlinkSync(join(dirname(receipt), 'authority.json'));
    assert.throws(
      () => reliability.evaluateNamespace(
        evaluateArgs(null, null, [], join(root, 'scorecard'), [receipt]),
        silentIo(),
      ),
      error => error instanceof reliability.ReliabilityError
        && /qualification receipt 1 authority not found/.test(error.message),
    );
  });
});

test('authority-owned qualification rejects sibling drift', () => {
  withTempDir(root => {
    const receipt = writeQualification(root, 'source-integration');
    const authorityPath = join(dirname(receipt), 'authority.json');
    const authority = JSON.parse(readFileSync(authorityPath, 'utf8'));
    authority.unexpected = 'drift';
    writeFileSync(authorityPath, JSON.stringify(authority));

    assert.throws(
      () => reliability.evaluateNamespace(
        evaluateArgs(null, null, [], join(root, 'scorecard'), [receipt]),
        silentIo(),
      ),
      error => error instanceof reliability.ReliabilityError && /authority digest differs/.test(error.message),
    );
  });
});

test('authority-owned qualification rejects renamed or symlinked pair', () => {
  withTempDir(root => {
    const receipt = writeQualification(root, 'production-sync');
    const renamed = join(dirname(receipt), 'production-sync.json');
    renameSync(receipt, renamed);
    assert.throws(
      () => reliability.evaluateNamespace(
        evaluateArgs(null, null, [], join(root, 'renamed-scorecard'), [renamed]),
        silentIo(),
      ),
      error => error instanceof reliability.ReliabilityError
        && /must retain its owner directory and qualification\.json name/.test(error.message),
    );
  });

  withTempDir(root => {
    const receipt = writeQualification(root, 'source-integration');
    const authority = join(dirname(receipt), 'authority.json');
    const target = join(root, 'moved-authority.json');
    renameSync(authority, target);
    symlinkSync(target, authority);
    assert.throws(
      () => reliability.evaluateNamespace(
        evaluateArgs(null, null, [], join(root, 'symlink-scorecard'), [receipt]),
        silentIo(),
      ),
      error => error instanceof reliability.ReliabilityError
        && /authority must not be a symbolic link/.test(error.message),
    );
  });
});

test('qualification receipt rejects content-bearing additions', () => {
  withTempDir(root => {
    const receipt = writeQualification(root, 'candidate-automation');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.transcript = 'private';
    writeFileSync(receipt, JSON.stringify(document));

    assert.throws(
      () => reliability.evaluateNamespace(
        evaluateArgs(null, null, [], join(root, 'scorecard'), [receipt]),
        silentIo(),
      ),
      error => error instanceof reliability.ReliabilityError && /forbidden keys: transcript/.test(error.message),
    );
  });
});

test('failed qualification proof remains release blocking', () => {
  withTempDir(root => {
    const receipt = writeQualification(root, 'candidate-automation');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.proofs.find(proof => proof.id === 'model-gated').state = 'fail';
    writeFileSync(receipt, JSON.stringify(document));
    const output = join(root, 'scorecard');

    const result = reliability.mainFromArgs(evaluateArgs(null, null, [], output, [receipt]), silentIo());
    assert.equal(result, 1);
    const scorecard = JSON.parse(readFileSync(join(output, 'readiness.json'), 'utf8'));
    assert.equal(scorecard.proofs.find(item => item.id === 'candidate.model-gated').state, 'fail');
  });
});

test('incomplete qualification receipt is malformed', () => {
  withTempDir(root => {
    const receipt = writeQualification(root, 'candidate-automation');
    const document = JSON.parse(readFileSync(receipt, 'utf8'));
    document.proofs.pop();
    writeFileSync(receipt, JSON.stringify(document));

    assert.throws(
      () => reliability.evaluateNamespace(
        evaluateArgs(null, null, [], join(root, 'scorecard'), [receipt]),
        silentIo(),
      ),
      error => error instanceof reliability.ReliabilityError
        && /is missing proofs: complete-bilingual-ui/.test(error.message),
    );
  });
});

test('distribution receipt requires exact commit', () => {
  withTempDir(root => {
    const distribution = writeDistribution(root);
    const document = JSON.parse(readFileSync(distribution, 'utf8'));
    delete document.release.commit;
    writeFileSync(distribution, JSON.stringify(document));

    assert.throws(
      () => reliability.evaluateNamespace(evaluateArgs(null, distribution, [], join(root, 'scorecard')), silentIo()),
      error => error instanceof reliability.ReliabilityError && /release\.commit is required/.test(error.message),
    );
  });
});

test('record distribution binds commit and owner permissions', () => {
  withTempDir(root => {
    const output = join(root, 'distribution.json');
    const result = reliability.mainFromArgs(
      [
        'record-distribution',
        '--version',
        VERSION,
        '--build',
        BUILD,
        '--commit',
        COMMIT,
        '--sha256',
        'c'.repeat(64),
        '--output',
        output,
      ],
      silentIo(),
    );

    assert.equal(result, 0);
    const document = JSON.parse(readFileSync(output, 'utf8'));
    assert.equal(document.release.commit, COMMIT);
    assert.equal(statSync(output).mode & 0o777, 0o600);
  });
});

test('repeated fixture and platform is rejected', () => {
  withTempDir(root => {
    const first = writeField(root, 'airpods-a', 'airpods', 26);
    const second = writeField(root, 'airpods-b', 'airpods', 26);
    assert.throws(
      () => reliability.evaluateNamespace(evaluateArgs(null, null, [first, second], join(root, 'scorecard')), silentIo()),
      error => error instanceof reliability.ReliabilityError && /repeats fixture\/platform/.test(error.message),
    );
  });
});

test('field package from macOS 15 is rejected', () => {
  withTempDir(root => {
    const evidence = writeField(root, 'long-call', 'long-call', 15);
    assert.throws(
      () => reliability.evaluateNamespace(evaluateArgs(null, null, [evidence], join(root, 'scorecard')), silentIo()),
      error => error instanceof reliability.ReliabilityError && /must be Tahoe or newer/.test(error.message),
    );
  });
});

test('contract requires only tahoe platform cells', () => {
  const contract = JSON.parse(readFileSync(reliability.DEFAULT_CONTRACT, 'utf8'));
  const identifiers = contract.proofs.map(proof => proof.id);
  assert.deepEqual(identifiers, [...reliability.CONTRACT_PROOF_IDS]);
  assert.equal(identifiers.length, 25);
  assert.deepEqual(
    new Set(
      contract.proofs
        .filter(proof => Object.prototype.hasOwnProperty.call(proof.source, 'macOSMajor'))
        .map(proof => proof.source.macOSMajor),
    ),
    new Set([26]),
  );
});

test('field manifest rejects content-bearing additions', () => {
  withTempDir(root => {
    const evidence = writeField(root, 'mixed', 'mixed-language', 26);
    const manifestPath = join(evidence, 'manifest.json');
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
    manifest.meetingTitle = 'private';
    writeFileSync(manifestPath, JSON.stringify(manifest));

    assert.throws(
      () => reliability.evaluateNamespace(evaluateArgs(null, null, [evidence], join(root, 'scorecard')), silentIo()),
      error => error instanceof reliability.ReliabilityError && /forbidden keys: meetingTitle/.test(error.message),
    );
  });
});

test('incomplete field fixture is release blocking, not malformed', () => {
  withTempDir(root => {
    const field = writeField(root, 'long-call', 'long-call', 26);
    const manifestPath = join(field, 'manifest.json');
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
    manifest.outcome = 'incomplete';
    manifest.evidence[0].state = 'not-observed';
    writeFileSync(manifestPath, JSON.stringify(manifest));

    const output = join(root, 'scorecard');
    const result = reliability.mainFromArgs(evaluateArgs(null, null, [field], output), silentIo());
    assert.equal(result, 1);
    const scorecard = JSON.parse(readFileSync(join(output, 'readiness.json'), 'utf8'));
    assert.equal(scorecard.proofs.find(item => item.id === 'hardware.long-call').state, 'not-observed');
  });
});

test('field manifest rejects nonfinite elapsed time', () => {
  withTempDir(root => {
    const evidence = writeField(root, 'long-call', 'long-call', 26);
    const manifestPath = join(evidence, 'manifest.json');
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
    manifest.elapsedSeconds = Number.NaN;
    assert.throws(
      () => reliability.validateFieldManifest(manifest, 'field evidence 1'),
      error => error instanceof reliability.ReliabilityError && /elapsedSeconds must be finite/.test(error.message),
    );
    writeFileSync(manifestPath, readFileSync(manifestPath, 'utf8').replace('"elapsedSeconds":null', '"elapsedSeconds":NaN'));
    assert.throws(
      () => reliability.evaluateNamespace(evaluateArgs(null, null, [evidence], join(root, 'scorecard')), silentIo()),
      error => error instanceof reliability.ReliabilityError && /valid UTF-8 JSON/.test(error.message),
    );
  });
});

test('contract rejects unknown receipt proof', () => {
  withTempDir(root => {
    const contract = JSON.parse(readFileSync(reliability.DEFAULT_CONTRACT, 'utf8'));
    contract.proofs[0].source.proof = 'typo';
    const contractPath = join(root, 'contract.json');
    writeFileSync(contractPath, JSON.stringify(contract));
    const args = [...evaluateArgs(null, null, [], join(root, 'scorecard')), '--contract', contractPath];

    assert.throws(
      () => reliability.evaluateNamespace(args, silentIo()),
      error => error instanceof reliability.ReliabilityError
        && /references unknown deterministic-receipt proof/.test(error.message),
    );
  });
});

test('contract rejects qualification class mismatch', () => {
  withTempDir(root => {
    const contract = JSON.parse(readFileSync(reliability.DEFAULT_CONTRACT, 'utf8'));
    contract.proofs.find(item => item.id === 'candidate.model-gated').class = 'source-integration';
    const contractPath = join(root, 'contract.json');
    writeFileSync(contractPath, JSON.stringify(contract));
    const args = [...evaluateArgs(null, null, [], join(root, 'scorecard')), '--contract', contractPath];

    assert.throws(
      () => reliability.evaluateNamespace(args, silentIo()),
      error => error instanceof reliability.ReliabilityError
        && /candidate-automation requires 'candidate-automated'/.test(error.message),
    );
  });
});

test('contract rejects a missing release gate', () => {
  withTempDir(root => {
    const contract = JSON.parse(readFileSync(reliability.DEFAULT_CONTRACT, 'utf8'));
    contract.proofs = contract.proofs.filter(proof => proof.id !== 'candidate.upgrade-recovery');
    const contractPath = join(root, 'contract.json');
    writeFileSync(contractPath, JSON.stringify(contract));
    const args = [...evaluateArgs(null, null, [], join(root, 'scorecard')), '--contract', contractPath];

    assert.throws(
      () => reliability.evaluateNamespace(args, silentIo()),
      error => error instanceof reliability.ReliabilityError && /missing candidate\.upgrade-recovery/.test(error.message),
    );
  });
});

test('contract rejects reused evidence authority', () => {
  withTempDir(root => {
    const contract = JSON.parse(readFileSync(reliability.DEFAULT_CONTRACT, 'utf8'));
    contract.proofs.find(item => item.id === 'candidate.upgrade-recovery').source.proof = 'long-capture';
    const contractPath = join(root, 'contract.json');
    writeFileSync(contractPath, JSON.stringify(contract));
    const args = [...evaluateArgs(null, null, [], join(root, 'scorecard')), '--contract', contractPath];

    assert.throws(
      () => reliability.evaluateNamespace(args, silentIo()),
      error => error instanceof reliability.ReliabilityError && /reuses one evidence authority/.test(error.message),
    );
  });
});
