#!/usr/bin/env node
// Verify that a release commit is backed by a green Nightly UI run on main.
//
// Accepts either an exact headSha match or a green nightly on an ancestor when
// every file changed between the verified nightly and the release commit is
// strictly release-metadata/site copy (CHANGELOG.md, README.md, site/**).
// Fails closed on a red or unfinished latest nightly, a release commit not on
// origin/<branch>, non-ancestor history, non-metadata diff, or unreadable
// Git/GitHub state.

import {execFileSync} from 'node:child_process';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
export const NIGHTLY_WORKFLOW = 'ui-nightly.yml';
export const ACCEPTED_EVENTS = new Set(['schedule', 'workflow_dispatch']);
export const RELEASE_METADATA_FILES = new Set(['CHANGELOG.md', 'README.md']);
export const RELEASE_METADATA_PREFIXES = Object.freeze(['site/']);

export function isReleaseMetadataOnly(path) {
  return RELEASE_METADATA_FILES.has(path)
    || RELEASE_METADATA_PREFIXES.some(prefix => path.startsWith(prefix));
}

function defaultGit(root, args) {
  return execFileSync('git', args, {
    cwd: root,
    encoding: 'utf8',
    timeout: 30_000,
    maxBuffer: 16 * 1024 * 1024,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
}

function defaultFetchRuns(root, branch) {
  const stdout = execFileSync(
    'gh',
    [
      'run', 'list',
      '--workflow', NIGHTLY_WORKFLOW,
      '--branch', branch,
      '--limit', '10',
      '--json', 'databaseId,headSha,status,conclusion,event,url,createdAt',
    ],
    {
      cwd: root,
      encoding: 'utf8',
      timeout: 30_000,
      stdio: ['ignore', 'pipe', 'pipe'],
    },
  );
  return JSON.parse(stdout);
}

function resolveCommit(git, rev) {
  const sha = git(['rev-parse', '--verify', `${rev}^{commit}`]).trim();
  if (!/^[0-9a-f]{40}$/.test(sha)) {
    throw new Error(`Resolved commit is not a full SHA-1: ${sha}`);
  }
  return sha;
}

function isAncestor(git, ancestorSha, descendantSha) {
  try {
    git(['merge-base', '--is-ancestor', ancestorSha, descendantSha]);
    return true;
  } catch {
    return false;
  }
}

function changedBetween(git, baseSha, headSha) {
  const raw = git(['diff', '--name-only', '--no-renames', '-z', `${baseSha}..${headSha}`]);
  return raw.split('\0').filter(Boolean);
}

export function verifyNightlyForRelease({
  root = ROOT,
  commit = 'HEAD',
  branch = 'main',
  git = args => defaultGit(root, args),
  fetchRuns = () => defaultFetchRuns(root, branch),
} = {}) {
  const targetSha = resolveCommit(git, commit);
  const mainRef = `refs/remotes/origin/${branch}`;
  if (!isAncestor(git, targetSha, mainRef)) {
    return {
      ok: false,
      mode: 'not-on-main',
      targetSha,
      reason: `Release commit ${targetSha.slice(0, 8)} is not on ${mainRef}; push it and fetch first.`,
    };
  }
  const runs = fetchRuns();
  if (!Array.isArray(runs)) {
    throw new Error('GitHub run list response is not an array');
  }
  const eligible = runs
    .filter(run => run && ACCEPTED_EVENTS.has(run.event))
    .map(run => ({run, created: Date.parse(run.createdAt)}));
  if (eligible.some(({created}) => Number.isNaN(created))) {
    throw new Error('A nightly run has no readable createdAt');
  }
  eligible.sort((a, b) => b.created - a.created);
  if (eligible.length === 0) {
    return {
      ok: false,
      mode: 'missing',
      targetSha,
      reason: `No ${NIGHTLY_WORKFLOW} run found on ${branch}.`,
    };
  }
  // Never skip past a red or re-running latest nightly to an older green one.
  const latest = eligible[0].run;
  if (latest.status !== 'completed') {
    return {
      ok: false,
      mode: 'pending-latest',
      targetSha,
      nightlySha: latest.headSha || null,
      runId: latest.databaseId || null,
      runUrl: latest.url || null,
      reason: `Latest ${NIGHTLY_WORKFLOW} run on ${branch} is ${latest.status || 'unknown'}; wait for it to finish.`,
    };
  }
  if (latest.conclusion !== 'success') {
    return {
      ok: false,
      mode: 'red-latest',
      targetSha,
      nightlySha: latest.headSha || null,
      runId: latest.databaseId || null,
      runUrl: latest.url || null,
      reason: `Latest ${NIGHTLY_WORKFLOW} run on ${branch} ended as ${latest.conclusion || 'unknown'}; fix and rerun before releasing.`,
    };
  }
  const nightlySha = latest.headSha;
  if (typeof nightlySha !== 'string' || !/^[0-9a-f]{40}$/.test(nightlySha)) {
    throw new Error(`Invalid nightly headSha: ${nightlySha}`);
  }
  if (nightlySha === targetSha) {
    return {
      ok: true,
      mode: 'exact',
      targetSha,
      nightlySha,
      runId: latest.databaseId || null,
      runUrl: latest.url || null,
      changedFiles: [],
    };
  }
  if (!isAncestor(git, nightlySha, targetSha)) {
    return {
      ok: false,
      mode: 'not-ancestor',
      targetSha,
      nightlySha,
      runId: latest.databaseId || null,
      runUrl: latest.url || null,
      reason: `Verified nightly commit ${nightlySha.slice(0, 8)} is not an ancestor of ${targetSha.slice(0, 8)}.`,
    };
  }
  const changedFiles = changedBetween(git, nightlySha, targetSha);
  if (changedFiles.length === 0) {
    return {
      ok: true,
      mode: 'ancestor-empty-diff',
      targetSha,
      nightlySha,
      runId: latest.databaseId || null,
      runUrl: latest.url || null,
      changedFiles,
    };
  }
  const nonMetadata = changedFiles.filter(path => !isReleaseMetadataOnly(path));
  if (nonMetadata.length > 0) {
    return {
      ok: false,
      mode: 'non-metadata-changes',
      targetSha,
      nightlySha,
      runId: latest.databaseId || null,
      runUrl: latest.url || null,
      changedFiles,
      nonMetadata,
      reason: `Non-metadata files changed since green nightly ${nightlySha.slice(0, 8)}: ${nonMetadata.join(', ')}`,
    };
  }
  return {
    ok: true,
    mode: 'ancestor-metadata-only',
    targetSha,
    nightlySha,
    runId: latest.databaseId || null,
    runUrl: latest.url || null,
    changedFiles,
  };
}

function parseArgs(argv) {
  const opts = {commit: 'HEAD', branch: 'main', format: 'human'};
  for (let i = 0; i < argv.length; i += 2) {
    const flag = argv[i];
    const value = argv[i + 1];
    if (value === undefined) {
      throw new Error(`Missing value for ${flag}`);
    }
    if (flag === '--commit') opts.commit = value;
    else if (flag === '--branch') opts.branch = value;
    else if (flag === '--format' && ['human', 'json'].includes(value)) opts.format = value;
    else throw new Error('Usage: verify_nightly_for_release.mjs [--commit <rev>] [--branch <name>] [--format human|json]');
  }
  return opts;
}

export function main(argv = process.argv.slice(2), options = {}) {
  const {stdout = process.stdout, stderr = process.stderr} = options;
  try {
    const {commit, branch, format} = parseArgs(argv);
    const result = verifyNightlyForRelease({...options, commit, branch});
    if (format === 'json') {
      stdout.write(`${JSON.stringify(result, null, 2)}\n`);
    } else if (result.ok) {
      const files = result.changedFiles.length > 0 ? ` (metadata-only diff: ${result.changedFiles.join(', ')})` : '';
      stdout.write(
        `OK: Nightly UI verified [${result.mode}] at ${result.nightlySha.slice(0, 8)} for ${result.targetSha.slice(0, 8)}${files}\n`
        + (result.runUrl ? `Run: ${result.runUrl}\n` : ''),
      );
    } else {
      stderr.write(`FAIL: ${result.reason}\n`);
      stderr.write(`Dispatch a fresh run: gh workflow run ${NIGHTLY_WORKFLOW} --ref ${branch}\n`);
    }
    return result.ok ? 0 : 1;
  } catch (error) {
    stderr.write(`ERROR: ${error?.message ?? error}\n`);
    return 2;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
