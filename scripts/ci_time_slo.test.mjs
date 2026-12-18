import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {attemptRow, buildLogDigest, collectRows, collectRowsWithRetry, DEFAULT_LIMITS, exemptFromChanges, ghCompare, issueAction, issueBody, parseLimit,
  sloArguments, summarize} from './ci_time_slo.mjs';

const sha = 'b'.repeat(40);
const run = {id: 9, head_sha: sha, repository: {full_name: 'owner/repo'}};
const at = minute => new Date(Date.UTC(2026, 10, 11, 12, minute)).toISOString().replace('.000Z', 'Z');
const job = (name, start, end, extra = {}) => ({id: start * 100 + end, name, run_attempt: 1, runner_id: 3,
  created_at: at(start), started_at: at(start), completed_at: at(end), ...extra});
const attempt = (jobs, extra = {}) => ({metadata: {run_attempt: 1, run_started_at: at(0), conclusion: 'success', ...extra}, jobs});
const changes = (files = ['Sources/x.swift'], workflowPatches = '') => ({files, workflowPatches});
const row = (jobs, options = {}) => attemptRow({run, attempt: attempt(jobs, options.metadata),
  changes: 'changes' in options ? options.changes : changes(), buildLog: options.buildLog ?? null,
  prRunStarts: options.prRunStarts ?? []});

test('execution is the longest fresh blocking job and total ends at the last blocking job', () => {
  const result = row([job('repository-hygiene', 0, 2), job('build-and-test', 1, 9, {created_at: at(0)}),
    job('gate', 9, 10), job('alert', 10, 30), job('meeting-review-comparison', 10, 40)]);
  assert.equal(result.execution, 8 * 60);
  assert.equal(result.total, 10 * 60);
  assert.equal(result.longestJob, 'build-and-test');
  assert.equal(result.macosQueue, 60);
  assert.equal(result.ordinary, true);
});

test('carried and runner-less jobs never set the attempt timing', () => {
  const result = row([job('build-and-test', 0, 50, {run_attempt: 0}), job('ui-tests', 0, 40, {runner_id: 0}),
    job('lint', 0, 1), job('gate', 1, 2)]);
  assert.equal(result.execution, 60);
  assert.equal(result.total, 120);
});

test('interruption controls and an Xcode pin leave the ordinary set; unknown files do not', () => {
  assert.equal(row([job('interruption', 0, 5), job('gate', 5, 6)]).ordinary, false);
  assert.equal(row([job('gate', 0, 1)], {changes: changes(['scripts/verify-ci-toolchain.sh'])}).ordinary, false);
  assert.equal(row([job('gate', 0, 1)], {changes: changes(['.github/workflows/ci.yml'], '+  X: /Applications/Xcode_27.1.app')}).ordinary, false);
  assert.equal(row([job('gate', 0, 1)], {changes: null}).ordinary, true);
  assert.equal(row([job('gate', 0, 1)], {changes: null}).filesKnown, false);
  assert.equal(exemptFromChanges(changes(['.github/workflows/ci.yml'], ' context Xcode_26.6')), false);
});

test('only a cancelled attempt with a newer run on its pull request is superseded', () => {
  const jobs = [job('build-and-test', 0, 6), job('gate', 6, 7)];
  assert.equal(row(jobs, {metadata: {conclusion: 'cancelled'}, prRunStarts: [at(0), at(5)]}).superseded, true);
  assert.equal(row(jobs, {metadata: {conclusion: 'cancelled'}, prRunStarts: [at(0), at(8)]}).superseded, false);
  assert.equal(row(jobs, {metadata: {conclusion: 'failure'}, prRunStarts: [at(5)]}).superseded, false);
  // A failure or timeout is the cause even when a newer run cancelled the rest.
  for (const conclusion of ['failure', 'timed_out']) {
    const broken = [job('lint', 0, 1, {conclusion}), job('build-and-test', 0, 25, {conclusion: 'cancelled'})];
    assert.equal(row(broken, {metadata: {conclusion: 'cancelled'}, prRunStarts: [at(20)]}).superseded, false, conclusion);
  }
  // A failed gate only follows the cancellation.
  assert.equal(row([job('build-and-test', 0, 6, {conclusion: 'cancelled'}), job('gate', 6, 7, {conclusion: 'failure'})],
    {metadata: {conclusion: 'cancelled'}, prRunStarts: [at(5)]}).superseded, true);
  // Cancelled before any job started: its own update time ends it.
  assert.equal(row([], {metadata: {conclusion: 'cancelled', updated_at: at(3)}, prRunStarts: [at(2)]}).superseded, true);
});

test('the build log names the cache state and the Swift coverage', () => {
  const log = lines => lines.map(text => `2026-11-11T12:00:00.0000000Z ${text}`).join('\n');
  assert.deepEqual(buildLogDigest(log(['Cache hit for: k', '  PORTAVOZ_SWIFT_TEST_SCOPE: '])), {cache: 'exact', coverage: 'full'});
  assert.deepEqual(buildLogDigest(log(['Cache hit for restore-key: k', '  PORTAVOZ_SWIFT_TEST_SCOPE: Tooling'])),
    {cache: 'fallback', coverage: 'contract-only'});
  assert.deepEqual(buildLogDigest(log(['Cache hit for: k',
    '  PORTAVOZ_SWIFT_TEST_SCOPE: ^(PortavozAppTests\\.|PortavozKitTests\\.(A)/)'])),
    {cache: 'exact', coverage: 'app-only'});
  assert.equal(buildLogDigest(log(['Cache not found for input keys: k'])).cache, 'miss');
  assert.equal(buildLogDigest(log(['Cache hit for: k', '##[warning]Cached Swift build state failed freshness verification'])).cache, 'rejected');
  // The workflow script is echoed without a timestamp; only the annotation counts.
  assert.equal(buildLogDigest('echo "::warning::Cached Swift build state failed freshness"').cache, 'unknown');
  assert.deepEqual(buildLogDigest(null), {cache: 'unknown', coverage: 'unknown'});
});

const measured = (execution, total, extra = {}) => ({head: `h${execution}-${total}`, execution, total, ordinary: true,
  superseded: false, filesKnown: true, macosQueue: 0, cache: 'fallback', coverage: 'full', url: 'u', longestJob: 'gate', ...extra});

test('a p95 equal to the limit passes and one second over breaches', () => {
  assert.equal(summarize([measured(600, 1200)]).executionBreached, false);
  assert.equal(summarize([measured(600, 1200)]).totalBreached, false);
  assert.equal(summarize([measured(601, 1200)]).executionBreached, true);
  assert.equal(summarize([measured(600, 1201)]).totalBreached, true);
});

test('exempt and superseded attempts stay out of the p95', () => {
  const rows = [measured(100, 200), measured(5000, 9000, {ordinary: false}), measured(4000, 8000, {superseded: true})];
  const summary = summarize(rows);
  assert.equal(summary.attempts, 1);
  assert.equal(summary.execution.p95, 100);
});

test('no measured ordinary attempt is unknown, never healthy', () => {
  assert.throws(() => summarize([]), /Only 0 measured/);
  assert.throws(() => summarize([measured(null, null)]), /Only 0 measured/);
  assert.throws(() => summarize([measured(100, 200, {ordinary: false})]), /Only 0 measured/);
  // One fast attempt among an unmeasured window must not close a real alarm.
  const window = [measured(100, 200), ...Array.from({length: 19}, (_, i) => measured(null, null, {head: `x${i}`}))];
  assert.throws(() => summarize(window, DEFAULT_LIMITS, {minimumHeads: 20}), /Only 1 measured ordinary attempts; 10 needed/);
  assert.equal(summarize(window.slice(0, 1), DEFAULT_LIMITS, {minimumHeads: 2}).attempts, 1);
});

test('missing measurements are counted, not erased', () => {
  const summary = summarize([measured(100, 200), measured(null, 300)]);
  assert.equal(summary.missing, 1);
  assert.equal(summary.execution.n, 1);
});

test('the issue opens, updates, closes or stays closed', () => {
  const over = summarize([measured(700, 100)]), within = summarize([measured(100, 100)]);
  assert.deepEqual(issueAction(over, null), {kind: 'create'});
  assert.deepEqual(issueAction(over, 4), {kind: 'edit', number: 4});
  assert.deepEqual(issueAction(within, 4), {kind: 'close', number: 4});
  assert.deepEqual(issueAction(within, null), {kind: 'none'});
  assert.match(issueBody(over, {headsRequested: 20, runUrl: 'r'}), /execution p95 11:40 > 10:00/);
  assert.match(issueBody(within, {headsRequested: 20, runUrl: 'r'}), /^Within the SLO/);
});

test('limits and arguments reject anything but plain positive integers', () => {
  for (const bad of ['0', '-1', '1e3', '600 ', '600;true', '9999999', 'abc']) {
    assert.throws(() => parseLimit(bad, 1), /Invalid limit/, bad);
  }
  assert.equal(parseLimit('', 600), 600);
  assert.equal(parseLimit(undefined, 600), 600);
  assert.equal(parseLimit('1', 600), 1);
  const ok = ['--repository', 'o/r', '--run-url', 'u'];
  assert.deepEqual(sloArguments(ok, {SLO_EXECUTION_SECONDS: '1'}).limits, {execution: 1, total: 1200});
  assert.throws(() => sloArguments(['--repository', 'o/r']), /Missing or invalid/);
  assert.throws(() => sloArguments(['--repository', '../r', '--run-url', 'u']), /Missing or invalid/);
  assert.throws(() => sloArguments([...ok, '--heads', '91']), /At most 90/);
  assert.throws(() => sloArguments([...ok, '--ref', 'x']), /Usage/);
  assert.throws(() => sloArguments(ok, {SLO_TOTAL_SECONDS: '$(id)'}), /Invalid limit/);
});

test('the compare read accepts only a plain ref and a full SHA', async () => {
  for (const [repository, ref, head] of [['o/r', 'a..b', sha], ['o/r', 'main', 'abc'], ['o/../r', 'main', sha],
    ['o/r', 'main;x', sha]]) {
    await assert.rejects(ghCompare(repository, ref, head), /Invalid compare identity/);
  }
});

test('the workflow reads metadata only, with the least permission and no injected input', () => {
  const workflow = readFileSync(new URL('../.github/workflows/ci-time-slo.yml', import.meta.url), 'utf8');
  assert.doesNotMatch(workflow, /pull_request|ref:|download-artifact|upload-artifact/);
  assert.match(workflow, /^permissions:\n  contents: read\n/m);
  assert.match(workflow, /    permissions:\n      actions: read\n      contents: read\n      issues: write\n    steps:/);
  assert.match(workflow, /persist-credentials: false/);
  const run = workflow.split('\n').filter(text => text.trim().startsWith('run:'));
  assert.equal(run.length, 1);
  assert.doesNotMatch(run[0], /\$\{\{/);
  assert.match(workflow, /SLO_EXECUTION_SECONDS: \$\{\{ inputs\.execution_limit_seconds \}\}/);
});

const inventoryRun = (runId, status = 'completed', prNumbers = [5]) => ({runId, status, prNumbers, createdAt: at(runId)});
const exactRun = (runId, conclusion = 'success') => ({run: {...run, id: runId, pull_requests: []},
  attempts: [attempt([job('build-and-test', runId, runId + 4), job('gate', runId + 4, runId + 5)], {conclusion})]});
const collector = (heads, calls = []) => ({get: async () => ({}), getText: async () => 'log', compare: async () => ({files: []}),
  inventoryOf: async (get, options) => { calls.push(options.limit); return {heads}; },
  readRun: async (get, identity) => exactRun(identity.runId)});

test('in-flight heads are skipped and the window still needs enough finished heads', async () => {
  const calls = [];
  const heads = [{headSha: 'c'.repeat(40), runs: [inventoryRun(1, 'in_progress')]},
    {headSha: 'd'.repeat(40), runs: [inventoryRun(2)]}, {headSha: 'e'.repeat(40), runs: [inventoryRun(3)]}];
  const rows = await collectRows(collector(heads, calls), {repository: 'o/r', heads: 2, cutoff: at(9)});
  assert.deepEqual(rows.map(row => row.runId), [2, 3]);
  assert.deepEqual(calls, [12]);
  await assert.rejects(collectRows(collector(heads), {repository: 'o/r', heads: 3, cutoff: at(9)}), /Only 2 finished heads of 3/);
});

test('a collection that keeps changing fails after three tries instead of reporting', async () => {
  let reads = 0;
  const failing = {...collector([]), inventoryOf: async () => { reads++; throw new Error('Head selection changed during collection'); }};
  await assert.rejects(collectRowsWithRetry(failing, {repository: 'o/r', heads: 1, cutoff: at(9)}, {wait: async () => {}}), /changed/);
  assert.equal(reads, 3);
  let flaky = 0;
  const recovering = {...collector([{headSha: 'f'.repeat(40), runs: [inventoryRun(4)]}]),
    inventoryOf: async () => { if (flaky++ === 0) throw new Error('drift'); return {heads: [{headSha: 'f'.repeat(40), runs: [inventoryRun(4)]}]}; }};
  assert.equal((await collectRowsWithRetry(recovering, {repository: 'o/r', heads: 1, cutoff: at(9)}, {wait: async () => {}})).length, 1);
});

test('only a missing base falls back to main; any other compare failure is unknown', async () => {
  const heads = [{headSha: 'a'.repeat(40), runs: [inventoryRun(6)]}];
  const stacked = {...collector(heads), readRun: async (get, identity) => {
    const evidence = exactRun(identity.runId);
    evidence.run.pull_requests = [{number: 7, head: {sha: identity.headSha}, base: {ref: 'split/30'}}];
    return evidence;
  }};
  const seen = [];
  const missing = {...stacked, compare: async (repository, ref) => {
    seen.push(ref);
    if (ref === 'split/30') throw new Error('gh: Not Found (HTTP 404)');
    return {files: [{filename: 'scripts/verify-ci-toolchain.sh'}]};
  }};
  const rows = await collectRows(missing, {repository: 'o/r', heads: 1, cutoff: at(9)});
  assert.deepEqual(seen, ['split/30', 'main']);
  assert.equal(rows[0].ordinary, false);
  const limited = {...stacked, compare: async () => { throw new Error('gh: API rate limit exceeded (HTTP 403)'); }};
  await assert.rejects(collectRows(limited, {repository: 'o/r', heads: 1, cutoff: at(9)}), /rate limit/);
});

test('a newer run of the same pull request supersedes; another pull request does not', async () => {
  const heads = [{headSha: 'a'.repeat(40), runs: [{...inventoryRun(1), prNumbers: [5]}]},
    {headSha: 'b'.repeat(40), runs: [{...inventoryRun(3), prNumbers: [6]}]},
    {headSha: 'c'.repeat(40), runs: [{...inventoryRun(4), prNumbers: [5]}]}];
  const cancelled = {...collector(heads), readRun: async (get, identity) => {
    const evidence = exactRun(identity.runId, identity.runId === 1 ? 'cancelled' : 'success');
    if (identity.runId === 1) evidence.attempts[0].jobs = [job('build-and-test', 1, 6, {conclusion: 'cancelled'})];
    return evidence;
  }};
  const rows = await collectRows(cancelled, {repository: 'o/r', heads: 3, cutoff: at(9)});
  assert.deepEqual(rows.map(entry => [entry.runId, entry.superseded]), [[1, true], [3, false], [4, false]]);
});

const collectMovedHead = async prOpenedAt => {
  const oldSha = 'a'.repeat(40);
  const newSha = 'b'.repeat(40);
  const pr = {number: 452, head: {sha: newSha, ref: 'feat/moved', repo: {id: 1}}, base: {ref: 'main'}};
  const oldRun = {
    id: 10, head_sha: oldSha, head_branch: 'feat/moved', head_repository: {id: 1},
    path: '.github/workflows/ci.yml', event: 'pull_request', status: 'completed', conclusion: 'cancelled',
    workflow_id: 42, repository: {full_name: 'o/r'}, run_attempt: 1,
    created_at: at(1), run_started_at: at(1), updated_at: at(2), pull_requests: [pr],
  };
  const newRun = {
    ...oldRun, id: 11, head_sha: newSha, conclusion: 'success',
    created_at: at(3), run_started_at: at(3), updated_at: at(6),
  };
  const jobsFor = (runId, headSha, conclusion) => [
    {id: runId * 10 + 1, run_id: runId, head_sha: headSha, run_attempt: 1, name: 'build-and-test', status: 'completed',
      conclusion, created_at: at(1), started_at: at(1), completed_at: at(4), runner_id: 1, steps: []},
    ...(conclusion === 'success' ? [{id: runId * 10 + 2, run_id: runId, head_sha: headSha, run_attempt: 1, name: 'gate',
      status: 'completed', conclusion: 'success', created_at: at(4), started_at: at(4), completed_at: at(5), runner_id: 1, steps: []}] : []),
  ];
  const get = async path => {
    if (path.endsWith('/pulls/452')) return {created_at: prOpenedAt};
    if (path.includes('head_sha=' + oldSha)) return {total_count: 1, workflow_runs: [oldRun]};
    if (path.includes('head_sha=' + newSha)) return {total_count: 1, workflow_runs: [newRun]};
    if (path.includes('/runs?')) return {total_count: 2, workflow_runs: [newRun, oldRun]};
    if (path.endsWith('/actions/runs/10') || path.endsWith('/runs/10/attempts/1')) return oldRun;
    if (path.endsWith('/actions/runs/11') || path.endsWith('/runs/11/attempts/1')) return newRun;
    if (path.includes('/runs/10/attempts/1/jobs')) return {total_count: 1, jobs: jobsFor(10, oldSha, 'cancelled')};
    if (path.includes('/runs/11/attempts/1/jobs')) return {total_count: 2, jobs: jobsFor(11, newSha, 'success')};
    throw new Error(`unexpected path: ${path}`);
  };
  return collectRows(
    {get, getText: async () => 'log', compare: async () => ({files: []})},
    {repository: 'o/r', heads: 2, cutoff: at(9)});
};

test('collectRows keeps an older run whose open PR moved to a newer head on the same branch', async () => {
  const rows = await collectMovedHead(at(0));
  assert.deepEqual(rows.map(entry => [entry.runId, entry.superseded]), [[11, false], [10, true]]);
});

test('collectRows refuses a moved PR link when the PR opened after the run', async () => {
  await assert.rejects(collectMovedHead(at(2)), /Invalid run PR association/);
});
