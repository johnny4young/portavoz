import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {
  HealthError,
  PUSH_JOBS,
  RED_PUSH_TITLE,
  STALE_TITLE,
  UNVERIFIED_TITLE,
  alert as runAlert,
  freshness,
  main,
  newestPushRun,
  newestVerifiedRun,
  pushAlert as runPushAlert,
  pushWatch,
  staleMessage,
  unverifiedJobs,
} from './ui_nightly_health.mjs';

const ROOT = new URL('../', import.meta.url);
const NOW = new Date('2026-11-02T12:00:00Z');
const RED_ISSUE = {number: 7, title: RED_PUSH_TITLE};

function createFakeGitHub({issues = [], runs = [], jobs = []} = {}) {
  const calls = [];
  const run = (...args) => {
    calls.push(args);
    if (args[0] === 'issue' && args[1] === 'list') {
      return JSON.stringify(issues);
    }
    if (args[0] === 'api') {
      return JSON.stringify({workflow_runs: runs, jobs});
    }
    return '';
  };
  run.calls = calls;
  run.writes = () => calls
    .filter(call => !(call[0] === 'issue' && call[1] === 'list') && call[0] !== 'api')
    .map(call => [call[0], call[1]]);
  return run;
}

const needs = results => Object.fromEntries(Object.entries(results).map(([job, result]) => [job, {result}]));

const runEntry = (overrides = {}) => ({
  created_at: '2026-11-02T11:00:00Z',
  html_url: 'https://example.test/9',
  event: 'schedule',
  head_repository: {full_name: 'o/r'},
  ...overrides,
});

const alert = (results, fake, ref = 'main') => runAlert(results, {
  ref,
  sha: 'abc',
  runUrl: 'https://example.test/1',
  run: fake,
});

const greenPushNeeds = () => needs(Object.fromEntries(PUSH_JOBS.map(job => [job, 'success'])));

const pushRun = (number, overrides = {}) => ({
  id: number * 10,
  run_number: number,
  event: 'push',
  status: 'completed',
  head_sha: 'abc',
  html_url: `https://example.test/${number}`,
  ...overrides,
});

const pushAlert = (results, fake, number = 5) => runPushAlert(results, {
  repository: 'o/r',
  assignee: 'owner',
  runNumber: number,
  sha: 'abc',
  runUrl: `https://example.test/${number}`,
  run: fake,
});

function pushJobs(changes = {}) {
  const results = {
    ...Object.fromEntries(PUSH_JOBS.map(job => [job, 'success'])),
    scope: 'skipped',
    alert: 'failure',
    ...changes,
  };
  return Object.entries(results).map(([name, conclusion]) => ({name, conclusion}));
}

function captureIO() {
  let out = '';
  let err = '';
  return {
    stdout: {write(chunk) { out += chunk; }},
    stderr: {write(chunk) { err += chunk; }},
    get out() { return out; },
    get err() { return err; },
  };
}

// --- AlertTests ---

test('a green night on main with no open issue writes nothing', () => {
  const fake = createFakeGitHub();
  const message = alert(needs({build: 'success', shard: 'success'}), fake);
  assert.equal(message, 'Every needed job succeeded.');
  assert.deepEqual(fake.writes(), []);
});

test('a green night on main closes the open unverified nightly issue', () => {
  const fake = createFakeGitHub({issues: [{number: 267, title: UNVERIFIED_TITLE}]});
  const message = alert(needs({build: 'success', shard: 'success'}), fake);
  assert.equal(message, 'Closed issue #267.');
  assert.deepEqual(fake.writes(), [['issue', 'close']]);
  const closeCall = fake.calls.at(-1);
  assert.equal(closeCall[2], '267');
  const comment = closeCall[closeCall.indexOf('--comment') + 1];
  assert.match(comment, /`main`/);
  assert.match(comment, /`abc`/);
  assert.match(comment, /https:\/\/example\.test\/1/);
});

test('a green manual dispatch off main does not close main nightly issue', () => {
  const fake = createFakeGitHub({issues: [{number: 267, title: UNVERIFIED_TITLE}]});
  const message = alert(needs({build: 'success', shard: 'success'}), fake, 'feat/branch');
  assert.equal(message, 'Every needed job succeeded.');
  assert.deepEqual(fake.calls, []);
});

test('a cancelled, failed, skipped or timed-out job opens an issue', () => {
  for (const result of ['failure', 'cancelled', 'skipped', 'timed_out']) {
    const fake = createFakeGitHub();
    alert(needs({build: result, shard: 'success'}), fake);
    assert.deepEqual(fake.writes(), [['issue', 'create']]);
    const create = fake.calls.at(-1);
    const body = create[create.indexOf('--body') + 1];
    assert.match(body, new RegExp(`build: ${result}`));
    assert.doesNotMatch(body, /shard/);
    assert.match(body, /https:\/\/example\.test\/1/);
  }
});

test('a later failed night updates the open issue instead of opening another', () => {
  const fake = createFakeGitHub({issues: [{number: 7, title: UNVERIFIED_TITLE}]});
  alert(needs({build: 'failure'}), fake);
  assert.deepEqual(fake.writes(), [['issue', 'comment']]);
  assert.equal(fake.calls.at(-1)[2], '7');
});

test('a similar title is not treated as the open nightly issue', () => {
  const fake = createFakeGitHub({issues: [{number: 7, title: `${UNVERIFIED_TITLE} on a branch`}]});
  alert(needs({build: 'failure'}), fake);
  assert.deepEqual(fake.writes(), [['issue', 'create']]);
});

test('no needed jobs is unknown, never green', () => {
  assert.throws(() => alert({}, createFakeGitHub()), HealthError);
});

test('a job without a result counts as unverified', () => {
  assert.deepEqual(unverifiedJobs({build: {}, shard: null}), {build: 'None', shard: 'None'});
});

// --- FreshnessTests ---

function runAtAge(hours, issues = []) {
  const created = new Date(NOW.getTime() - hours * 3_600_000).toISOString().replace(/\.\d{3}Z$/, 'Z');
  const fake = createFakeGitHub({issues, runs: [runEntry({created_at: created})]});
  return {message: freshness('o/r', {now: NOW, maxAgeHours: 48, run: fake}), fake};
}

test('evidence at the limit is fresh', () => {
  const {message, fake} = runAtAge(48);
  assert.equal(message, 'Nightly UI evidence is fresh.');
  assert.deepEqual(fake.writes(), []);
});

test('older evidence opens an issue with the age and dispatch command', () => {
  const {message, fake} = runAtAge(49);
  assert.ok(message.startsWith('::warning::'));
  assert.deepEqual(fake.writes(), [['issue', 'create']]);
  const create = fake.calls.at(-1);
  const body = create[create.indexOf('--body') + 1];
  assert.match(body, /49 hours old/);
  assert.match(body, /gh workflow run ui-nightly\.yml --ref main/);
});

test('each push edits the open stale issue without notifying again', () => {
  const {fake} = runAtAge(60, [{number: 3, title: STALE_TITLE}]);
  assert.deepEqual(fake.writes(), [['issue', 'edit']]);
});

test('fresh evidence closes the stale issue', () => {
  const {fake} = runAtAge(1, [{number: 3, title: STALE_TITLE}]);
  assert.deepEqual(fake.writes(), [['issue', 'close']]);
});

test('no verified run ever is stale', () => {
  const fake = createFakeGitHub();
  const message = freshness('o/r', {now: NOW, maxAgeHours: 48, run: fake});
  assert.ok(message.startsWith('::warning::'));
  assert.deepEqual(fake.writes(), [['issue', 'create']]);
});

test('only a successful run on main counts as verified', () => {
  const fake = createFakeGitHub();
  newestVerifiedRun('o/r', fake);
  const path = fake.calls.find(call => call[0] === 'api')[1];
  assert.match(path, /branch=main/);
  assert.match(path, /status=success/);
});

test('a fork or pull request run on a branch named main never counts', () => {
  const own = runEntry({event: 'workflow_dispatch'});
  const fake = createFakeGitHub({
    runs: [
      runEntry({head_repository: {full_name: 'fork/r'}}),
      runEntry({event: 'pull_request'}),
      runEntry({head_repository: null}),
      own,
    ],
  });
  assert.deepEqual(newestVerifiedRun('o/r', fake), own);
  assert.equal(newestVerifiedRun('o/r', createFakeGitHub({runs: [runEntry({event: 'pull_request'})]})), null);
});

test('only issues this workflow opened are reused and lookup never uses search', () => {
  const fake = createFakeGitHub();
  alert(needs({build: 'failure'}), fake);
  const listing = fake.calls.find(call => call[0] === 'issue' && call[1] === 'list');
  assert.equal(listing[listing.indexOf('--author') + 1], 'github-actions[bot]');
  assert.equal(listing.includes('--search'), false);
});

test('a rerun is aged from its latest attempt', () => {
  const rerun = runEntry({created_at: '2026-10-20T00:00:00Z', run_started_at: '2026-11-02T11:00:00Z'});
  assert.equal(staleMessage(rerun, NOW, 48), null);
});

// --- PushAlertTests ---

test('the push jobs watched match the release qualification contract', () => {
  const contract = JSON.parse(readFileSync(new URL('docs/evidence/source-integration-qualification.json', ROOT), 'utf8'));
  assert.deepEqual([...PUSH_JOBS].sort(), contract.hostedCI.requiredJobs);
});

test('each failed, cancelled or skipped push job opens the red push issue', () => {
  for (const job of PUSH_JOBS) {
    for (const result of ['failure', 'cancelled', 'skipped']) {
      const fake = createFakeGitHub({runs: [pushRun(5)]});
      const message = pushAlert({...greenPushNeeds(), [job]: {result}}, fake);
      assert.deepEqual(fake.writes(), [['issue', 'create']]);
      const create = fake.calls.at(-1);
      assert.equal(create[create.indexOf('--title') + 1], RED_PUSH_TITLE);
      const body = create[create.indexOf('--body') + 1];
      assert.match(body, new RegExp(`${job}: ${result}`));
      assert.match(body, /https:\/\/example\.test\/5/);
      assert.match(body, /abc/);
      for (const passed of PUSH_JOBS.filter(name => name !== job)) {
        assert.doesNotMatch(body, new RegExp(passed));
      }
      assert.ok(message.startsWith('::error::'));
    }
  }
});

test('the opened red push issue is assigned so someone is notified', () => {
  const fake = createFakeGitHub({runs: [pushRun(5)]});
  pushAlert({...greenPushNeeds(), lint: {result: 'failure'}}, fake);
  const create = fake.calls.at(-1);
  assert.equal(create[create.indexOf('--assignee') + 1], 'owner');
});

test('a green push run with no issue writes nothing', () => {
  const fake = createFakeGitHub({runs: [pushRun(5)]});
  pushAlert(greenPushNeeds(), fake);
  assert.deepEqual(fake.writes(), []);
});

test('a later green push run closes the red push issue', () => {
  const fake = createFakeGitHub({issues: [RED_ISSUE], runs: [pushRun(5)]});
  pushAlert(greenPushNeeds(), fake);
  assert.deepEqual(fake.writes(), [['issue', 'close']]);
  assert.equal(fake.calls.at(-1)[2], '7');
});

test('a later red push run comments on the one open issue', () => {
  const fake = createFakeGitHub({issues: [RED_ISSUE], runs: [pushRun(5)]});
  pushAlert({...greenPushNeeds(), lint: {result: 'failure'}}, fake);
  assert.deepEqual(fake.writes(), [['issue', 'comment']]);
  assert.equal(fake.calls.at(-1)[2], '7');
});

test('the nightly issue is distinct from the red push issue', () => {
  const fake = createFakeGitHub({issues: [{number: 7, title: UNVERIFIED_TITLE}], runs: [pushRun(5)]});
  pushAlert(greenPushNeeds(), fake);
  assert.deepEqual(fake.writes(), []);
  pushAlert({...greenPushNeeds(), lint: {result: 'failure'}}, fake);
  assert.deepEqual(fake.writes(), [['issue', 'create']]);
});

test('an older push run finishing last never overwrites the newest verdict', () => {
  const red = {...greenPushNeeds(), lint: {result: 'failure'}};
  for (const [results, issues] of [[greenPushNeeds(), [RED_ISSUE]], [red, []], [red, [RED_ISSUE]]]) {
    const fake = createFakeGitHub({
      issues,
      runs: [pushRun(6, {status: 'in_progress', conclusion: null}), pushRun(5)],
    });
    const message = pushAlert(results, fake, 5);
    assert.deepEqual(fake.writes(), []);
    assert.match(message, /run 6/);
  }
});

test('a rerun of the newest push run can close the issue', () => {
  const fake = createFakeGitHub({
    issues: [RED_ISSUE],
    runs: [pushRun(5, {run_attempt: 2, status: 'in_progress'})],
  });
  pushAlert(greenPushNeeds(), fake);
  assert.deepEqual(fake.writes(), [['issue', 'close']]);
});

test('only a push on main can be the newest push run', () => {
  const fake = createFakeGitHub({
    runs: [pushRun(9, {event: 'pull_request'}), pushRun(8, {event: 'workflow_dispatch'}), pushRun(5)],
  });
  assert.equal(newestPushRun('o/r', fake).run_number, 5);
  const path = fake.calls.find(call => call[0] === 'api')[1];
  assert.match(path, /workflows\/ci\.yml\/runs/);
  assert.match(path, /branch=main/);
  assert.match(path, /event=push/);
});

test('no needed jobs or no readable push run is unknown, never green', () => {
  assert.throws(() => pushAlert({}, createFakeGitHub({runs: [pushRun(5)]})), /^HealthError: the run reported no needed jobs$/);
  assert.throws(() => pushAlert(greenPushNeeds(), createFakeGitHub()), HealthError);
});

// --- PushWatchTests ---

test('a push run in flight is left to report itself', () => {
  const fake = createFakeGitHub({
    runs: [pushRun(5, {status: 'in_progress'})],
    jobs: pushJobs({lint: 'failure'}),
  });
  pushWatch('o/r', {assignee: 'owner', run: fake});
  assert.deepEqual(fake.writes(), []);
  assert.deepEqual(fake.calls.filter(call => call[1]?.includes('/jobs')), []);
});

test('a red push run whose alert missed opens the issue', () => {
  const fake = createFakeGitHub({runs: [pushRun(5)], jobs: pushJobs({lint: 'failure'})});
  const message = pushWatch('o/r', {assignee: 'owner', run: fake});
  assert.deepEqual(fake.writes(), [['issue', 'create']]);
  const create = fake.calls.at(-1);
  const body = create[create.indexOf('--body') + 1];
  assert.match(body, /lint: failure/);
  assert.match(body, /https:\/\/example\.test\/5/);
  assert.ok(message.startsWith('::warning::'));
  assert.equal(create[create.indexOf('--assignee') + 1], 'owner');
});

test('an already open red push issue is not notified again on every push', () => {
  const fake = createFakeGitHub({issues: [RED_ISSUE], runs: [pushRun(5)], jobs: pushJobs({lint: 'failure'})});
  pushWatch('o/r', {assignee: 'owner', run: fake});
  assert.deepEqual(fake.writes(), []);
});

test('a push run that started no jobs is red', () => {
  const fake = createFakeGitHub({runs: [pushRun(5)], jobs: []});
  pushWatch('o/r', {assignee: 'owner', run: fake});
  const body = fake.calls.at(-1)[fake.calls.at(-1).indexOf('--body') + 1];
  for (const job of PUSH_JOBS) {
    assert.match(body, new RegExp(`${job}: did not run`));
  }
});

test('a failed alert job alone does not make main red', () => {
  const fake = createFakeGitHub({runs: [pushRun(5)], jobs: pushJobs()});
  pushWatch('o/r', {assignee: 'owner', run: fake});
  assert.deepEqual(fake.writes(), []);
});

test('a green push run closes an issue its alert could not', () => {
  const fake = createFakeGitHub({issues: [RED_ISSUE], runs: [pushRun(5)], jobs: pushJobs()});
  pushWatch('o/r', {assignee: 'owner', run: fake});
  assert.deepEqual(fake.writes(), [['issue', 'close']]);
});

// --- CommandLineTests ---

const PUSH_ALERT_ARGS = ['push-alert', '--repository', 'o/r', '--assignee', 'o', '--run-number', '5', '--sha', 's', '--run-url', 'u'];
const PUSH_WATCH_ARGS = ['push-watch', '--repository', 'o/r', '--assignee', 'o'];

test('an unreadable API fails every command instead of reading as healthy', () => {
  const failing = () => { throw new HealthError('gh api: HTTP 403'); };
  assert.equal(main(PUSH_WATCH_ARGS, {run: failing, ...captureIO()}), 1);
  assert.equal(main([...PUSH_ALERT_ARGS, '--needs', JSON.stringify(greenPushNeeds())], {run: failing, ...captureIO()}), 1);
  assert.equal(main(['freshness', '--repository', 'o/r'], {run: failing, ...captureIO()}), 1);
});

test('an unexpected API shape fails every push command', () => {
  const emptyObj = () => '{}';
  assert.equal(main(PUSH_WATCH_ARGS, {run: emptyObj, ...captureIO()}), 1);
  assert.equal(main([...PUSH_ALERT_ARGS, '--needs', JSON.stringify(greenPushNeeds())], {run: emptyObj, ...captureIO()}), 1);
});

test('malformed needs JSON fails alert and push-alert', () => {
  assert.equal(main([...PUSH_ALERT_ARGS, '--needs', 'not json'], {run: createFakeGitHub(), ...captureIO()}), 1);
  assert.equal(main(['alert', '--needs', 'not json', '--ref', 'main', '--sha', 's', '--run-url', 'u'],
    {run: createFakeGitHub(), ...captureIO()}), 1);
});

test('a green night exits cleanly via CLI', () => {
  const io = captureIO();
  const code = main(['alert', '--needs', JSON.stringify(needs({build: 'success'})), '--ref', 'main', '--sha', 's', '--run-url', 'u'],
    {run: createFakeGitHub(), ...io});
  assert.equal(code, 0);
  assert.match(io.out, /Every needed job succeeded/);
});
