#!/usr/bin/env node
// Turn an unverified or missing nightly UI run, or a red push run on main, into a visible GitHub issue.
// `alert` runs at the end of the nightly workflow, treats anything but success as unverified (cancellation
// included), and closes the open issue once `main` passes. `freshness` runs outside it because a schedule
// that never fires cannot report its own absence. `push-alert` ends every push run on main, and `push-watch`
// repairs the issue when that job could not. An unreadable API fails instead of reading as healthy.

import {execFileSync} from 'node:child_process';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const NIGHTLY_WORKFLOW = 'ui-nightly.yml';
export const MAX_AGE_HOURS = 48;
export const UNVERIFIED_TITLE = 'Nightly UI is not verified';
export const STALE_TITLE = 'Nightly UI evidence is stale';
export const CI_WORKFLOW = 'ci.yml';
export const RED_PUSH_TITLE = 'CI on main is red';
export const PUSH_JOBS = Object.freeze([
  'repository-hygiene',
  'lint',
  'build-and-test',
  'ios-portability',
]);
// Issues this workflow owns; anyone can open another with the same title.
export const ISSUE_AUTHOR = 'github-actions[bot]';
export const VERIFIED_EVENTS = new Set(['schedule', 'workflow_dispatch']);

export class HealthError extends Error {
  constructor(message) {
    super(message);
    this.name = 'HealthError';
  }
}

export function gh(...args) {
  try {
    return execFileSync('gh', args, {
      encoding: 'utf8',
      timeout: 60_000,
      maxBuffer: 16 * 1024 * 1024,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
  } catch (error) {
    const detail = (error?.stderr ? String(error.stderr).trim() : '') || error?.message || String(error);
    throw new HealthError(`gh ${args[0] ?? ''}: ${detail}`);
  }
}

export function unverifiedJobs(needs) {
  if (!needs || typeof needs !== 'object' || Array.isArray(needs) || Object.keys(needs).length === 0) {
    throw new HealthError('the run reported no needed jobs');
  }
  const bad = {};
  for (const job of Object.keys(needs).sort()) {
    const data = needs[job];
    const result = data && typeof data === 'object' ? data.result : undefined;
    if (result !== 'success') {
      bad[job] = result === undefined || result === null ? 'None' : String(result);
    }
  }
  return bad;
}

export function openIssueNumber(title, run = gh) {
  // A plain listing, because the search index can lag behind an issue opened moments ago.
  const found = JSON.parse(run(
    'issue', 'list', '--state', 'open', '--author', ISSUE_AUTHOR,
    '--limit', '100', '--json', 'number,title',
  ));
  if (!Array.isArray(found)) {
    throw new HealthError('unexpected issue list payload');
  }
  const match = found.find(issue => issue && issue.title === title);
  return match ? match.number : null;
}

export function alert(needs, {ref, sha, runUrl, run = gh}) {
  const bad = unverifiedJobs(needs);
  if (Object.keys(bad).length === 0) {
    if (ref === 'main') {
      const number = openIssueNumber(UNVERIFIED_TITLE, run);
      if (number !== null) {
        run('issue', 'close', String(number), '--comment',
          `Nightly UI passed on \`${ref}\` at \`${sha}\`: ${runUrl}`);
        return `Closed issue #${number}.`;
      }
    }
    return 'Every needed job succeeded.';
  }
  const details = Object.entries(bad).map(([job, result]) => `${job}: ${result}`).join(', ');
  const body = `${details}\n\nRef \`${ref}\` at \`${sha}\`: ${runUrl}`;
  const number = openIssueNumber(UNVERIFIED_TITLE, run);
  if (number === null) {
    run('issue', 'create', '--title', UNVERIFIED_TITLE, '--body', body);
    return `Opened an issue: ${details}`;
  }
  run('issue', 'comment', String(number), '--body', body);
  return `Updated issue #${number}: ${details}`;
}

export function newestVerifiedRun(repository, run = gh) {
  const payload = JSON.parse(run(
    'api',
    `repos/${repository}/actions/workflows/${NIGHTLY_WORKFLOW}/runs?branch=main&status=success&per_page=50`,
  ));
  if (!Array.isArray(payload?.workflow_runs)) {
    throw new HealthError('missing workflow_runs in API response');
  }
  // `branch` matches the name only, so a fork's own `main` must not pass as this repository's.
  return payload.workflow_runs.find(
    candidate => VERIFIED_EVENTS.has(candidate?.event) && candidate?.head_repository?.full_name === repository,
  ) ?? null;
}

export function staleMessage(verified, now, maxAgeHours) {
  if (verified === null) {
    return 'No nightly UI run on `main` has ever been verified.';
  }
  // The latest attempt, so a nightly rerun to green counts from when it really ran.
  const rawTimestamp = verified.run_started_at || verified.created_at;
  const startedMs = typeof rawTimestamp === 'string' ? Date.parse(rawTimestamp) : NaN;
  if (!Number.isFinite(startedMs)) {
    throw new HealthError('invalid run timestamp');
  }
  const ageHours = (now.getTime() - startedMs) / 3_600_000;
  if (ageHours <= maxAgeHours) {
    return null;
  }
  return `The newest verified nightly UI run on \`main\` is ${Math.round(ageHours)} hours old ` +
    `(limit ${maxAgeHours}): ${verified.html_url}\n\n` +
    `Pause further scope reductions and dispatch it: \`gh workflow run ${NIGHTLY_WORKFLOW} --ref main\`.`;
}

export function freshness(repository, {now = new Date(), maxAgeHours = MAX_AGE_HOURS, run = gh} = {}) {
  const message = staleMessage(newestVerifiedRun(repository, run), now, maxAgeHours);
  const number = openIssueNumber(STALE_TITLE, run);
  if (message === null) {
    if (number !== null) {
      run('issue', 'close', String(number), '--comment', 'A verified nightly UI run is within the limit again.');
    }
    return 'Nightly UI evidence is fresh.';
  }
  // Every push reaches this; editing keeps the current age without a notification each time.
  if (number === null) {
    run('issue', 'create', '--title', STALE_TITLE, '--body', message);
  } else {
    run('issue', 'edit', String(number), '--body', message);
  }
  return `::warning::${message.split('\n', 1)[0]}`;
}

export function newestPushRun(repository, run = gh) {
  const payload = JSON.parse(run(
    'api',
    `repos/${repository}/actions/workflows/${CI_WORKFLOW}/runs?branch=main&event=push&per_page=10`,
  ));
  if (!Array.isArray(payload?.workflow_runs)) {
    throw new HealthError('missing workflow_runs in API response');
  }
  const pushes = payload.workflow_runs.filter(candidate => candidate?.event === 'push');
  if (pushes.length === 0) {
    throw new HealthError('no push run on main is readable');
  }
  // The number survives a rerun, so an older commit run again never reads as newer.
  let newest = pushes[0];
  for (const candidate of pushes) {
    if (typeof candidate?.run_number !== 'number') {
      throw new HealthError('missing run_number in push run');
    }
    if (candidate.run_number > newest.run_number) {
      newest = candidate;
    }
  }
  if (typeof newest?.run_number !== 'number') {
    throw new HealthError('missing run_number in push run');
  }
  return newest;
}

function redPushBody(bad, sha, runUrl) {
  const details = Object.entries(bad).map(([job, result]) => `${job}: ${result}`).join(', ');
  return `${details}\n\n\`main\` at \`${sha}\`: ${runUrl}`;
}

function openRedIssue(body, assignee, run) {
  // An issue a bot opens with no assignee may notify nobody.
  run('issue', 'create', '--title', RED_PUSH_TITLE, '--body', body, '--assignee', assignee);
}

export function pushAlert(needs, {repository, assignee, runNumber, sha, runUrl, run = gh}) {
  const bad = unverifiedJobs(needs);
  // Each main commit runs on its own, so an older run can finish last and must not overwrite a newer verdict.
  const newest = newestPushRun(repository, run);
  if (newest.run_number > runNumber) {
    return `Push run ${newest.run_number} is newer and speaks for main.`;
  }
  const number = openIssueNumber(RED_PUSH_TITLE, run);
  if (Object.keys(bad).length === 0) {
    if (number === null) {
      return 'Every push job succeeded.';
    }
    run('issue', 'close', String(number), '--comment', `\`main\` passed at \`${sha}\`: ${runUrl}`);
    return `Closed issue #${number}.`;
  }
  const body = redPushBody(bad, sha, runUrl);
  if (number === null) {
    openRedIssue(body, assignee, run);
    return `::error::${RED_PUSH_TITLE}: ${body.split('\n', 1)[0]}`;
  }
  run('issue', 'comment', String(number), '--body', body);
  return `::error::${RED_PUSH_TITLE}, updated issue #${number}: ${body.split('\n', 1)[0]}`;
}

export function pushWatch(repository, {assignee, run = gh}) {
  const newest = newestPushRun(repository, run);
  if (newest.status !== 'completed') {
    return 'The newest push run is still running and reports itself.';
  }
  const jobsPayload = JSON.parse(run('api', `repos/${repository}/actions/runs/${newest.id}/jobs?per_page=100`));
  if (!Array.isArray(jobsPayload?.jobs)) {
    throw new HealthError('missing jobs in API response');
  }
  const conclusions = new Map(jobsPayload.jobs.map(job => [job.name, job.conclusion ?? null]));
  const jobNeeds = Object.fromEntries(
    PUSH_JOBS.map(job => [job, {result: conclusions.has(job) ? conclusions.get(job) : 'did not run'}]),
  );
  const bad = unverifiedJobs(jobNeeds);
  const number = openIssueNumber(RED_PUSH_TITLE, run);
  if (Object.keys(bad).length === 0) {
    if (number === null) {
      return 'The newest push run passed.';
    }
    run('issue', 'close', String(number), '--comment', `\`main\` passed: ${newest.html_url}`);
    return `Closed issue #${number}.`;
  }
  // An open issue already says so; repeating it on every push would only notify again.
  if (number === null) {
    openRedIssue(redPushBody(bad, newest.head_sha, newest.html_url), assignee, run);
  }
  return `::warning::${RED_PUSH_TITLE}: ${newest.html_url}`;
}

function parseFlags(args, allowed, required) {
  const parsed = {};
  for (let i = 0; i < args.length; i += 2) {
    const flag = args[i];
    const value = args[i + 1];
    if (!allowed.has(flag) || value === undefined || flag in parsed) {
      throw new HealthError(`Invalid or duplicate argument: ${flag ?? ''}`);
    }
    parsed[flag] = value;
  }
  for (const flag of required) {
    if (!(flag in parsed)) {
      throw new HealthError(`Missing required argument: ${flag}`);
    }
  }
  return parsed;
}

export function main(argv = process.argv.slice(2), {run = gh, stdout = process.stdout, stderr = process.stderr, now = () => new Date()} = {}) {
  try {
    const [command, ...rest] = argv;
    let output;
    if (command === 'alert') {
      const flags = parseFlags(rest, new Set(['--needs', '--ref', '--sha', '--run-url']),
        ['--needs', '--ref', '--sha', '--run-url']);
      output = alert(JSON.parse(flags['--needs']), {
        ref: flags['--ref'],
        sha: flags['--sha'],
        runUrl: flags['--run-url'],
        run,
      });
    } else if (command === 'freshness') {
      const flags = parseFlags(rest, new Set(['--repository', '--max-age-hours']), ['--repository']);
      const maxAgeHours = flags['--max-age-hours'] !== undefined ? Number(flags['--max-age-hours']) : MAX_AGE_HOURS;
      if (!Number.isFinite(maxAgeHours) || maxAgeHours < 0) {
        throw new HealthError(`Invalid --max-age-hours: ${flags['--max-age-hours']}`);
      }
      output = freshness(flags['--repository'], {now: now(), maxAgeHours, run});
    } else if (command === 'push-alert') {
      const flags = parseFlags(
        rest,
        new Set(['--needs', '--repository', '--assignee', '--run-number', '--sha', '--run-url']),
        ['--needs', '--repository', '--assignee', '--run-number', '--sha', '--run-url'],
      );
      if (!/^\d+$/.test(flags['--run-number'])) {
        throw new HealthError(`Invalid --run-number: ${flags['--run-number']}`);
      }
      output = pushAlert(JSON.parse(flags['--needs']), {
        repository: flags['--repository'],
        assignee: flags['--assignee'],
        runNumber: Number(flags['--run-number']),
        sha: flags['--sha'],
        runUrl: flags['--run-url'],
        run,
      });
    } else if (command === 'push-watch') {
      const flags = parseFlags(rest, new Set(['--repository', '--assignee']), ['--repository', '--assignee']);
      output = pushWatch(flags['--repository'], {assignee: flags['--assignee'], run});
    } else {
      throw new HealthError(`Unknown command: ${command ?? ''}`);
    }
    stdout.write(`${output}\n`);
    return 0;
  } catch (error) {
    stderr.write(`::error::CI health is unknown: ${error?.message ?? error}\n`);
    return 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
