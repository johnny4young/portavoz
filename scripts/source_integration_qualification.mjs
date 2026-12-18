#!/usr/bin/env node
// Qualify reviewed source integration from GitHub-owned evidence.

import {spawnSync} from 'node:child_process';
import {randomUUID} from 'node:crypto';
import {
  chmodSync,
  closeSync,
  constants,
  existsSync,
  fsyncSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  unlinkSync,
  writeSync,
} from 'node:fs';
import {basename, dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as releaseReliability from './release_reliability.mjs';
import {canonicalJson, compareCodePoints} from './strict_json.mjs';

export {releaseReliability};

export const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(ROOT, 'docs', 'evidence', 'source-integration-qualification.json');
export const CONTRACT_SCHEMA_VERSION = 1;
export const AUTHORITY_SCHEMA_VERSION = 1;
export const MAXIMUM_API_RESPONSE_BYTES = 8 * 1024 * 1024;
export const PER_PAGE = 100;
export const REVIEW_STATES = new Set(['APPROVED', 'CHANGES_REQUESTED', 'DISMISSED']);
export const REPOSITORY_PATTERN = /^[A-Za-z0-9](?:[A-Za-z0-9_.-]{0,99})\/[A-Za-z0-9_.-]{1,100}$/;
export const WORKFLOW_PATH_PATTERN = /^\.github\/workflows\/[A-Za-z0-9_.-]+\.ya?ml$/;
export const CLI_FLAGS = Object.freeze({
  '--version': 'version',
  '--build': 'build',
  '--commit': 'commit',
  '--output': 'output',
});

export class SourceIntegrationError extends Error {
  constructor(message) {
    super(message);
    this.name = 'SourceIntegrationError';
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

export function utcNow() {
  return new Date().toISOString();
}

export function exactObject(value, label, required, optional = []) {
  if (!isPlainObject(value)) {
    throw new SourceIntegrationError(`${label} must be an object`);
  }
  const requiredSet = new Set(required);
  const allowedSet = new Set([...requiredSet, ...optional]);
  const actualKeys = Object.keys(value);
  const missing = [...requiredSet]
    .filter(key => !Object.prototype.hasOwnProperty.call(value, key))
    .sort(compareCodePoints);
  const extra = actualKeys.filter(key => !allowedSet.has(key)).sort(compareCodePoints);
  if (missing.length > 0) {
    throw new SourceIntegrationError(`${label} is missing keys: ${missing.join(', ')}`);
  }
  if (extra.length > 0) {
    throw new SourceIntegrationError(`${label} has unknown keys: ${extra.join(', ')}`);
  }
  return value;
}

export function exactInteger(value, label, {minimum = 0} = {}) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < minimum) {
    throw new SourceIntegrationError(`${label} must be an integer >= ${minimum}`);
  }
  return value;
}

export function exactBoolean(value, label) {
  if (typeof value !== 'boolean') {
    throw new SourceIntegrationError(`${label} must be a boolean`);
  }
  return value;
}

export function safeCode(value, label) {
  try {
    return releaseReliability.safeString(value, label, releaseReliability.BUILD_PATTERN);
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new SourceIntegrationError(error.message);
    }
    throw error;
  }
}

export function nonemptyString(value, label, {maximum = 200} = {}) {
  if (typeof value !== 'string' || value.length === 0 || value.length > maximum) {
    throw new SourceIntegrationError(`${label} must be a non-empty string of at most ${maximum} characters`);
  }
  for (let index = 0; index < value.length; index += 1) {
    if (value.charCodeAt(index) < 0x20) {
      throw new SourceIntegrationError(`${label} contains control characters`);
    }
  }
  return value;
}

export function workflowPath(value, label) {
  const path = nonemptyString(value, label, {maximum: 240});
  if (!WORKFLOW_PATH_PATTERN.test(path)) {
    throw new SourceIntegrationError(`${label} must identify one tracked GitHub workflow file`);
  }
  return path;
}

export function loadContract(contractPath = DEFAULT_CONTRACT) {
  let document;
  try {
    document = JSON.parse(readFileSync(contractPath, 'utf8'));
  } catch (error) {
    throw new SourceIntegrationError(`cannot load source integration contract: ${error.message}`);
  }

  const root = exactObject(
    document,
    'contract',
    ['schemaVersion', 'kind', 'github', 'review', 'producer', 'hostedCI'],
  );
  if (exactInteger(root.schemaVersion, 'contract.schemaVersion') !== CONTRACT_SCHEMA_VERSION) {
    throw new SourceIntegrationError(`contract.schemaVersion must be ${CONTRACT_SCHEMA_VERSION}`);
  }
  if (root.kind !== 'source-integration-qualification-contract') {
    throw new SourceIntegrationError('contract.kind is unsupported');
  }

  const github = exactObject(
    root.github,
    'contract.github',
    ['repository', 'defaultBranch', 'requireDefaultBranchHead', 'apiURL', 'apiVersion'],
  );
  const repository = nonemptyString(github.repository, 'contract.github.repository', {maximum: 160});
  if (!REPOSITORY_PATTERN.test(repository)) {
    throw new SourceIntegrationError('contract.github.repository must be owner/name');
  }
  const defaultBranch = safeCode(github.defaultBranch, 'contract.github.defaultBranch');
  const apiVersion = nonemptyString(github.apiVersion, 'contract.github.apiVersion', {maximum: 20});
  const apiURL = nonemptyString(github.apiURL, 'contract.github.apiURL', {maximum: 120});
  if (apiURL !== 'https://api.github.com') {
    throw new SourceIntegrationError('contract.github.apiURL must be https://api.github.com');
  }

  const review = exactObject(root.review, 'contract.review', ['minimumApprovals', 'allowedAuthorAssociations']);
  const minimumApprovals = exactInteger(review.minimumApprovals, 'contract.review.minimumApprovals', {minimum: 1});
  const associations = review.allowedAuthorAssociations;
  if (!Array.isArray(associations) || associations.length === 0) {
    throw new SourceIntegrationError('contract.review.allowedAuthorAssociations must be a non-empty array');
  }
  const allowedAssociations = associations.map(
    value => nonemptyString(value, 'contract.review.allowedAuthorAssociations[]', {maximum: 40}),
  );
  if (new Set(allowedAssociations).size !== allowedAssociations.length) {
    throw new SourceIntegrationError('contract.review.allowedAuthorAssociations contains duplicates');
  }

  const producer = exactObject(root.producer, 'contract.producer', ['workflowName', 'workflowPath', 'event']);

  const hosted = exactObject(
    root.hostedCI,
    'contract.hostedCI',
    ['workflowName', 'workflowPath', 'event', 'requiredJobs', 'rejectMultipleRuns', 'rejectReruns'],
  );
  const requiredJobs = hosted.requiredJobs;
  if (!Array.isArray(requiredJobs) || requiredJobs.length === 0) {
    throw new SourceIntegrationError('contract.hostedCI.requiredJobs must be a non-empty array');
  }
  const jobs = Object.freeze(
    requiredJobs.map(value => nonemptyString(value, 'contract.hostedCI.requiredJobs[]', {maximum: 120})),
  );
  if (new Set(jobs).size !== jobs.length) {
    throw new SourceIntegrationError('contract.hostedCI.requiredJobs contains duplicates');
  }

  return {
    repository,
    defaultBranch,
    requireDefaultBranchHead: exactBoolean(
      github.requireDefaultBranchHead,
      'contract.github.requireDefaultBranchHead',
    ),
    apiVersion,
    apiURL,
    minimumApprovals,
    allowedAuthorAssociations: new Set(allowedAssociations),
    producerWorkflowName: nonemptyString(producer.workflowName, 'contract.producer.workflowName', {maximum: 120}),
    producerWorkflowPath: workflowPath(producer.workflowPath, 'contract.producer.workflowPath'),
    producerWorkflowEvent: safeCode(producer.event, 'contract.producer.event'),
    workflowName: nonemptyString(hosted.workflowName, 'contract.hostedCI.workflowName', {maximum: 120}),
    workflowPath: workflowPath(hosted.workflowPath, 'contract.hostedCI.workflowPath'),
    workflowEvent: safeCode(hosted.event, 'contract.hostedCI.event'),
    requiredJobs: jobs,
    rejectMultipleRuns: exactBoolean(hosted.rejectMultipleRuns, 'contract.hostedCI.rejectMultipleRuns'),
    rejectReruns: exactBoolean(hosted.rejectReruns, 'contract.hostedCI.rejectReruns'),
  };
}

export class GitHubRESTClient {
  constructor({apiURL, token, apiVersion, fetchImpl = fetch}) {
    this.apiURL = apiURL.replace(/\/+$/, '');
    this.token = token;
    this.apiVersion = apiVersion;
    this.fetchImpl = fetchImpl;
  }

  async get(path, query = null) {
    let url = `${this.apiURL}${path}`;
    if (query && Object.keys(query).length > 0) {
      url = `${url}?${new URLSearchParams(query).toString()}`;
    }
    let response;
    try {
      response = await this.fetchImpl(url, {
        headers: {
          Accept: 'application/vnd.github+json',
          Authorization: `Bearer ${this.token}`,
          'User-Agent': 'portavoz-source-integration-qualification',
          'X-GitHub-Api-Version': this.apiVersion,
        },
        signal: AbortSignal.timeout(30_000),
      });
    } catch (error) {
      const errorName = error && error.name ? error.name : 'Error';
      throw new SourceIntegrationError(`GitHub API request failed for ${path}: ${errorName}`);
    }
    if (!response.ok) {
      throw new SourceIntegrationError(`GitHub API request failed for ${path}: HTTP ${response.status}`);
    }
    const contentLength = response.headers?.get('content-length');
    if (contentLength !== null && contentLength !== undefined) {
      const parsedLength = Number(contentLength);
      if (!Number.isFinite(parsedLength) || parsedLength < 0) {
        throw new SourceIntegrationError(`GitHub API request failed for ${path}: InvalidContentLength`);
      }
      if (parsedLength > MAXIMUM_API_RESPONSE_BYTES) {
        throw new SourceIntegrationError(`GitHub API response is too large for ${path}`);
      }
    }
    let bodyBuffer;
    try {
      const chunks = [];
      let total = 0;
      if (response.body && typeof response.body.getReader === 'function') {
        const reader = response.body.getReader();
        while (true) {
          const {done, value} = await reader.read();
          if (done) {
            break;
          }
          const chunk = Buffer.from(value);
          total += chunk.length;
          if (total > MAXIMUM_API_RESPONSE_BYTES) {
            await reader.cancel().catch(() => {});
            throw new SourceIntegrationError(`GitHub API response is too large for ${path}`);
          }
          chunks.push(chunk);
        }
        bodyBuffer = Buffer.concat(chunks, total);
      } else {
        bodyBuffer = Buffer.from(await response.arrayBuffer());
        if (bodyBuffer.length > MAXIMUM_API_RESPONSE_BYTES) {
          throw new SourceIntegrationError(`GitHub API response is too large for ${path}`);
        }
      }
    } catch (error) {
      if (error instanceof SourceIntegrationError) {
        throw error;
      }
      const errorName = error && error.name ? error.name : 'Error';
      throw new SourceIntegrationError(`GitHub API request failed for ${path}: ${errorName}`);
    }
    try {
      const text = new TextDecoder('utf-8', {fatal: true}).decode(bodyBuffer);
      return JSON.parse(text);
    } catch {
      throw new SourceIntegrationError(`GitHub API returned invalid JSON for ${path}`);
    }
  }

  async getAll(path, {collection = null, query = null} = {}) {
    const items = [];
    for (let page = 1; page <= 100; page += 1) {
      const pageQuery = {
        ...(query ?? {}),
        per_page: String(PER_PAGE),
        page: String(page),
      };
      const document = await this.get(path, pageQuery);
      let batch;
      let total = null;
      if (collection === null) {
        if (!Array.isArray(document)) {
          throw new SourceIntegrationError(`GitHub API response for ${path} must be an array`);
        }
        batch = document;
      } else {
        const optionalKeys = isPlainObject(document)
          ? Object.keys(document).filter(key => key !== 'total_count' && key !== collection)
          : [];
        const root = exactObject(
          document,
          `GitHub API response for ${path}`,
          ['total_count', collection],
          optionalKeys,
        );
        total = exactInteger(root.total_count, `${path}.total_count`);
        batch = root[collection];
        if (!Array.isArray(batch)) {
          throw new SourceIntegrationError(`${path}.${collection} must be an array`);
        }
      }
      items.push(...batch);
      if (batch.length < PER_PAGE || (total !== null && items.length >= total)) {
        return items;
      }
    }
    throw new SourceIntegrationError(`GitHub API pagination exceeded 100 pages for ${path}`);
  }
}

export function apiPath(repository, suffix) {
  return `/repos/${repository}/${suffix}`;
}

export async function requireExactDefaultBranchHead(api, contract, commit) {
  const defaultBranch = encodeURIComponent(contract.defaultBranch);
  const comparison = await api.get(
    apiPath(contract.repository, `compare/${commit}...${defaultBranch}`),
    {per_page: '1'},
  );
  const comparisonOptional = isPlainObject(comparison)
    ? Object.keys(comparison).filter(key => key !== 'status' && key !== 'base_commit')
    : [];
  const root = exactObject(comparison, 'compare response', ['status', 'base_commit'], comparisonOptional);
  const baseOptional = isPlainObject(root.base_commit)
    ? Object.keys(root.base_commit).filter(key => key !== 'sha')
    : [];
  const base = exactObject(root.base_commit, 'compare response.base_commit', ['sha'], baseOptional);
  if (base.sha !== commit) {
    throw new SourceIntegrationError('GitHub compare authority returned another base commit');
  }
  const allowedStatuses = contract.requireDefaultBranchHead
    ? new Set(['identical'])
    : new Set(['ahead', 'identical']);
  if (!allowedStatuses.has(root.status)) {
    throw new SourceIntegrationError('release commit is not the exact default-branch head');
  }
}

export function selectIntegratingPullRequest(pullRequests, contract, commit) {
  const matches = [];
  for (let index = 0; index < pullRequests.length; index += 1) {
    const raw = pullRequests[index];
    if (!isPlainObject(raw)) {
      throw new SourceIntegrationError(`associated pull request ${index} must be an object`);
    }
    const base = raw.base;
    if (
      raw.state === 'closed'
      && raw.merged_at !== null
      && raw.merged_at !== undefined
      && raw.draft === false
      && raw.merge_commit_sha === commit
      && isPlainObject(base)
      && base.ref === contract.defaultBranch
    ) {
      matches.push(raw);
    }
  }
  if (matches.length !== 1) {
    throw new SourceIntegrationError('exactly one reviewed pull request must introduce the release commit');
  }
  const pullRequest = matches[0];
  exactInteger(pullRequest.number, 'pull request.number', {minimum: 1});
  const head = pullRequest.head;
  if (!isPlainObject(head)) {
    throw new SourceIntegrationError('pull request.head must be an object');
  }
  try {
    releaseReliability.safeString(head.sha, 'pull request.head.sha', releaseReliability.COMMIT_PATTERN);
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new SourceIntegrationError(error.message);
    }
    throw error;
  }
  const user = pullRequest.user;
  if (!isPlainObject(user)) {
    throw new SourceIntegrationError('pull request.user must be an object');
  }
  nonemptyString(user.login, 'pull request.user.login', {maximum: 100});
  return pullRequest;
}

export function currentDecisiveReviews(reviews) {
  const current = new Map();
  for (let index = 0; index < reviews.length; index += 1) {
    const raw = reviews[index];
    if (!isPlainObject(raw)) {
      throw new SourceIntegrationError(`pull request review ${index} must be an object`);
    }
    if (!REVIEW_STATES.has(raw.state)) {
      continue;
    }
    const user = raw.user;
    if (!isPlainObject(user)) {
      throw new SourceIntegrationError(`pull request review ${index}.user must be an object`);
    }
    const login = nonemptyString(user.login, `pull request review ${index}.user.login`, {maximum: 100}).toLowerCase();
    exactInteger(raw.id, `pull request review ${index}.id`, {minimum: 1});
    // GitHub documents this endpoint as chronological; overwriting preserves latest decisive state.
    current.set(login, raw);
  }
  return current;
}

export function approvedReviews(reviews, pullRequest, contract) {
  const current = currentDecisiveReviews(reviews);
  for (const review of current.values()) {
    if (review.state === 'CHANGES_REQUESTED') {
      throw new SourceIntegrationError('pull request has an outstanding change request');
    }
  }
  const author = pullRequest.user.login.toLowerCase();
  const headCommit = pullRequest.head.sha;
  const approved = [];
  for (const [login, review] of current.entries()) {
    const user = review.user;
    if (
      review.state !== 'APPROVED'
      || login === author
      || user.type === 'Bot'
      || login.endsWith('[bot]')
      || !contract.allowedAuthorAssociations.has(review.author_association)
      || review.commit_id !== headCommit
    ) {
      continue;
    }
    approved.push(review);
  }
  if (approved.length < contract.minimumApprovals) {
    throw new SourceIntegrationError('pull request lacks a current human approval for its exact head commit');
  }
  return approved.sort((left, right) => left.id - right.id);
}

export function selectHostedCiRun(runs, contract, commit) {
  const relevant = [];
  for (let index = 0; index < runs.length; index += 1) {
    const raw = runs[index];
    if (!isPlainObject(raw)) {
      throw new SourceIntegrationError(`workflow run ${index} must be an object`);
    }
    if (raw.name === contract.workflowName) {
      relevant.push(raw);
    }
  }
  if (relevant.length === 0) {
    throw new SourceIntegrationError('required hosted CI workflow has no exact-commit run');
  }
  if (contract.rejectMultipleRuns && relevant.length !== 1) {
    throw new SourceIntegrationError('required hosted CI workflow has multiple unchanged-commit runs');
  }
  if (relevant.some(run => run.conclusion !== 'success')) {
    throw new SourceIntegrationError('required hosted CI has a non-success unchanged-commit run');
  }
  const run = relevant.at(-1);
  const required = {
    status: 'completed',
    conclusion: 'success',
    event: contract.workflowEvent,
    head_branch: contract.defaultBranch,
    head_sha: commit,
    path: contract.workflowPath,
  };
  for (const [key, expected] of Object.entries(required)) {
    if (run[key] !== expected) {
      throw new SourceIntegrationError(`hosted CI run ${key} does not match the qualification contract`);
    }
  }
  const runId = exactInteger(run.id, 'hosted CI run.id', {minimum: 1});
  const runAttempt = exactInteger(run.run_attempt, 'hosted CI run.run_attempt', {minimum: 1});
  if (contract.rejectReruns && runAttempt !== 1) {
    throw new SourceIntegrationError('hosted CI reruns cannot qualify unchanged source');
  }
  run.id = runId;
  run.run_attempt = runAttempt;
  return run;
}

export function validateHostedJobs(jobs, contract) {
  const states = new Map();
  for (let index = 0; index < jobs.length; index += 1) {
    const raw = jobs[index];
    if (!isPlainObject(raw)) {
      throw new SourceIntegrationError(`hosted CI job ${index} must be an object`);
    }
    const name = nonemptyString(raw.name, `hosted CI job ${index}.name`, {maximum: 160});
    const list = states.get(name) ?? [];
    list.push(raw.conclusion ?? null);
    states.set(name, list);
  }
  for (const required of contract.requiredJobs) {
    const conclusions = states.get(required);
    if (!conclusions || conclusions.length !== 1 || conclusions[0] !== 'success') {
      throw new SourceIntegrationError(`hosted CI job ${required} must run exactly once and pass`);
    }
  }
  // A job scoped to pull requests skips on a push; it did not fail.
  for (const values of states.values()) {
    if (values.some(conclusion => conclusion !== 'success' && conclusion !== 'skipped')) {
      throw new SourceIntegrationError('hosted CI contains a non-success job');
    }
  }
  return [...states.entries()]
    .filter(([, values]) => values.includes('success'))
    .map(([name]) => name)
    .sort(compareCodePoints);
}

export async function validateUniqueProducerRun(api, contract, commit, {runId, runAttempt}) {
  const workflowId = encodeURIComponent(basename(contract.producerWorkflowPath));
  const runs = await api.getAll(
    apiPath(contract.repository, `actions/workflows/${workflowId}/runs`),
    {
      collection: 'workflow_runs',
      query: {event: contract.producerWorkflowEvent},
    },
  );
  const title = `Source integration ${commit}`;
  const matching = [];
  for (let index = 0; index < runs.length; index += 1) {
    const raw = runs[index];
    if (!isPlainObject(raw)) {
      throw new SourceIntegrationError(`source integration producer run ${index} must be an object`);
    }
    if (raw.display_title === title) {
      matching.push(raw);
    }
  }
  if (matching.length !== 1) {
    throw new SourceIntegrationError('source integration qualification must have one unique dispatch');
  }
  const run = matching[0];
  const expected = {
    id: runId,
    name: contract.producerWorkflowName,
    path: contract.producerWorkflowPath,
    event: contract.producerWorkflowEvent,
    head_branch: contract.defaultBranch,
    head_sha: commit,
    run_attempt: runAttempt,
    status: 'in_progress',
    conclusion: null,
  };
  for (const [key, value] of Object.entries(expected)) {
    if ((run[key] ?? null) !== value) {
      throw new SourceIntegrationError(`source integration producer ${key} does not match this dispatch`);
    }
  }
  if (runAttempt !== 1) {
    throw new SourceIntegrationError('source integration producer reruns cannot qualify unchanged source');
  }
  return run;
}

export async function collectAuthority(
  api,
  contract,
  commit,
  release,
  {collectedAt, producerRunId = null, producerRunAttempt = null},
) {
  let producer = null;
  if (producerRunId !== null || producerRunAttempt !== null) {
    if (producerRunId === null || producerRunAttempt === null) {
      throw new SourceIntegrationError('producer run identity must be complete');
    }
    producer = await validateUniqueProducerRun(api, contract, commit, {
      runId: producerRunId,
      runAttempt: producerRunAttempt,
    });
  }
  await requireExactDefaultBranchHead(api, contract, commit);
  const pulls = await api.getAll(apiPath(contract.repository, `commits/${commit}/pulls`));
  const pullRequest = selectIntegratingPullRequest(pulls, contract, commit);
  const pullNumber = pullRequest.number;
  const reviews = await api.getAll(apiPath(contract.repository, `pulls/${pullNumber}/reviews`));
  const approvals = approvedReviews(reviews, pullRequest, contract);

  const runs = await api.getAll(
    apiPath(contract.repository, 'actions/runs'),
    {
      collection: 'workflow_runs',
      query: {head_sha: commit},
    },
  );
  const run = selectHostedCiRun(runs, contract, commit);
  const jobs = await api.getAll(
    apiPath(contract.repository, `actions/runs/${run.id}/jobs`),
    {
      collection: 'jobs',
      query: {filter: 'all'},
    },
  );
  const jobNames = validateHostedJobs(jobs, contract);

  const authority = {
    schemaVersion: AUTHORITY_SCHEMA_VERSION,
    kind: 'source-integration-authority',
    collectedAt,
    release,
    repository: contract.repository,
    pullRequest: {
      number: pullNumber,
      baseBranch: contract.defaultBranch,
      headCommit: pullRequest.head.sha,
      mergeCommit: commit,
      approvalCount: approvals.length,
      approvedReviewIDs: approvals.map(review => review.id),
    },
    hostedCI: {
      workflowName: contract.workflowName,
      workflowPath: contract.workflowPath,
      runID: run.id,
      runAttempt: run.run_attempt,
      event: contract.workflowEvent,
      headBranch: contract.defaultBranch,
      headCommit: commit,
      jobs: jobNames,
    },
  };
  if (producer !== null) {
    authority.producer = {
      workflowName: contract.producerWorkflowName,
      workflowPath: contract.producerWorkflowPath,
      runID: producerRunId,
      runAttempt: producerRunAttempt,
    };
  }
  return authority;
}

export function releaseIdentity(version, build, commit) {
  try {
    return {
      version: releaseReliability.safeString(version, 'release.version', releaseReliability.VERSION_PATTERN),
      build: releaseReliability.safeString(build, 'release.build', releaseReliability.BUILD_PATTERN),
      commit: releaseReliability.safeString(commit, 'release.commit', releaseReliability.COMMIT_PATTERN),
    };
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new SourceIntegrationError(error.message);
    }
    throw error;
  }
}

export function qualificationReceipt(release, {collectedAt, authoritySha256}) {
  const expected = releaseReliability.QUALIFICATION_RECEIPTS['source-integration'].proofs;
  let receipt;
  try {
    receipt = {
      schemaVersion: releaseReliability.RECEIPT_SCHEMA_VERSION,
      kind: 'qualification',
      scope: 'source-integration',
      authoritySHA256: releaseReliability.safeString(
        authoritySha256,
        'source integration authority digest',
        releaseReliability.DIGEST_PATTERN,
      ),
      collectedAt,
      release,
      proofs: expected.map(identifier => ({id: identifier, state: 'pass'})),
    };
    releaseReliability.validateQualificationReceipt(receipt, 'source integration qualification receipt');
  } catch (error) {
    if (error instanceof releaseReliability.ReliabilityError) {
      throw new SourceIntegrationError(error.message);
    }
    throw error;
  }
  return receipt;
}

export function exactCheckout(commit) {
  const headResult = spawnSync('git', ['rev-parse', 'HEAD'], {cwd: ROOT, encoding: 'utf8'});
  if (headResult.error || headResult.status !== 0) {
    throw new SourceIntegrationError('could not inspect checked-out Git commit');
  }
  if (headResult.stdout.trim() !== commit) {
    throw new SourceIntegrationError('checked-out Git commit does not match release commit');
  }
  const statusResult = spawnSync('git', ['status', '--porcelain', '--untracked-files=all'], {
    cwd: ROOT,
    encoding: 'utf8',
  });
  if (statusResult.error || statusResult.status !== 0) {
    throw new SourceIntegrationError('could not inspect Git worktree status');
  }
  if (statusResult.stdout) {
    throw new SourceIntegrationError('source integration requires a clean tracked checkout');
  }
}

export function prepareOutput(inputPath) {
  const output = resolve(releaseReliability.expandHome(inputPath));
  if (existsSync(output)) {
    throw new SourceIntegrationError(`source integration output already exists: ${output}`);
  }
  mkdirSync(output, {recursive: true, mode: 0o700});
  chmodSync(output, 0o700);
  return output;
}

export function writeJson(filePath, document) {
  const temporary = join(dirname(filePath), `.${basename(filePath)}.tmp-${process.pid}`);
  let fd = null;
  try {
    fd = openSync(temporary, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    const data = Buffer.from(`${canonicalJson(document, 2)}\n`, 'utf8');
    let offset = 0;
    while (offset < data.length) {
      offset += writeSync(fd, data, offset, data.length - offset);
    }
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    renameSync(temporary, filePath);
    chmodSync(filePath, 0o600);
  } finally {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore close failure during cleanup.
      }
    }
    try {
      unlinkSync(temporary);
    } catch {
      // Ignore already renamed or absent temp file.
    }
  }
}

export function publishOutput(inputPath, authority, receipt, {writeJsonImpl = writeJson} = {}) {
  const output = resolve(releaseReliability.expandHome(inputPath));
  const parent = dirname(output);
  mkdirSync(parent, {recursive: true});
  const lock = join(parent, `.${basename(output)}.publish.lock`);
  try {
    const fd = openSync(lock, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    closeSync(fd);
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      throw new SourceIntegrationError(`source integration publication is already in progress: ${output}`);
    }
    throw error;
  }
  const staging = join(parent, `.${basename(output)}.${randomUUID()}`);
  try {
    if (existsSync(output)) {
      throw new SourceIntegrationError(`source integration output already exists: ${output}`);
    }
    const prepared = prepareOutput(staging);
    writeJsonImpl(join(prepared, 'authority.json'), authority);
    writeJsonImpl(join(prepared, 'qualification.json'), receipt);
    if (existsSync(output)) {
      throw new SourceIntegrationError(`source integration output already exists: ${output}`);
    }
    renameSync(prepared, output);
  } catch (error) {
    rmSync(staging, {recursive: true, force: true});
    throw error;
  } finally {
    try {
      unlinkSync(lock);
    } catch {
      // Ignore cleanup failure for lock file.
    }
  }
  return output;
}

export function requireGithubEnvironment(contract, env = process.env) {
  if (env.GITHUB_ACTIONS !== 'true') {
    throw new SourceIntegrationError('source integration receipt owner is GitHub Actions');
  }
  if (env.GITHUB_EVENT_NAME !== 'workflow_dispatch') {
    throw new SourceIntegrationError('source integration qualification requires workflow_dispatch');
  }
  if (env.GITHUB_REPOSITORY !== contract.repository) {
    throw new SourceIntegrationError('GitHub repository does not match the contract');
  }
  const expectedRef = `refs/heads/${contract.defaultBranch}`;
  if (env.GITHUB_REF !== expectedRef) {
    throw new SourceIntegrationError('GitHub dispatch must run from the default branch');
  }
  if (env.GITHUB_WORKFLOW !== contract.producerWorkflowName) {
    throw new SourceIntegrationError('GitHub workflow does not match the producer');
  }
  const token = env.GITHUB_TOKEN ?? '';
  if (!token) {
    throw new SourceIntegrationError('GITHUB_TOKEN is required');
  }
  const apiURL = env.GITHUB_API_URL ?? '';
  if (apiURL !== contract.apiURL) {
    throw new SourceIntegrationError('GITHUB_API_URL does not match the contract');
  }
  const rawRunId = env.GITHUB_RUN_ID ?? '0';
  const rawRunAttempt = env.GITHUB_RUN_ATTEMPT ?? '0';
  if (!/^-?\d+$/.test(rawRunId) || !/^-?\d+$/.test(rawRunAttempt)) {
    throw new SourceIntegrationError('GitHub run identity must contain positive integers');
  }
  const runId = exactInteger(Number(rawRunId), 'GITHUB_RUN_ID', {minimum: 1});
  const runAttempt = exactInteger(Number(rawRunAttempt), 'GITHUB_RUN_ATTEMPT', {minimum: 1});
  if (runAttempt !== 1) {
    throw new SourceIntegrationError('source integration producer reruns cannot qualify unchanged source');
  }
  return [apiURL, token, runId, runAttempt];
}

export function requireExactDispatchSource(commit, {env = process.env, checkout = exactCheckout} = {}) {
  if (env.GITHUB_SHA !== commit) {
    throw new SourceIntegrationError('GitHub dispatch source does not match the release commit');
  }
  checkout(commit);
}

export function parseArguments(argv) {
  const options = {version: null, build: null, commit: null, output: null};
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!Object.prototype.hasOwnProperty.call(CLI_FLAGS, token)) {
      throw new SourceIntegrationError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= argv.length) {
      throw new SourceIntegrationError(`option ${token} requires a value`);
    }
    options[CLI_FLAGS[token]] = argv[index + 1];
    index += 1;
  }
  for (const field of ['version', 'build', 'commit', 'output']) {
    if (options[field] === null) {
      throw new SourceIntegrationError(`missing required option: --${field}`);
    }
  }
  return options;
}

export async function execute(options, {stdout = process.stdout, env = process.env, fetchImpl = fetch} = {}) {
  const contract = loadContract();
  const release = releaseIdentity(options.version, options.build, options.commit);
  const [apiURL, token, runId, runAttempt] = requireGithubEnvironment(contract, env);
  requireExactDispatchSource(release.commit, {env});
  const client = new GitHubRESTClient({
    apiURL,
    token,
    apiVersion: contract.apiVersion,
    fetchImpl,
  });
  const collectedAt = utcNow();
  const authority = await collectAuthority(client, contract, release.commit, release, {
    collectedAt,
    producerRunId: runId,
    producerRunAttempt: runAttempt,
  });
  const receipt = qualificationReceipt(release, {
    collectedAt,
    authoritySha256: releaseReliability.canonicalDocumentSha256(authority),
  });
  const output = publishOutput(options.output, authority, receipt);
  stdout.write(`Source integration qualification passed -> ${output}\n`);
  return 0;
}

export async function main(
  argv = process.argv.slice(2),
  {stdout = process.stdout, stderr = process.stderr, env = process.env, fetchImpl = fetch} = {},
) {
  try {
    return await execute(parseArguments(argv), {stdout, env, fetchImpl});
  } catch (error) {
    if (error instanceof SourceIntegrationError || (error && typeof error.code === 'string')) {
      stderr.write(`error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = await main();
}
