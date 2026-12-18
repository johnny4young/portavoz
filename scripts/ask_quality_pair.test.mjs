import test from 'node:test';
import assert from 'node:assert/strict';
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
import {basename, dirname, join} from 'node:path';
import {canonicalJson} from './strict_json.mjs';
import * as pair from './ask_quality_pair.mjs';

const SEMANTIC_BOUNDARY_ADAPTER = `semantic-v1.${'b'.repeat(64)}`;

function createFakeRunner({
  outcome = 'candidate-parity',
  dirty = false,
  failAt = null,
  reportedCandidateAdapter = null,
  driftUnit = null,
} = {}) {
  const calls = [];
  const observationCalls = new Map();
  const commit = 'a'.repeat(40);
  const result = (returncode, stdout = '', stderr = '') => ({returncode, stdout, stderr});

  const runner = (command, root) => {
    calls.push(command);
    if (command[0] === 'git' && command[1] === 'status') {
      return result(0, dirty ? ' M Sources/Dirty.swift\n' : '');
    }
    if (command[0] === 'git' && command[1] === 'rev-parse' && command[2] === 'HEAD') {
      return result(0, `${commit}\n`);
    }
    if (command[0] === 'git' && command[1] === 'check-ignore' && command[2] === '--quiet') {
      return result(0);
    }
    if (command[0] === 'swift' && command[1] === 'build' && command[2] === '-c') {
      const cli = join(root, '.build', 'release', 'portavoz-cli');
      mkdirSync(dirname(cli), {recursive: true});
      writeFileSync(cli, 'fixture', 'utf8');
      return result(0);
    }
    if (command.length > 2 && command[1].endsWith('ask_quality.mjs')) {
      const action = command[2];
      if (action === 'verify-public') return result(0);
      const output = command[command.indexOf('--output') + 1];
      if (action === 'evaluate') {
        if (failAt === 'evaluate') return result(64, '', 'invalid observations');
        writeFileSync(output, '{}\n', 'utf8');
        return result(1);
      }
      if (action === 'compare') {
        const candidateScorecard = command[command.indexOf('--candidate') + 1];
        const candidate = basename(candidateScorecard).replace(/-scorecard\.json$/, '');
        writeFileSync(
          output,
          `${JSON.stringify({
            outcome,
            subject: {
              build: 'search4d',
              commit,
              controlAdapter: pair.SEGMENT_ADAPTER,
              candidateAdapter: reportedCandidateAdapter
                ?? (candidate === 'semantic-boundary'
                  ? SEMANTIC_BOUNDARY_ADAPTER
                  : pair.CANDIDATE_ADAPTERS[candidate]),
            },
          })}\n`,
          'utf8',
        );
        return result(outcome === 'candidate-parity' ? 0 : 1);
      }
    }
    if (command.length > 0 && command[0].endsWith('portavoz-cli')) {
      const unit = command[command.indexOf('--retrieval-unit') + 1];
      if (failAt === unit) return result(64, '', 'embedding assets unavailable');
      const output = command[command.indexOf('--output') + 1];
      const count = (observationCalls.get(unit) ?? 0) + 1;
      observationCalls.set(unit, count);
      const document = {unit};
      if (unit === driftUnit && count > 1) document.run = count;
      writeFileSync(output, `${canonicalJson(document)}\n`, 'utf8');
      return result(0);
    }
    return result(64, '', `unexpected command: ${JSON.stringify(command)}`);
  };
  runner.calls = calls;
  runner.commit = commit;
  return runner;
}

function withWorkspace(fn) {
  const base = realpathSync(mkdtempSync(join(tmpdir(), 'ask-pair-')));
  try {
    const root = join(base, 'repository');
    mkdirSync(join(root, 'scripts'), {recursive: true});
    writeFileSync(join(root, 'scripts', 'ask_quality.mjs'), 'fixture', 'utf8');
    mkdirSync(join(root, 'Fixtures', 'AskQuality'), {recursive: true});
    const fixture = join(root, 'Fixtures', 'AskQuality', 'public-synthetic-v2.json');
    writeFileSync(fixture, '{}\n', 'utf8');
    const output = join(base, 'private-evidence');
    return fn({base, root, fixture, output});
  } finally {
    rmSync(base, {recursive: true, force: true});
  }
}

test('publishes complete owner-only pair from one commit', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner();

    const [status, receipt] = pair.collectPair(root, fixture, output, 'search4d', {runner});

    assert.equal(status, 0);
    assert.equal(receipt, join(output, 'comparison.json'));
    assert.deepEqual(new Set(readdirSync(output)), new Set([
      'segment-observations.json',
      'segment-scorecard.json',
      'speaker-turn-observations.json',
      'speaker-turn-scorecard.json',
      'comparison.json',
      'determinism.json',
    ]));
    assert.equal(statSync(output).mode & 0o777, 0o700);
    for (const name of readdirSync(output)) {
      assert.equal(statSync(join(output, name)).mode & 0o777, 0o600);
    }
    const cliCalls = runner.calls.filter(call => call[0].endsWith('portavoz-cli'));
    assert.equal(cliCalls.length, 6);
    assert.ok(cliCalls.every(call => call.includes('never')));
    assert.ok(cliCalls.every(call => call.includes(runner.commit)));
    assert.deepEqual(
      cliCalls.map(call => call[call.indexOf('--retrieval-unit') + 1]),
      ['segment', 'speaker-turn', 'segment', 'speaker-turn', 'segment', 'speaker-turn'],
    );
    const determinism = JSON.parse(readFileSync(join(output, 'determinism.json'), 'utf8'));
    assert.equal(determinism.kind, 'ask-quality-determinism');
    assert.equal(determinism.outcome, 'deterministic');
    assert.equal(determinism.runsPerRole, 3);
    assert.equal(determinism.subject.candidateAdapter, pair.CANDIDATE_ADAPTERS['speaker-turn']);
    assert.ok(Object.values(determinism.digests).every(value => value.length === 64));
  });
});

test('publishes declared conversation window pair', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner();

    const [status, receipt] = pair.collectPair(root, fixture, output, 'search4d', {
      candidate: 'conversation-window',
      runner,
    });

    assert.equal(status, 0);
    assert.equal(receipt, join(output, 'comparison.json'));
    assert.deepEqual(new Set(readdirSync(output)), new Set([
      'segment-observations.json',
      'segment-scorecard.json',
      'conversation-window-observations.json',
      'conversation-window-scorecard.json',
      'comparison.json',
      'determinism.json',
    ]));
    const cliCalls = runner.calls.filter(call => call[0].endsWith('portavoz-cli'));
    assert.deepEqual(
      cliCalls.map(call => call[call.indexOf('--retrieval-unit') + 1]),
      [
        'segment', 'conversation-window',
        'segment', 'conversation-window',
        'segment', 'conversation-window',
      ],
    );
  });
});

test('publishes declared semantic boundary pair', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner();

    const [status, receipt] = pair.collectPair(root, fixture, output, 'search4d', {
      candidate: 'semantic-boundary',
      runner,
    });

    assert.equal(status, 0);
    assert.equal(receipt, join(output, 'comparison.json'));
    assert.deepEqual(new Set(readdirSync(output)), new Set([
      'segment-observations.json',
      'segment-scorecard.json',
      'semantic-boundary-observations.json',
      'semantic-boundary-scorecard.json',
      'comparison.json',
      'determinism.json',
    ]));
    const cliCalls = runner.calls.filter(call => call[0].endsWith('portavoz-cli'));
    assert.deepEqual(
      cliCalls.map(call => call[call.indexOf('--retrieval-unit') + 1]),
      [
        'segment', 'semantic-boundary',
        'segment', 'semantic-boundary',
        'segment', 'semantic-boundary',
      ],
    );
  });
});

test('refuses nondeterministic fresh-process observations', () => {
  withWorkspace(({base, root, fixture, output}) => {
    const runner = createFakeRunner({driftUnit: 'semantic-boundary'});

    assert.throws(
      () => pair.collectPair(root, fixture, output, 'search4d', {
        candidate: 'semantic-boundary',
        runner,
      }),
      error => error instanceof pair.AskQualityPairError && /not deterministic across fresh processes/.test(error.message),
    );
    assert.equal(existsSync(output), false);
    assert.deepEqual(readdirSync(base).filter(name => name.startsWith('.private-evidence.')), []);
  });
});

test('refuses too few or too many determinism runs', () => {
  withWorkspace(({root, fixture, output}) => {
    for (const runs of [2, 6, true]) {
      const runner = createFakeRunner();
      assert.throws(
        () => pair.collectPair(root, fixture, output, 'search4d', {runs, runner}),
        error => error instanceof pair.AskQualityPairError && /runs/.test(error.message),
      );
      assert.deepEqual(runner.calls, []);
    }
  });
});

test('refuses malformed semantic boundary adapter identity', () => {
  withWorkspace(({base, root, fixture, output}) => {
    const runner = createFakeRunner({reportedCandidateAdapter: `semantic-v1.${'B'.repeat(64)}`});

    assert.throws(
      () => pair.collectPair(root, fixture, output, 'search4d', {
        candidate: 'semantic-boundary',
        runner,
      }),
      error => error instanceof pair.AskQualityPairError && /lost selected adapter identity/.test(error.message),
    );
    assert.equal(existsSync(output), false);
    assert.deepEqual(readdirSync(base).filter(name => name.startsWith('.private-evidence.')), []);
  });
});

test('rejects an unknown candidate before inspecting source', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner();

    assert.throws(
      () => pair.collectPair(root, fixture, output, 'search4d', {
        candidate: 'semantic-paragraph',
        runner,
      }),
      error => error instanceof pair.AskQualityPairError && /unsupported candidate/.test(error.message),
    );
    assert.deepEqual(runner.calls, []);
    assert.equal(existsSync(output), false);
  });
});

test('refuses a receipt for a different registered candidate', () => {
  withWorkspace(({base, root, fixture, output}) => {
    const runner = createFakeRunner({reportedCandidateAdapter: pair.CANDIDATE_ADAPTERS['speaker-turn']});

    assert.throws(
      () => pair.collectPair(root, fixture, output, 'search4d', {
        candidate: 'conversation-window',
        runner,
      }),
      error => error instanceof pair.AskQualityPairError && /lost selected adapter identity/.test(error.message),
    );
    assert.equal(existsSync(output), false);
    assert.deepEqual(readdirSync(base).filter(name => name.startsWith('.private-evidence.')), []);
  });
});

test('publishes blocked receipt with nonzero quality status', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner({outcome: 'blocked'});

    const [status, receipt] = pair.collectPair(root, fixture, output, 'search4d', {runner});

    assert.equal(status, 1);
    assert.ok(statSync(receipt).isFile());
  });
});

test('rejects dirty source before building or creating output', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner({dirty: true});

    assert.throws(
      () => pair.collectPair(root, fixture, output, 'search4d', {runner}),
      error => error instanceof pair.AskQualityPairError && /must be clean/.test(error.message),
    );
    assert.equal(existsSync(output), false);
    assert.ok(!runner.calls.some(call => call[0] === 'swift'));
  });
});

test('failure removes private partial output and lock', () => {
  withWorkspace(({base, root, fixture, output}) => {
    const runner = createFakeRunner({failAt: 'segment'});

    assert.throws(
      () => pair.collectPair(root, fixture, output, 'search4d', {runner}),
      error => error instanceof pair.AskQualityPairError && /embedding assets unavailable/.test(error.message),
    );
    assert.equal(existsSync(output), false);
    assert.deepEqual(readdirSync(base).filter(name => name.startsWith('.private-evidence.')), []);
  });
});

test('refuses to overwrite an existing evidence directory', () => {
  withWorkspace(({root, fixture, output}) => {
    mkdirSync(output);
    const runner = createFakeRunner();

    assert.throws(
      () => pair.collectPair(root, fixture, output, 'search4d', {runner}),
      error => error instanceof pair.AskQualityPairError && /already exists/.test(error.message),
    );
    assert.deepEqual(runner.calls, []);
  });
});

test('evaluator contract error is not treated as a blocked score', () => {
  withWorkspace(({root, fixture, output}) => {
    const runner = createFakeRunner({failAt: 'evaluate'});

    assert.throws(
      () => pair.collectPair(root, fixture, output, 'search4d', {runner}),
      error => error instanceof pair.AskQualityPairError && /evaluation failed/.test(error.message),
    );
    assert.equal(existsSync(output), false);
  });
});
