import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {delimiter, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  ArgumentError,
  BLOCKING,
  CACHE_VERSION,
  GitHub,
  HeadAttempt,
  INFRASTRUCTURE_STEP,
  NOT_BLOCKING,
  RERUN_REFUSED_STEP,
  ReportError,
  RunAttempt,
  SUMMARY_LIMIT,
  UI_LANE_FAILED_STEP,
  UI_RECEIPTS_STEP,
  WORKERS,
  WORKFLOW_FILES,
  attemptRow,
  buildLogDigest,
  collect,
  declaredTimeouts,
  distribution,
  gateLogDigest,
  headRows,
  latestHeads,
  parseTime,
  pastTime,
  renderMarkdown,
  scopeLogDigest,
  summarize,
  wasSuperseded,
} from './ci_time_history.mjs';

const SCRIPT = fileURLToPath(new URL('./ci_time_history.mjs', import.meta.url));
const SHA = 'a'.repeat(40);
let nextJobId = 1_000;

const PRODUCT_STEPS = new Set([
  'Repository, evidence, and CI policy contracts',
  'Release performance ledger rules',
  'Legacy tooling contracts',
  'Select the Swift test scope',
  'Select the iOS lane',
  'Current-SDK build and selected test suite',
  'Compile transport-neutral iOS 26 surface',
  'Verify iOS default-traits xcodebuild (no MLX)',
  'Strict SwiftLint 0.65.0 from checksum-pinned official archive',
  'Validate the selector catalog',
  'Select UI evidence',
  'Verify interruption safety at the shared callback',
  'Build the UI host and runner once',
  'Fit the selection to what remains of the job',
  'Run functional UI evidence',
  'Classify functional evidence and hosted runtime drift',
  'Require every lane the selection asked for',
  'Fail the lane when its evidence is not complete',
]);

function job(
  name,
  created,
  started,
  completed,
  {conclusion = 'success', jobId = null, runner = 'macos-26', steps = []} = {},
) {
  return {
    id: jobId !== null ? jobId : nextJobId++,
    name,
    conclusion,
    created_at: `2026-11-02T${created}Z`,
    started_at: `2026-11-02T${started}Z`,
    completed_at: `2026-11-02T${completed}Z`,
    runner_name: runner ? 'GitHub Actions 1' : null,
    labels: runner ? [runner] : [],
    steps: steps.map(([step, result]) => ({name: step, conclusion: result})),
  };
}

function head(
  jobs,
  {event = 'pull_request', number = 1, start = '10:00:00', workflow = 'ci.yml', conclusion = 'success'} = {},
) {
  const run = {id: 1, created_at: `2026-11-02T${start}Z`};
  const attempt = {
    run_started_at: `2026-11-02T${start}Z`,
    conclusion,
    updated_at: '2026-11-02T10:20:00Z',
  };
  return new HeadAttempt(event, SHA, 'feature', number, [new RunAttempt(workflow, run, attempt, jobs)]);
}

function row(
  jobs,
  {changes = null, build = null, superseded = false, timeouts = {}, advisory = false, capacity = false, ...rest} = {},
) {
  return attemptRow(head(jobs, rest), {
    changes: changes ?? {files: ['Sources/X/a.swift'], xcode_pin: false},
    build,
    scope: null,
    timeouts,
    superseded,
    advisory,
    capacity,
  });
}

// Percentiles

test('nearest rank returns observed samples and handles empty inputs', () => {
  assert.deepEqual(
    distribution(Array.from({length: 20}, (_, i) => i + 1)),
    {n: 20, p50: 10, p90: 18, p95: 19, max: 20},
  );
  assert.equal(distribution([7]).p95, 7);
  assert.equal(distribution([3, 1, 2]).p50, 2);
  assert.deepEqual(distribution([null, 5, null]), {n: 1, p50: 5, p90: 5, p95: 5, max: 5});
  assert.equal(distribution([null]), null);
  assert.equal(distribution([]), null);
});

// Attempt metrics

test('execution is longest blocking job and total includes queue', () => {
  const result = row([
    job('repository-hygiene', '10:00:00', '10:00:05', '10:01:35', {runner: 'ubuntu-latest'}),
    job('build-and-test', '10:01:35', '10:06:35', '10:15:35'),
    job('lint', '10:01:35', '10:01:40', '10:02:05', {runner: 'ubuntu-latest'}),
  ]);
  assert.equal(result.t_execution_s, 540);
  assert.equal(result.longest_job, 'build-and-test');
  assert.equal(result.t_total_s, 935);
  assert.deepEqual(result.critical_path, ['repository-hygiene', 'build-and-test']);
  assert.equal(summarize([result]).pull_request.queue.macos.max, 300);
});

test('critical path never crosses workflows', () => {
  const first = head([
    job('repository-hygiene', '10:00:00', '10:00:00', '10:01:00', {runner: 'ubuntu-latest'}),
    job('build-and-test', '10:01:00', '10:01:00', '10:05:00'),
  ]);
  first.runs.push(
    new RunAttempt('ui-tests.yml', first.runs[0].run, first.runs[0].attempt, [
      job('scope', '10:00:00', '10:00:00', '10:01:00', {runner: 'ubuntu-latest'}),
      job('ui-test-gate', '10:02:00', '10:02:00', '10:03:00', {runner: 'ubuntu-latest'}),
    ]),
  );
  const result = attemptRow(first, {changes: {files: [], xcode_pin: false}});
  assert.deepEqual(result.critical_path, ['repository-hygiene', 'build-and-test']);
});

test('blocking set, matrix base names, reruns, and runnerless jobs behave accurately', () => {
  const nonBlocking = row([
    job('build-and-test', '10:00:00', '10:00:00', '10:05:00'),
    job('verification-anchor', '10:00:00', '10:00:00', '10:20:00'),
  ]);
  assert.equal(nonBlocking.t_execution_s, 300);
  assert.equal(nonBlocking.t_total_s, 300);

  const iosPr = row([
    job('build-and-test', '10:00:00', '10:00:00', '10:05:00'),
    job('ios-portability', '10:00:00', '10:00:00', '10:08:00'),
  ]);
  assert.equal(iosPr.t_execution_s, 480);

  const iosPush = row(
    [
      job('build-and-test', '10:00:00', '10:00:00', '10:05:00'),
      job('ios-portability', '10:00:00', '10:00:00', '10:08:00'),
    ],
    {event: 'push'},
  );
  assert.equal(iosPush.t_execution_s, 480);

  const matrix = row([job('scoped-ui-tests (en)', '10:00:00', '10:00:00', '10:40:00')]);
  assert.equal(matrix.t_execution_s, 2400);

  const rerun = row(
    [
      job('build-and-test', '09:00:00', '09:00:00', '09:30:00'),
      job('lint', '10:00:00', '10:00:00', '10:01:00', {runner: 'ubuntu-latest'}),
    ],
    {number: 2},
  );
  assert.equal(rerun.t_execution_s, 60);
  assert.equal(rerun.t_total_s, 60);
  assert.equal(rerun.jobs.find(e => e.name === 'build-and-test').carried, true);

  const runnerless = row([
    job('build-and-test', '10:00:00', '10:00:00', '10:10:00', {conclusion: 'cancelled', runner: null}),
  ]);
  assert.equal(runnerless.t_execution_s, null);
  assert.deepEqual(summarize([runnerless]).pull_request.queue, {});
});

// Superseded

test('superseded logic matches pull request timing boundaries', () => {
  const jobs = [job('build-and-test', '10:00:00', '10:00:00', '10:20:00')];
  const check = (...times) => wasSuperseded(head(jobs), times.map(t => `2026-11-02T${t}Z`));
  assert.equal(check('10:10:00'), true);
  assert.equal(check('10:00:00'), false);
  assert.equal(check('10:25:00'), false);
  assert.equal(check('09:00:00'), false);
  assert.equal(check(), false);
  assert.equal(wasSuperseded(head(jobs, {event: 'push'}), ['2026-11-02T10:10:00Z']), false);

  const empty = head([], {conclusion: 'cancelled'});
  assert.equal(wasSuperseded(empty, ['2026-11-02T10:10:00Z']), true);
  assert.equal(wasSuperseded(empty, ['2026-11-02T10:30:00Z']), false);
});

// Outcomes

test('outcome classification distinguishes passed, product, infrastructure, rerun-refused, timeout, and capacity', () => {
  const outcome = (jobs, opts = {}) => row(jobs, opts).outcome;

  assert.equal(
    outcome([
      job('build-and-test', '10:00:00', '10:00:00', '10:05:00'),
      job('interruption-controls', '10:00:00', '10:00:00', '10:00:00', {conclusion: 'skipped', runner: null}),
    ]),
    'passed',
  );
  assert.equal(
    outcome([
      job('build-and-test', '10:00:00', '10:00:00', '10:05:00', {
        conclusion: 'failure',
        steps: [['Current-SDK build and selected test suite', 'failure']],
      }),
    ]),
    'product',
  );
  for (const step of [
    'Set up job',
    'Run actions/checkout@3d3c',
    'Restore compatible Swift build state',
    'Verify fixed Tahoe toolchain',
  ]) {
    assert.equal(
      outcome([
        job('build-and-test', '10:00:00', '10:00:00', '10:05:00', {
          conclusion: 'failure',
          steps: [[step, 'failure']],
        }),
      ]),
      'infrastructure',
    );
  }
  assert.equal(
    outcome([job('build-and-test', '10:00:00', '10:00:00', '10:05:00', {conclusion: 'failure'})]),
    'infrastructure',
  );

  const passedGate = row([
    job('scope', '10:00:00', '10:00:00', '10:01:00', {runner: 'ubuntu-latest'}),
    job('build-and-test', '10:01:00', '10:01:00', '10:05:00'),
    job('gate', '10:05:00', '10:05:00', '10:05:10', {runner: 'ubuntu-latest'}),
  ]);
  assert.equal(passedGate.outcome, 'passed');
  assert.equal(passedGate.critical_path.at(-1), 'gate');

  assert.equal(
    outcome(
      [
        job('ui-test-gate', '10:00:00', '10:00:00', '10:00:10', {
          conclusion: 'failure',
          steps: [[RERUN_REFUSED_STEP, 'failure']],
        }),
      ],
      {number: 2},
    ),
    'rerun-refused',
  );

  const atLimit = [job('build-and-test', '10:00:00', '10:00:00', '10:30:00', {conclusion: 'cancelled'})];
  assert.equal(outcome(atLimit, {timeouts: {'build-and-test': 30}}), 'timeout');
  assert.equal(outcome(atLimit, {timeouts: {'build-and-test': 30}, superseded: true}), 'superseded');

  const uiFailed = [
    job('ui-tests', '10:00:00', '10:00:00', '10:05:00', {
      conclusion: 'failure',
      steps: [[UI_LANE_FAILED_STEP, 'failure']],
    }),
    job('gate', '10:05:00', '10:05:00', '10:05:10', {
      conclusion: 'failure',
      steps: [['Require every lane the selection asked for', 'failure']],
    }),
  ];
  assert.equal(outcome(uiFailed, {advisory: true}), 'infrastructure');
  assert.equal(outcome(uiFailed), 'product');

  assert.equal(
    outcome([
      job('gate', '10:05:00', '10:05:00', '10:05:10', {
        conclusion: 'failure',
        steps: [
          [UI_RECEIPTS_STEP, 'failure'],
          ['Require every lane the selection asked for', 'failure'],
        ],
      }),
    ]),
    'infrastructure',
  );

  const gateOnCancel = [
    job('scoped-ui-tests (en)', '10:00:00', '10:00:00', '10:05:00', {conclusion: 'cancelled'}),
    job('ui-test-gate', '10:05:00', '10:05:00', '10:05:10', {
      conclusion: 'failure',
      steps: [['Require selected evidence and allow an honest no-UI skip', 'failure']],
    }),
  ];
  assert.equal(outcome(gateOnCancel, {superseded: true}), 'superseded');
  assert.equal(outcome(gateOnCancel), 'cancelled');

  assert.equal(
    outcome([job('build-and-test', '10:00:00', '10:00:00', '10:05:00', {conclusion: 'timed_out'})]),
    'timeout',
  );
  assert.equal(outcome([], {conclusion: 'cancelled'}), 'cancelled');
  assert.equal(outcome([], {conclusion: 'cancelled', superseded: true}), 'superseded');

  const unacquired = [
    job('build-and-test', '10:00:00', '10:00:00', '10:19:15', {conclusion: 'cancelled'}),
  ];
  assert.equal(outcome(unacquired, {timeouts: {'build-and-test': 17}}), 'timeout');
  assert.equal(outcome(unacquired, {timeouts: {'build-and-test': 17}, capacity: true}), 'infrastructure');
  const sibling = [
    ...unacquired,
    job('ios-portability', '10:00:00', '10:00:00', '10:00:00', {conclusion: 'cancelled', runner: null}),
  ];
  const limits = {'build-and-test': 17, 'ios-portability': 20};
  assert.equal(outcome(sibling, {timeouts: limits, capacity: new Set(['ios-portability'])}), 'timeout');
  assert.equal(outcome(sibling, {timeouts: limits, capacity: new Set(['build-and-test'])}), 'infrastructure');

  assert.equal(outcome([job('ui-test-gate', '10:05:00', '10:05:00', '10:05:10')], {advisory: true}), 'infrastructure');
  assert.equal(
    outcome([
      job('build-and-test', '10:00:00', '10:00:00', '10:05:00', {
        conclusion: 'failure',
        steps: [['Current-SDK build and selected test suite', 'failure']],
      }),
      job('lint', '10:00:00', '10:00:00', '10:01:00', {conclusion: 'cancelled'}),
    ]),
    'product',
  );
});

test('a gate takes the cause of the need that failed', () => {
  const gate = job('ui-test-gate', '10:05:00', '10:05:00', '10:05:10', {
    conclusion: 'failure',
    steps: [['Require selected evidence and allow an honest no-UI skip', 'failure']],
  });
  for (const [step, expected] of [
    ['Install checksum-pinned XcodeGen 2.46.0', 'infrastructure'],
    ['Build selected UI products once', 'product'],
  ]) {
    const need = job('build-ui-products', '10:00:00', '10:00:00', '10:05:00', {
      conclusion: 'failure',
      steps: [[step, 'failure']],
    });
    assert.equal(row([need, gate]).outcome, expected, step);
  }
});

test('an early cancel is superseded only when a newer run exists', () => {
  const jobs = [job('build-and-test', '10:00:00', '10:00:00', '10:05:00', {conclusion: 'cancelled'})];
  const timeouts = {'build-and-test': 30};
  assert.equal(row(jobs, {timeouts, superseded: true}).outcome, 'superseded');
  assert.equal(row(jobs, {timeouts}).outcome, 'cancelled');
});

test('missing capacity outranks a newer run but not a reported timeout', () => {
  const untaken = [
    job('build-and-test', '10:00:00', '10:00:00', '10:00:00', {conclusion: 'cancelled', runner: null}),
  ];
  assert.equal(row(untaken, {capacity: true}).outcome, 'infrastructure');
  assert.equal(row(untaken, {capacity: true, superseded: true}).outcome, 'infrastructure');
  const timedOut = [job('build-and-test', '10:00:00', '10:00:00', '10:17:01', {conclusion: 'timed_out'})];
  assert.equal(row(timedOut, {capacity: true}).outcome, 'timeout');
  assert.equal(row([job('ui-test-gate', '10:05:00', '10:05:00', '10:05:10')]).outcome, 'passed');
});

test('the alert is never measured and never decides an outcome', () => {
  const lanes = [job('build-and-test', '10:00:00', '10:00:05', '10:08:00')];
  const alert = job('alert', '10:08:01', '10:08:05', '10:08:20', {conclusion: 'failure', runner: 'ubuntu-latest'});
  assert.equal(BLOCKING.push.has('alert'), false);
  const measured = row([...lanes, alert], {event: 'push'});
  assert.equal(measured.outcome, 'passed');
  assert.equal(measured.t_total_s, row(lanes, {event: 'push'}).t_total_s);
  assert.deepEqual(measured.critical_path, ['build-and-test']);
});

// Log digests

test('log digests classify cache states, compile times, Swift scopes, UI selectors, and gate advisories', () => {
  const STAMP = '2026-11-02T20:39:09.6185560Z ';
  for (const [line, expected] of [
    ['Cache hit for: swift-build-v2-x', 'exact'],
    ['Cache hit for restore-key: swift-build-v2-x', 'fallback'],
    ['Cache not found for input keys: swift-build-v2-x', 'miss'],
    ['  lookup-only: true', 'cold-policy'],
  ]) {
    assert.equal(buildLogDigest(`${STAMP}${line}\n`).cache, expected);
  }
  const echoed =
    `${STAMP}Cache hit for restore-key: k\n` +
    `${STAMP}\x1b[36;1m  echo "::warning::Cached Swift build state failed freshness verification; building cold."\x1b[0m\n`;
  assert.equal(buildLogDigest(echoed).cache, 'fallback');

  const rejected =
    `${STAMP}Cache hit for restore-key: k\n` +
    `${STAMP}##[warning]Cached Swift build state failed freshness verification; building cold.\n`;
  assert.equal(buildLogDigest(rejected).cache, 'rejected');

  assert.deepEqual(
    gateLogDigest(`${STAMP}##[warning]Known hosted UI infrastructure was unavailable; this head will not verify.\n`),
    {advisory: true},
  );
  assert.deepEqual(
    gateLogDigest(`${STAMP}echo "::warning::Known hosted UI infrastructure was unavailable"\n`),
    {advisory: false},
  );
  assert.deepEqual(
    gateLogDigest(`${STAMP}##[warning]en: automation-mode-timeout; functional evidence remains unverified\n`),
    {advisory: true},
  );

  assert.equal(buildLogDigest('nothing here\n').cache, 'unknown');

  const full = buildLogDigest(`${STAMP}  PORTAVOZ_SWIFT_TEST_SCOPE: \n${STAMP}Build complete! (144.94s)\n`);
  assert.equal(full.compile_s, 145);
  assert.equal(full.swift_scope, 'full');
  assert.equal(
    buildLogDigest(`${STAMP}  PORTAVOZ_SWIFT_TEST_SCOPE: ^PortavozTests\\.(A)/\n`).swift_scope,
    'contract-only',
  );
  assert.equal(
    buildLogDigest(`${STAMP}  PORTAVOZ_SWIFT_TEST_SCOPE: ^(PortavozAppTests\\.|PortavozKitTests\\.(A)/)\n`).swift_scope,
    'app-only',
  );

  const scope = scopeLogDigest(`${STAMP}  SUMMARY: ${'x'.repeat(500)}\n${STAMP}  TESTS: A/a B/b C/c\n`);
  assert.equal(scope.selectors, 3);
  assert.equal(scope.summary.length, SUMMARY_LIMIT);
  assert.equal(scopeLogDigest(`${STAMP}  TESTS: \n`).selectors, 0);
});

// Cohorts & Summaries

test('cohort and summary rules match SLO and acceptance contracts', () => {
  const cohortsOf = (files, {xcodePin = false, build = null, jobs = null, event = 'pull_request'} = {}) =>
    row(jobs ?? [job('build-and-test', '10:00:00', '10:00:00', '10:05:00')], {
      changes: {files, xcode_pin: xcodePin},
      build,
      event,
    }).cohorts;

  assert.ok(cohortsOf(['docs/GAPS.md', 'site/index.html']).includes('docs-only'));
  assert.ok(cohortsOf(['docs/GAPS.md', 'site/index.html']).includes('ordinary'));
  assert.equal(cohortsOf(['.github/workflows/ui-tests.yml', 'docs/a.md']).includes('docs-only'), false);
  assert.equal(cohortsOf(['scripts/ui_test_scope.mjs']).includes('docs-only'), false);
  assert.equal(cohortsOf([]).includes('docs-only'), false);
  assert.ok(cohortsOf(['Package.resolved']).includes('toolchain-deps'));
  assert.ok(cohortsOf(['Package.resolved']).includes('ordinary'));
  assert.equal(cohortsOf(['scripts/verify-ci-toolchain.sh']).includes('ordinary'), false);
  assert.equal(cohortsOf(['.github/workflows/ci.yml'], {xcodePin: true}).includes('ordinary'), false);
  assert.ok(cohortsOf(['Sources/PortavozCore/a.swift', 'Sources/portavoz-app/b.swift']).includes('core-change'));
  assert.ok(cohortsOf(['Sources/StorageKit/a.swift'], {build: {cache: 'miss'}}).includes('cache-miss'));
  assert.equal(
    cohortsOf(['Sources/StorageKit/a.swift'], {
      jobs: [job('interruption-controls', '10:00:00', '10:00:00', '10:10:00')],
    }).includes('ordinary'),
    false,
  );
  assert.ok(cohortsOf(null).includes('files-unknown'));
  assert.equal(cohortsOf(['Sources/StorageKit/a.swift'], {event: 'push'}).includes('ordinary'), false);

  const ordinary = minutes =>
    row([job('build-and-test', '10:00:00', '10:00:00', `10:${String(minutes).padStart(2, '0')}:00`)]);

  const cacheRows = [{cache: 'unknown'}, {cache: 'log-unavailable'}, null].map(build =>
    row([job('lint', '10:00:00', '10:00:00', '10:01:00')], {build}),
  );
  assert.deepEqual(summarize(cacheRows).pull_request.cache_states, {
    'log-unavailable': 1,
    'not-run': 1,
    unknown: 1,
  });

  const md = renderMarkdown({
    window: {repository: 'r', heads: 1, until: null},
    summary: summarize([ordinary(5), row([job('lint', '10:00:00', '10:00:00', '10:01:00')], {event: 'push'})]),
  });
  assert.equal(md.split('Acceptance window').length - 1, 1);

  const superseded = row([job('build-and-test', '10:00:00', '10:00:00', '10:02:00', {conclusion: 'cancelled'})], {
    superseded: true,
  });
  const s = summarize([ordinary(5), superseded]).pull_request;
  assert.equal(s.attempts, 2);
  assert.deepEqual(s.outcomes, {passed: 1, superseded: 1});
  assert.equal(s.overall.attempts, 1);

  assert.deepEqual(summarize([ordinary(5)]).pull_request.slo, {execution_met: true, total_met: true});
  assert.deepEqual(summarize([ordinary(11)]).pull_request.slo, {execution_met: false, total_met: true});
  assert.equal(summarize([ordinary(5)]).pull_request.acceptance.met, false);

  const emptyMd = renderMarkdown({
    window: {repository: 'r', heads: 1, until: null},
    summary: summarize([ordinary(5)]),
  });
  assert.ok(emptyMd.includes('| cache-miss | 0 | no evidence |'));
  assert.ok(emptyMd.includes('## push\n\nno evidence'));
});

test('distributions keep timeouts and the SLO leaves out an Xcode pin', () => {
  const lasting = (end, opts = {}, options = {}) =>
    row([job('build-and-test', '10:00:00', '10:00:00', end, opts)], options);
  const two = summarize([lasting('10:05:00'), lasting('10:07:00')]).pull_request;
  assert.deepEqual(two.jobs['build-and-test'], {n: 2, p50: 300, p90: 420, p95: 420, max: 420});

  const timedOut = lasting('10:30:00', {conclusion: 'cancelled'}, {timeouts: {'build-and-test': 30}});
  assert.equal(summarize([lasting('10:05:00'), timedOut]).pull_request.overall.t_execution.max, 1800);

  const pin = lasting('10:50:00', {}, {changes: {files: ['.github/workflows/ci.yml'], xcode_pin: true}});
  assert.deepEqual(summarize([pin]).pull_request.slo, {execution_met: null, total_met: null});
  assert.equal(two.acceptance.ordinary_heads, 1);
});

// Collection

class FakeGitHub {
  constructor(runs, attempts, {pages = [], logs = {}, notes = {}} = {}) {
    this.runs = runs;
    this.attempts = attempts;
    this.pages = pages;
    this.logs = logs;
    this.notes = notes;
  }
  async headRuns() {
    return this.runs;
  }
  async attempt(run, number) {
    return this.attempts.get(`${run.id}:${number}`);
  }
  async annotations(jobId) {
    return this.notes[jobId] ?? [];
  }
  async changes() {
    return {files: ['Sources/StorageKit/a.swift'], xcode_pin: false};
  }
  async cached(_name, produce) {
    return produce();
  }
  async log(jobId) {
    return this.logs[jobId] ?? null;
  }
  async workflowRuns(_wf, _ev, page) {
    return page <= this.pages.length ? this.pages[page - 1] : [];
  }
}

function runEntry(runId, workflow, created, {attempts = 1, status = 'completed', event = 'pull_request', sha = SHA} = {}) {
  return {
    id: runId,
    path: `.github/workflows/${workflow}`,
    event,
    status,
    head_sha: sha,
    head_branch: 'feature',
    run_attempt: attempts,
    created_at: `2026-11-02T${created}Z`,
  };
}

function attemptData(started, jobs = null) {
  return {
    attempt: {run_started_at: `2026-11-02T${started}Z`, conclusion: 'success'},
    jobs: jobs ?? [job('lint', started, started, started, {runner: 'ubuntu-latest'})],
  };
}

test('collection respects in-flight heads, --until pinning, reruns, gate advisories, and retired timeouts', async () => {
  const HEAD = {head_sha: SHA, head_branch: 'feature'};

  const inFlight = new FakeGitHub(
    [runEntry(1, 'ci.yml', '10:00:00'), runEntry(2, 'ui-tests.yml', '10:00:00', {status: 'in_progress'})],
    new Map([['1:1', attemptData('10:00:00')]]),
  );
  assert.deepEqual(await headRows(inFlight, 'pull_request', HEAD, {}, {}, null), []);

  const pinnedClient = new FakeGitHub(
    [runEntry(1, 'ci.yml', '10:00:00', {attempts: 2}), runEntry(2, 'ui-tests.yml', '12:00:00')],
    new Map([
      ['1:1', attemptData('10:00:00')],
      ['1:2', attemptData('12:00:00')],
      ['2:1', attemptData('12:00:00')],
    ]),
  );
  const pinned = await headRows(pinnedClient, 'pull_request', HEAD, {}, {}, '2026-11-02T11:00:00Z');
  assert.deepEqual(pinned.map(r => r.attempt), [1]);
  assert.deepEqual(pinned[0].runs.map(r => r.workflow), ['ci.yml']);
  assert.deepEqual((await headRows(pinnedClient, 'pull_request', HEAD, {}, {}, null)).map(r => r.attempt), [1, 2]);

  const page = [runEntry(2, 'ci.yml', '12:00:00', {sha: 'b'.repeat(40)}), runEntry(1, 'ci.yml', '10:00:00')];
  const [heads, branchRuns] = await latestHeads(
    new FakeGitHub([], new Map(), {pages: [page]}),
    'pull_request',
    50,
    '2026-11-02T11:00:00Z',
  );
  assert.deepEqual(heads.map(h => h.head_sha), [SHA]);
  assert.ok(branchRuns.feature.includes('2026-11-02T12:00:00Z'));

  const retired = job('build-ui-products', '10:00:00', '10:00:00', '10:30:00', {conclusion: 'cancelled'});
  const retiredClient = new FakeGitHub(
    [runEntry(1, 'ci.yml', '10:00:00')],
    new Map([['1:1', attemptData('10:00:00', [retired])]]),
    {pages: [[runEntry(1, 'ci.yml', '10:00:00')]]},
  );
  const collected = await collect(retiredClient, 1, null);
  assert.deepEqual([...new Set(collected.map(r => r.outcome))], ['timeout']);

  const unacquired = job('build-and-test', '10:00:00', '10:00:00', '10:19:15', {
    conclusion: 'cancelled',
    jobId: 11,
  });
  const capClient = new FakeGitHub(
    [runEntry(1, 'ci.yml', '10:00:00')],
    new Map([['1:1', attemptData('10:00:00', [unacquired])]]),
    {notes: {11: ['The job was not acquired by Runner of type hosted even after multiple attempts']}},
  );
  assert.equal(
    (await headRows(capClient, 'pull_request', HEAD, {}, declaredTimeouts(), null))[0].outcome,
    'infrastructure',
  );
});

const HEAD = {head_sha: SHA, head_branch: 'feature'};
const rowsOf = client => headRows(client, 'pull_request', HEAD, {}, {}, null);

test('every run of a head keeps its attempts', async () => {
  const rows = await rowsOf(
    new FakeGitHub(
      [runEntry(2, 'ci.yml', '11:00:00'), runEntry(1, 'ci.yml', '10:00:00', {attempts: 2})],
      new Map([
        ['1:1', attemptData('10:00:00')],
        ['1:2', attemptData('10:30:00')],
        ['2:1', attemptData('11:00:00')],
      ]),
    ),
  );
  assert.deepEqual(rows.map(r => r.attempt), [1, 2, 3]);
  assert.deepEqual(rows.map(r => r.runs[0].run_id), [1, 1, 2]);
  assert.deepEqual(rows.map(r => r.runs[0].run_attempt), [1, 2, 1]);
});

test('a rerun takes nothing from jobs it did not run', async () => {
  const reused = job('build-and-test', '09:00:00', '09:00:00', '09:30:00', {
    jobId: 7,
    steps: [['Current-SDK build and selected test suite', 'success']],
  });
  Object.assign(reused.steps[0], {started_at: '2026-11-02T09:01:00Z', completed_at: '2026-11-02T09:29:00Z'});
  const scope = job('scope', '09:00:00', '09:00:00', '09:01:00', {jobId: 8, runner: 'ubuntu-latest'});
  const lint = job('lint', '10:00:00', '10:00:00', '10:01:00', {runner: 'ubuntu-latest'});
  const [, rerun] = await rowsOf(
    new FakeGitHub(
      [runEntry(1, 'ci.yml', '09:00:00', {attempts: 2})],
      new Map([
        ['1:1', attemptData('09:00:00')],
        ['1:2', attemptData('10:00:00', [reused, scope, lint])],
      ]),
      {
        logs: {
          7:
            '2026-11-02T09:00:00.0Z Cache not found for input keys: k\n' +
            '2026-11-02T09:00:00.0Z Build complete! (100.0s)\n',
        },
      },
    ),
  );
  assert.deepEqual(
    [rerun.cache, rerun.compile_s, rerun.test_s, rerun.ui_selection],
    [null, null, null, null],
  );
  assert.equal(rerun.cohorts.includes('cache-miss'), false);
});

test('a hosted outage is read from the gate and not from the job following it', async () => {
  const warned = '2026-11-02T10:05:05.0Z ##[warning]';
  const accepted = new FakeGitHub(
    [runEntry(1, 'ui-tests.yml', '10:00:00')],
    new Map([
      [
        '1:1',
        attemptData('10:00:00', [
          job('scoped-ui-tests (en)', '10:00:00', '10:00:00', '10:05:00', {jobId: 10}),
          job('ui-test-gate', '10:05:00', '10:05:00', '10:05:10', {jobId: 9, runner: 'ubuntu-latest'}),
        ]),
      ],
    ]),
    {logs: {9: `${warned}Known hosted UI infrastructure was unavailable; no anchor.\n`}},
  );
  assert.equal((await rowsOf(accepted))[0].outcome, 'infrastructure');

  const failing = (name, start, end, jobId, step) =>
    job(name, start, start, end, {conclusion: 'failure', jobId, runner: 'ubuntu-latest', steps: [[step, 'failure']]});
  const followed = new FakeGitHub(
    [runEntry(1, 'ci.yml', '10:00:00')],
    new Map([
      [
        '1:1',
        attemptData('10:00:00', [
          failing('ui-tests', '10:00:00', '10:05:00', 10, UI_LANE_FAILED_STEP),
          failing('gate', '10:05:00', '10:05:10', 9, 'Require every lane the selection asked for'),
          failing('ui-test-gate', '10:05:10', '10:05:20', 8, 'Follow the gate'),
        ]),
      ],
    ]),
    {logs: {9: `${warned}en: automation-mode-timeout; functional evidence remains unverified\n`, 8: 'nothing\n'}},
  );
  assert.equal((await rowsOf(followed))[0].outcome, 'infrastructure');
});

test('an expired log is named instead of guessed', async () => {
  const jobs = [job('build-and-test', '10:00:00', '10:00:00', '10:05:00')];
  const client = new FakeGitHub([runEntry(1, 'ci.yml', '10:00:00')], new Map([['1:1', attemptData('10:00:00', jobs)]]));
  assert.equal((await rowsOf(client))[0].cache, 'log-unavailable');
});

test('a failed head stops the heads that have not started', async () => {
  const page = Array.from({length: 30}, (_, i) => runEntry(i, 'ci.yml', '10:00:00', {sha: `head-${i}`}));
  const client = new FakeGitHub([], new Map(), {pages: [page]});
  let started = 0;
  client.headRuns = async sha => {
    started += 1;
    if (sha === 'head-0') throw new ReportError('outage');
    await new Promise(done => setImmediate(done));
    return [];
  };
  await assert.rejects(() => collect(client, 30, null), /outage/);
  await new Promise(done => setTimeout(done, 50));
  assert.equal(started, WORKERS);
});

// Client retries, caching, and CLI arguments

test('GitHub client distinguishes 404 from outages, retries 4 times, and caches atomically', async () => {
  let calls = 0;
  let nextResult = {status: 1, stdout: '', stderr: 'gh: HTTP 404'};
  const client = new GitHub('o/r', null, {
    runGh: async () => {
      calls += 1;
      return nextResult;
    },
    sleep: async () => {},
  });

  assert.equal(await client.log(1), null);
  nextResult = {status: 1, stdout: '', stderr: 'gh: HTTP 502'};
  await assert.rejects(() => client.log(1), ReportError);
  await assert.rejects(() => client._changes('push', SHA, 'main'), ReportError);

  nextResult = {status: 1, stdout: '', stderr: 'gh: HTTP 404'};
  assert.deepEqual(await client._changes('push', SHA, 'main'), {files: null, xcode_pin: false});

  calls = 0;
  nextResult = {status: 1, stdout: '', stderr: 'gh: HTTP 502'};
  await assert.rejects(() => client.get('anything'), ReportError);
  assert.equal(calls, 4);

  calls = 0;
  nextResult = {status: 0, stdout: '{"jobs": [], "conclusion": "failure"}', stderr: ''};
  const runObj = {id: 5, run_attempt: 2, run_started_at: 't', updated_at: 'u', conclusion: 'success'};
  assert.equal((await client._attempt(runObj, 2)).attempt.conclusion, 'success');
  assert.equal(calls, 1);
  assert.equal((await client._attempt(runObj, 1)).attempt.conclusion, 'failure');
  assert.equal(calls, 3);

  const dir = mkdtempSync(join(tmpdir(), 'ci-time-history-cache-'));
  try {
    const failingCache = new GitHub('o/r', dir, {
      rename: () => {
        throw new Error('full');
      },
    });
    await assert.rejects(() => failingCache.cached('name', () => ({value: 1})), /full/);
    assert.deepEqual(readdirSync(dir), []);

    let version = CACHE_VERSION;
    const versioned = new GitHub('o/r', dir, {cacheVersion: () => version});
    assert.deepEqual(await versioned.cached('name', () => ({value: 1})), {value: 1});
    assert.deepEqual(await versioned.cached('name', () => ({value: 2})), {value: 1});
    version = CACHE_VERSION + 1;
    assert.deepEqual(await versioned.cached('name', () => ({value: 3})), {value: 3});
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('pastTime requires a past ISO timestamp with timezone', () => {
  assert.equal(pastTime('2026-11-02T21:00:00Z'), '2026-11-02T21:00:00Z');
  for (const value of ['2999-01-01T00:00:00Z', '2026-11-02', '2026-11-02T21:00:00', 'soon']) {
    assert.throws(() => pastTime(value), ArgumentError);
  }
  const expected = Date.UTC(2026, 10, 2, 21);
  for (const value of [
    '2026-11-02T21:00Z',
    '2026-11-02 21:00:00+00:00',
    '2026-11-02T21:00:00+0000',
    '2026-11-02T16:00:00-05:00',
    '2026-11-02T21:00:00.000Z',
  ]) {
    assert.equal(pastTime(value), value);
    assert.equal(parseTime(value).ms, expected, value);
  }
  for (const value of [
    '2026-02-30T00:00:00Z',
    '2026-13-01T00:00:00Z',
    '2026-11-02T25:00:00Z',
    '2026-11-02T21:60:00Z',
    '2026-11-02T21:00:00+25:00',
  ]) {
    assert.throws(() => pastTime(value), ArgumentError, value);
  }
});

test('CLI refuses a window without one finished head and writes no report', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ci-time-history-empty-'));
  try {
    writeFileSync(join(dir, 'gh'), '#!/bin/sh\necho \'{"workflow_runs": []}\'\n', {mode: 0o755});
    const full = join(dir, 'full.json');
    const compact = join(dir, 'summary.json');
    const empty = spawnSync(
      process.execPath,
      [SCRIPT, '--cache-dir', join(dir, 'cache'), '--json', full, '--summary-json', compact],
      {encoding: 'utf8', env: {...process.env, PATH: `${dir}${delimiter}${process.env.PATH}`}},
    );
    assert.equal(empty.status, 1);
    assert.match(empty.stderr, /no finished head/);
    assert.deepEqual([existsSync(full), existsSync(compact)], [false, false]);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI refuses a flag whose value is missing instead of taking the next flag', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ci-time-history-flag-'));
  try {
    writeFileSync(join(dir, 'gh'), '#!/bin/sh\necho \'{"workflow_runs": []}\'\n', {mode: 0o755});
    const result = spawnSync(process.execPath, [SCRIPT, '--cache-dir', 'cache', '--json', '--summary-json=s.json'], {
      cwd: dir,
      encoding: 'utf8',
      env: {...process.env, PATH: `${dir}${delimiter}${process.env.PATH}`},
    });
    assert.match(result.stderr, /missing value for --json\n/);
    assert.equal(result.status, 2);
    assert.deepEqual(readdirSync(dir), ['gh']);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

// Workflow contract & timeout parsing

test('workflow contract classifies every job and named step and parses per-event timeouts', () => {
  const timeouts = declaredTimeouts();
  const known = new Set([...BLOCKING.pull_request, ...NOT_BLOCKING]);
  for (const name of Object.keys(timeouts)) {
    assert.ok(known.has(name), `unclassified job ${name}`);
  }
  for (const name of NOT_BLOCKING) {
    assert.equal(BLOCKING.pull_request.has(name), false);
  }
  for (const name of BLOCKING.push) {
    assert.ok(name in timeouts, `missing push job ${name}`);
  }
  for (const name of ['repository-hygiene', 'lint', 'scope', 'build-and-test', 'gate', 'ui-tests']) {
    assert.ok(name in timeouts, `missing timeout for ${name}`);
  }
  assert.equal(timeouts['build-and-test'], 17);
  assert.equal(timeouts['ui-tests'], 14);
  assert.equal(declaredTimeouts(WORKFLOW_FILES, 'push')['build-and-test'], 30);
  assert.equal(declaredTimeouts(WORKFLOW_FILES, 'push')['ui-tests'], 14);

  const stepNames = new Set();
  for (const file of WORKFLOW_FILES) {
    const text = readFileSync(file, 'utf8');
    assert.ok(text.includes('- name: Current-SDK build'));
    assert.equal(text.includes(`- name: ${RERUN_REFUSED_STEP}`), false);
    for (const match of text.matchAll(/^\s+- name: (.*)$/gm)) {
      stepNames.add(match[1]);
    }
  }
  const unclassified = [...stepNames].filter(n => !INFRASTRUCTURE_STEP.test(n) && !PRODUCT_STEPS.has(n));
  assert.deepEqual(unclassified, []);
  const overlap = [...PRODUCT_STEPS].filter(n => INFRASTRUCTURE_STEP.test(n));
  assert.deepEqual(overlap, []);
  const stale = [...PRODUCT_STEPS].filter(n => !stepNames.has(n));
  assert.deepEqual(stale, []);

  const cancelled = [job('build-and-test', '10:00:00', '10:00:00', '10:16:30', {conclusion: 'cancelled'})];
  assert.equal(row(cancelled, {timeouts: declaredTimeouts(WORKFLOW_FILES, 'push')}).outcome, 'cancelled');
  assert.equal(row(cancelled, {timeouts: declaredTimeouts()}).outcome, 'timeout');

  const dir = mkdtempSync(join(tmpdir(), 'ci-time-timeouts-'));
  try {
    const wf = join(dir, 'ci.yml');
    writeFileSync(
      wf,
      "jobs:\n  build:\n    timeout-minutes: ${{ github.event_name != 'pull_request' && 30 || 17 }}\n",
      'utf8',
    );
    assert.deepEqual(declaredTimeouts([wf]), {build: 17});
    assert.deepEqual(declaredTimeouts([wf], 'push'), {build: 30});
    writeFileSync(
      wf,
      'jobs:\n  lint:\n    runs-on: x\n    timeout-minutes: 15\n    steps:\n' +
        '      - run: y\n        timeout-minutes: 2\n  other:\n    runs-on: x\n' +
        '  lane:\n    timeout-minutes: ${{ inputs.full_ui && 90 || 22 }}\n',
      'utf8',
    );
    assert.deepEqual(declaredTimeouts([wf]), {lint: 15, lane: 22});
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
