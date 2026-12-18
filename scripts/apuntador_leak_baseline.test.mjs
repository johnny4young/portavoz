import test from 'node:test';
import assert from 'node:assert/strict';
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

import * as liveAssistValidation from './live_assist_validation.mjs';
import {
  ApuntadorLeakBaselineError,
  EXPECTED_ITERATIONS,
  EXPECTED_POLICIES,
  EXPECTED_SCENARIOS,
  SCHEMA_VERSION,
  assembleReceipt,
  fileSha256,
  hostIdentity,
  loadContract,
  loadJson,
  main,
  observeRun,
  toolchainIdentity,
  validateLiveAssistEvidence,
  validateReceipt,
  writeJson,
} from './apuntador_leak_baseline.mjs';

const ROOT = fileURLToPath(new URL('../', import.meta.url));
const COMMIT = 'a'.repeat(40);
const BUILD = '202608301200';

const FAKE_HOST = Object.freeze({
  platform: 'macOS',
  version: '26.5.2',
  build: '25F84',
  architecture: 'arm64',
});

const FAKE_TOOLCHAIN = Object.freeze({
  xcode: '26.6',
  build: '17F113',
  leaksMode: 'at-exit-no-content-no-stacks',
});

function withTempRoot(fn) {
  const root = mkdtempSync(join(tmpdir(), 'apuntador-leak-baseline-'));
  try {
    return fn(root);
  } finally {
    rmSync(root, {recursive: true, force: true});
  }
}

function writeTempJson(root, name, document) {
  const filePath = join(root, name);
  writeFileSync(filePath, JSON.stringify(document), 'utf8');
  return filePath;
}

function writeTempLog(root, text) {
  const filePath = join(root, 'leaks.log');
  writeFileSync(filePath, text, 'utf8');
  return filePath;
}

function resourceSample(iterations = 10) {
  return {
    run: 1,
    wallDurationMilliseconds: 20.0,
    cpuTimeMilliseconds: 10.0,
    peakPhysicalFootprintBytes: 1024,
    energyNanojoules: 0,
    diskReadBytes: 0,
    diskWrittenBytes: 0,
    minimumAvailableDiskBytes: 1024,
    maximumThermalState: 'nominal',
    powerSource: 'ac',
    lowPowerModeEnabled: false,
    workloads: [
      {
        workloadClass: 'maintenance',
        kind: 'searchIndex',
        operation: 'execute',
        outcome: 'completed',
        count: iterations,
        durationMilliseconds: {
          p50: 1.0,
          p95: 2.0,
          maximum: 3.0,
        },
      },
    ],
  };
}

function makeFragment(contract, identifier) {
  const evidence = {};
  for (const key of contract.scenarios[identifier].evidence) {
    evidence[key] = 'b'.repeat(64);
  }
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: 'apuntador-leak-observation',
    scenario: identifier,
    iterations: EXPECTED_ITERATIONS[identifier],
    leaksExitCode: 0,
    leakCount: 0,
    leakedBytes: 0,
    evidenceSHA256: evidence,
  };
}

function observeIndexing(contract, root, {logText = null, exitCode = 0, iterations = 10} = {}) {
  const fileName = iterations === 10 ? 'indexing-1.json' : 'indexing-forged-1.json';
  const resource = writeTempJson(root, fileName, resourceSample(iterations));
  const log = writeTempLog(root, logText ?? 'bench-indexing: resource sample complete\n');
  return observeRun(contract, {
    scenarioId: 'semantic-indexing',
    logPath: log,
    evidence: {resource},
    exitCode,
    commit: COMMIT,
    build: BUILD,
  });
}

function countOccurrences(haystack, needle) {
  let count = 0;
  let position = 0;
  while (true) {
    const found = haystack.indexOf(needle, position);
    if (found === -1) {
      return count;
    }
    count += 1;
    position = found + needle.length;
  }
}

test('contract is exact and content free', () => {
  const contract = loadContract();
  assert.deepEqual(contract.orderedScenarioIDs, [...EXPECTED_SCENARIOS]);
  assert.deepEqual(contract.policies, EXPECTED_POLICIES);
  const actualIterations = Object.fromEntries(
    Object.entries(contract.scenarios).map(([identifier, scenario]) => [
      identifier,
      scenario.iterations,
    ]),
  );
  assert.deepEqual(actualIterations, EXPECTED_ITERATIONS);
  assert.equal(contract.maximumLeaks, 0);
  assert.equal(contract.maximumLeakedBytes, 0);
});

test('observe accepts completed zero-leak indexing', () => {
  const contract = loadContract();
  withTempRoot((root) => {
    const fragment = observeIndexing(contract, root);
    assert.equal(fragment.scenario, 'semantic-indexing');
    assert.equal(fragment.leakCount, 0);
    assert.match(fragment.evidenceSHA256.resource, /^[0-9a-f]{64}$/);
  });
});

test('observe rejects forged repeated workload count', () => {
  const contract = loadContract();
  withTempRoot((root) => {
    assert.throws(
      () => observeIndexing(contract, root, {iterations: 9}),
      (error) =>
        error instanceof ApuntadorLeakBaselineError
        && /resource workload count must be 10/.test(error.message),
    );
  });
});

test('observe rejects nonzero exit', () => {
  const contract = loadContract();
  withTempRoot((root) => {
    assert.throws(
      () => observeIndexing(contract, root, {exitCode: 1}),
      (error) =>
        error instanceof ApuntadorLeakBaselineError && /reported leaks/.test(error.message),
    );
  });
});

test('observe rejects fatal tool output even with zero exit', () => {
  const contract = loadContract();
  withTempRoot((root) => {
    assert.throws(
      () =>
        observeIndexing(contract, root, {
          logText:
            'bench-indexing: resource sample complete\n'
            + "leaks[1]: [fatal] Couldn't get task port\n",
        }),
      (error) =>
        error instanceof ApuntadorLeakBaselineError && /fatal process\/tool/.test(error.message),
    );
  });
});

test('observe rejects reported leak', () => {
  const contract = loadContract();
  withTempRoot((root) => {
    assert.throws(
      () =>
        observeIndexing(contract, root, {
          logText:
            'bench-indexing: resource sample complete\n'
            + 'Process 1: 1 leak for 16384 total leaked bytes.\n',
        }),
      (error) =>
        error instanceof ApuntadorLeakBaselineError
        && /nonzero leaked memory/.test(error.message),
    );
  });
});

test('observe rejects missing completion marker', () => {
  const contract = loadContract();
  withTempRoot((root) => {
    assert.throws(
      () => observeIndexing(contract, root, {logText: 'process exited\n'}),
      (error) =>
        error instanceof ApuntadorLeakBaselineError && /completion marker/.test(error.message),
    );
  });
});

test('observe rejects symlinked evidence', () => {
  const contract = loadContract();
  withTempRoot((root) => {
    const target = writeTempJson(root, 'target.json', resourceSample());
    const link = join(root, 'indexing-1.json');
    symlinkSync(target, link);
    const log = writeTempLog(root, 'bench-indexing: resource sample complete\n');
    assert.throws(
      () =>
        observeRun(contract, {
          scenarioId: 'semantic-indexing',
          logPath: log,
          evidence: {resource: link},
          exitCode: 0,
          commit: COMMIT,
          build: BUILD,
        }),
      ApuntadorLeakBaselineError,
    );
  });
});

test('live-assist evidence must match contract iterations', () => {
  withTempRoot((root) => {
    const evidence = writeTempJson(root, 'live-assist.json', {});
    const observation = {
      run: {
        commit: COMMIT,
        build: BUILD,
        sourceState: 'clean',
      },
      adapter: {class: 'released-prefilter'},
      resources: {
        iterations: EXPECTED_ITERATIONS['live-assist-released'] - 1,
      },
    };
    const fakeLiveAssist = {
      ...liveAssistValidation,
      validateObservations: () => observation,
    };
    assert.throws(
      () =>
        validateLiveAssistEvidence(evidence, {
          adapter: 'released-prefilter',
          commit: COMMIT,
          build: BUILD,
          expectedIterations: EXPECTED_ITERATIONS['live-assist-released'],
          liveAssist: fakeLiveAssist,
        }),
      (error) =>
        error instanceof ApuntadorLeakBaselineError
        && /iteration count does not match/.test(error.message),
    );
  });
});

test('live-assist validator failure is a closed domain error', () => {
  withTempRoot((root) => {
    const evidence = writeTempJson(root, 'live-assist-invalid.json', {});
    const fakeLiveAssist = {
      ...liveAssistValidation,
      validateObservations: () => {
        throw new liveAssistValidation.LiveAssistValidationError('malformed imported evidence');
      },
    };
    assert.throws(
      () =>
        validateLiveAssistEvidence(evidence, {
          adapter: 'released-prefilter',
          commit: COMMIT,
          build: BUILD,
          expectedIterations: EXPECTED_ITERATIONS['live-assist-released'],
          liveAssist: fakeLiveAssist,
        }),
      (error) =>
        error instanceof ApuntadorLeakBaselineError
        && /live-assist evidence is invalid/.test(error.message),
    );
  });
});

test('CLI reports malformed live-assist evidence without traceback', () => {
  withTempRoot((root) => {
    const evidence = writeTempJson(root, 'malformed-live-assist.json', {});
    const log = writeTempLog(root, 'live-assist-validation: observations written\n');
    const output = join(root, 'fragment.json');
    const chunks = [];
    const stderr = {
      write(chunk) {
        chunks.push(String(chunk));
      },
    };

    const result = main(
      [
        'observe',
        '--scenario',
        'live-assist-released',
        '--log',
        log,
        '--evidence',
        `observations=${evidence}`,
        '--exit-code',
        '0',
        '--commit',
        COMMIT,
        '--build',
        BUILD,
        '--output',
        output,
      ],
      {stderr},
    );

    const stderrText = chunks.join('');
    assert.equal(result, 1);
    assert.equal(
      stderrText,
      'apuntador leak baseline error: live-assist evidence is invalid\n',
    );
    assert.equal(stderrText.includes('Traceback'), false);
    assert.equal(existsSync(output), false);
  });
});

test('evidence digest failure is a closed domain error', () => {
  withTempRoot((root) => {
    assert.throws(
      () => fileSha256(join(root, 'missing-evidence.json')),
      (error) =>
        error instanceof ApuntadorLeakBaselineError
        && /leak evidence could not be hashed/.test(error.message),
    );
  });
});

test('assemble and validate exact four-scenario receipt', () => {
  const contract = loadContract();
  const fragments = EXPECTED_SCENARIOS.map((identifier) => makeFragment(contract, identifier));
  const receipt = assembleReceipt(contract, {
    version: '1.0.0',
    build: BUILD,
    commit: COMMIT,
    fragments,
    hostIdentityFn: () => ({...FAKE_HOST}),
    toolchainIdentityFn: () => ({...FAKE_TOOLCHAIN}),
  });
  const validated = validateReceipt(receipt, contract);
  assert.equal(validated.summary.scenarioCount, 4);
  assert.equal(validated.summary.leakCount, 0);
  assert.deepEqual(
    validated.scenarios.map((item) => item.iterations),
    [100, 100, 10, 10],
  );
  assert.deepEqual(
    validated.scenarios.map((item) => item.id),
    [...EXPECTED_SCENARIOS],
  );
});

test('receipt rejects nonzero leak even when state says pass', () => {
  const contract = loadContract();
  const fragments = EXPECTED_SCENARIOS.map((identifier) => makeFragment(contract, identifier));
  const receipt = assembleReceipt(contract, {
    version: '1.0.0',
    build: BUILD,
    commit: COMMIT,
    fragments,
    hostIdentityFn: () => ({...FAKE_HOST}),
    toolchainIdentityFn: () => ({...FAKE_TOOLCHAIN}),
  });
  receipt.scenarios[0].leakCount = 1;
  assert.throws(
    () => validateReceipt(receipt, contract),
    (error) =>
      error instanceof ApuntadorLeakBaselineError && /leakCount must be 0/.test(error.message),
  );
});

test('receipt rejects forged iteration count', () => {
  const contract = loadContract();
  const fragments = EXPECTED_SCENARIOS.map((identifier) => makeFragment(contract, identifier));
  const receipt = assembleReceipt(contract, {
    version: '1.0.0',
    build: BUILD,
    commit: COMMIT,
    fragments,
    hostIdentityFn: () => ({...FAKE_HOST}),
    toolchainIdentityFn: () => ({...FAKE_TOOLCHAIN}),
  });
  receipt.scenarios[0].iterations -= 1;
  assert.throws(
    () => validateReceipt(receipt, contract),
    (error) =>
      error instanceof ApuntadorLeakBaselineError
      && /iterations must be 100/.test(error.message),
  );
});

test('atomic writer uses owner-only permissions', () => {
  withTempRoot((root) => {
    const destination = join(root, 'private', 'receipt.json');
    writeJson(destination, {ok: true});
    assert.equal(statSync(destination).mode & 0o777, 0o600);
    assert.throws(
      () => writeJson(destination, {ok: true}),
      (error) =>
        error instanceof ApuntadorLeakBaselineError && /already exists/.test(error.message),
    );
  });
});

test('shell runner never touches installed release app', () => {
  const runner = readFileSync(join(ROOT, 'scripts', 'run-apuntador-leak-baseline.sh'), 'utf8');
  assert.ok(runner.includes('xcrun leaks -q --noContent --nostacks --atExit'));
  assert.ok(runner.includes('Portavoz Leak Bench.app'));
  assert.ok(runner.includes('portavoz-resource-bench.entitlements'));
  assert.match(runner, /^ASK_ITERATIONS=10$/m);
  assert.match(runner, /^INDEXING_ITERATIONS=10$/m);
  assert.ok(runner.includes('--bench-resource-iterations "$ASK_ITERATIONS"'));
  assert.ok(runner.includes('--bench-resource-iterations "$INDEXING_ITERATIONS"'));
  assert.ok(runner.includes('git status --porcelain --untracked-files=all'));
  const cleanup = runner.split('cleanup() {')[1].split('}\n')[0];
  assert.ok(cleanup.includes('terminate_probe_processes'));
  assert.equal(countOccurrences(runner, 'scripts/apuntador_leak_baseline.mjs observe'), 4);
  assert.equal(runner.includes('/Applications/Portavoz.app'), false);
  assert.equal(runner.includes('curl '), false);
  assert.equal(runner.includes('--fullContent'), false);
});

test('loadJson rejects duplicate keys and validateReceipt enforces timezone', () => {
  const contract = loadContract();
  withTempRoot((root) => {
    const dupPath = join(root, 'dup.json');
    writeFileSync(dupPath, '{"a": 1, "a": 2}\n', 'utf8');
    assert.throws(
      () => loadJson(dupPath, 'duplicate test'),
      (error) =>
        error instanceof ApuntadorLeakBaselineError && /duplicate key: a/.test(error.message),
    );
  });
  const fragments = EXPECTED_SCENARIOS.map((identifier) => makeFragment(contract, identifier));
  const receipt = assembleReceipt(contract, {
    version: '1.0.0',
    build: BUILD,
    commit: COMMIT,
    fragments,
    hostIdentityFn: () => ({...FAKE_HOST}),
    toolchainIdentityFn: () => ({...FAKE_TOOLCHAIN}),
  });
  receipt.collectedAt = '2026-08-30T12:00:00';
  assert.throws(
    () => validateReceipt(receipt, contract),
    (error) =>
      error instanceof ApuntadorLeakBaselineError && /has no timezone/.test(error.message),
  );
});

test('hostIdentity and toolchainIdentity parse command output via DI', () => {
  const host = hostIdentity({
    architecture: 'arm64',
    runCommand: (cmd, args) => {
      assert.equal(cmd, 'sw_vers');
      return args[0] === '-productVersion' ? '26.5.2\n' : '25F84\n';
    },
  });
  assert.deepEqual(host, FAKE_HOST);

  const toolchain = toolchainIdentity({
    runCommand: (cmd, args) => {
      assert.equal(cmd, 'xcodebuild');
      assert.deepEqual(args, ['-version']);
      return 'Xcode 26.6\nBuild version 17F113\n';
    },
  });
  assert.deepEqual(toolchain, FAKE_TOOLCHAIN);
});

test('cli runs main when started through a symlinked scripts path', () => {
  const directory = mkdtempSync(join(tmpdir(), 'apuntador-entry-'));
  try {
    const linked = join(directory, 'scripts');
    symlinkSync(join(ROOT, 'scripts'), linked);
    const result = spawnSync(process.execPath, [join(linked, 'apuntador_leak_baseline.mjs'), 'bogus'], {
      encoding: 'utf8',
    });
    assert.equal(result.status, 2);
    assert.match(result.stderr, /unknown command: bogus/);
  } finally {
    rmSync(directory, {recursive: true, force: true});
  }
});

test('loadJson rejects a UTF-8 byte order mark like the Python harness', () => {
  const directory = mkdtempSync(join(tmpdir(), 'apuntador-bom-'));
  try {
    const path = join(directory, 'receipt.json');
    writeFileSync(path, '\ufeff{"schemaVersion": 3}');
    assert.throws(
      () => loadJson(path, 'receipt'),
      (error) => error instanceof ApuntadorLeakBaselineError && /not valid UTF-8 JSON/.test(error.message),
    );
  } finally {
    rmSync(directory, {recursive: true, force: true});
  }
});
