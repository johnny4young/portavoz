import assert from 'node:assert/strict';
import {
  existsSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {tmpdir} from 'node:os';
import {basename, join} from 'node:path';
import {test} from 'node:test';
import * as sourceIntegration from './source_integration_qualification.mjs';

const VERSION = '1.0.0';
const BUILD = '202608260001';
const COMMIT = 'a'.repeat(40);
const HEAD_COMMIT = 'b'.repeat(40);

function makeReview({reviewId = 501, login = 'reviewer', state = 'APPROVED'} = {}) {
  return {
    id: reviewId,
    state,
    user: {login, type: 'User'},
    author_association: 'COLLABORATOR',
    commit_id: HEAD_COMMIT,
  };
}

class FakeGitHubAuthority {
  constructor({comparison, pulls, reviews, producerRuns, runs, jobs}) {
    this.comparison = comparison;
    this.pulls = pulls;
    this.reviews = reviews;
    this.producerRuns = producerRuns;
    this.runs = runs;
    this.jobs = jobs;
    this.queries = [];
  }

  async get(path, query = null) {
    if (path.includes('/compare/')) {
      return structuredClone(this.comparison);
    }
    throw new Error(`unexpected GitHub GET: ${path} ${JSON.stringify(query)}`);
  }

  async getAll(path, {collection = null, query = null} = {}) {
    this.queries.push([path, collection, structuredClone(query)]);
    if (path.includes('/commits/') && path.endsWith('/pulls')) {
      return structuredClone(this.pulls);
    }
    if (path.endsWith('/reviews')) {
      return structuredClone(this.reviews);
    }
    if (path.includes('/actions/workflows/') && path.endsWith('/runs')) {
      return structuredClone(this.producerRuns);
    }
    if (path.endsWith('/actions/runs')) {
      return structuredClone(this.runs);
    }
    if (path.endsWith('/jobs')) {
      return structuredClone(this.jobs);
    }
    throw new Error(`unexpected paginated GitHub GET: ${path} ${JSON.stringify(query)}`);
  }
}

function loadDefaults() {
  const contractDocument = JSON.parse(readFileSync(sourceIntegration.DEFAULT_CONTRACT, 'utf8'));
  const contract = sourceIntegration.loadContract();
  const release = sourceIntegration.releaseIdentity(VERSION, BUILD, COMMIT);
  return {contractDocument, contract, release};
}

function goodApi(contract) {
  return new FakeGitHubAuthority({
    comparison: {
      status: 'identical',
      base_commit: {sha: COMMIT},
    },
    pulls: [
      {
        number: 42,
        state: 'closed',
        merged_at: '2026-08-25T23:50:00Z',
        draft: false,
        merge_commit_sha: COMMIT,
        base: {ref: 'main'},
        head: {sha: HEAD_COMMIT},
        user: {login: 'author'},
      },
    ],
    reviews: [makeReview()],
    producerRuns: [
      {
        id: 900,
        name: 'Source integration evidence',
        display_title: `Source integration ${COMMIT}`,
        path: '.github/workflows/source-integration-evidence.yml',
        event: 'workflow_dispatch',
        head_branch: 'main',
        head_sha: COMMIT,
        run_attempt: 1,
        status: 'in_progress',
        conclusion: null,
      },
    ],
    runs: [
      {
        id: 101,
        name: 'CI',
        status: 'completed',
        conclusion: 'success',
        event: 'push',
        head_branch: 'main',
        head_sha: COMMIT,
        path: '.github/workflows/ci.yml',
        run_attempt: 1,
      },
    ],
    jobs: contract.requiredJobs.map(name => ({name, conclusion: 'success'})),
  });
}

function collect(api, {contract, release}) {
  return sourceIntegration.collectAuthority(api, contract, COMMIT, release, {
    collectedAt: '2026-08-26T00:00:00Z',
    producerRunId: 900,
    producerRunAttempt: 1,
  });
}

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'source-integration-'));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

test('exact checkout includes untracked source', () => {
  const source = readFileSync(new URL('./source_integration_qualification.mjs', import.meta.url), 'utf8');
  assert.ok(source.includes('--untracked-files=all'));
  assert.ok(!source.includes('--untracked-files=no'));
});

test('tracked contract freezes review and hosted CI authority', () => {
  const {contractDocument, contract} = loadDefaults();
  assert.equal(contractDocument.schemaVersion, 1);
  assert.equal(contractDocument.kind, 'source-integration-qualification-contract');
  assert.equal(contract.repository, 'johnny4young/portavoz');
  assert.equal(contract.defaultBranch, 'main');
  assert.equal(contract.requireDefaultBranchHead, true);
  assert.equal(contract.apiURL, 'https://api.github.com');
  assert.equal(contract.minimumApprovals, 1);
  assert.equal(contract.workflowName, 'CI');
  assert.equal(contract.producerWorkflowName, 'Source integration evidence');
  assert.deepEqual(
    [...contract.requiredJobs],
    ['build-and-test', 'ios-portability', 'lint', 'repository-hygiene'],
  );
  assert.equal(contract.rejectMultipleRuns, true);
  assert.equal(contract.rejectReruns, true);
});

test('exact reviewed merge and first-pass hosted CI qualify', async () => {
  const defaults = loadDefaults();
  const api = goodApi(defaults.contract);
  const authority = await collect(api, defaults);
  const receipt = sourceIntegration.qualificationReceipt(defaults.release, {
    collectedAt: '2026-08-26T00:00:00Z',
    authoritySha256: sourceIntegration.releaseReliability.canonicalDocumentSha256(authority),
  });

  assert.equal(authority.pullRequest.number, 42);
  assert.equal(authority.pullRequest.approvalCount, 1);
  assert.equal(authority.hostedCI.runAttempt, 1);
  assert.equal(authority.producer.runID, 900);
  const hostedRunQueries = api.queries
    .filter(([path, collection]) => path.endsWith('/actions/runs') && collection === 'workflow_runs')
    .map(([, , query]) => query);
  assert.deepEqual(hostedRunQueries, [{head_sha: COMMIT}]);
  assert.deepEqual(receipt.proofs, [
    {id: 'reviewed', state: 'pass'},
    {id: 'hosted-ci', state: 'pass'},
  ]);
  assert.equal(
    receipt.authoritySHA256,
    sourceIntegration.releaseReliability.canonicalDocumentSha256(authority),
  );
  const serialized = JSON.stringify(authority);
  for (const privateOrContentKey of [
    'reviewer',
    'author-login',
    'pull request body',
    'pull request title',
    'transcript',
    'prompt',
  ]) {
    assert.ok(!serialized.includes(privateOrContentKey), `unexpected token: ${privateOrContentKey}`);
  }
});

test('outputs are new, owner-only and atomically written', async () => {
  const defaults = loadDefaults();
  const authority = await sourceIntegration.collectAuthority(
    goodApi(defaults.contract),
    defaults.contract,
    COMMIT,
    defaults.release,
    {collectedAt: '2026-08-26T00:00:00Z'},
  );
  const receipt = sourceIntegration.qualificationReceipt(defaults.release, {
    collectedAt: '2026-08-26T00:00:00Z',
    authoritySha256: sourceIntegration.releaseReliability.canonicalDocumentSha256(authority),
  });

  withTempDir(directory => {
    const output = join(directory, 'source-integration');
    const prepared = sourceIntegration.publishOutput(output, authority, receipt);
    assert.equal(statSync(prepared).mode & 0o777, 0o700);
    assert.equal(statSync(join(prepared, 'qualification.json')).mode & 0o777, 0o600);
    assert.equal(statSync(join(prepared, 'authority.json')).mode & 0o777, 0o600);
    assert.throws(
      () => sourceIntegration.publishOutput(output, authority, receipt),
      error => error instanceof sourceIntegration.SourceIntegrationError && /output already exists/.test(error.message),
    );
  });
});

test('atomic publication leaves no partial output', () => {
  withTempDir(root => {
    const output = join(root, 'source-integration');
    const failSecond = (filePath, document) => {
      if (basename(filePath) === 'qualification.json') {
        const error = new Error('simulated publication failure');
        error.code = 'EIO';
        throw error;
      }
      sourceIntegration.writeJson(filePath, document);
    };

    assert.throws(
      () => sourceIntegration.publishOutput(
        output,
        {schemaVersion: 1},
        {schemaVersion: 1},
        {writeJsonImpl: failSecond},
      ),
      /simulated publication failure/,
    );
    assert.equal(existsSync(output), false);
    assert.deepEqual(
      readdirSync(root).filter(entry => entry.startsWith('.source-integration.')),
      [],
    );
  });
});

test('atomic publication rejects an active publisher', () => {
  withTempDir(root => {
    const output = join(root, 'source-integration');
    const lock = join(root, '.source-integration.publish.lock');
    writeFileSync(lock, 'content-free reservation', 'utf8');

    assert.throws(
      () => sourceIntegration.publishOutput(output, {schemaVersion: 1}, {schemaVersion: 1}),
      error => error instanceof sourceIntegration.SourceIntegrationError
        && /publication is already in progress/.test(error.message),
    );
    assert.equal(existsSync(output), false);
    assert.equal(existsSync(lock), true);
  });
});

test('api transport truncation fails closed without a raw exception', async () => {
  const {contract} = loadDefaults();
  const client = new sourceIntegration.GitHubRESTClient({
    apiURL: contract.apiURL,
    token: 'test-token',
    apiVersion: contract.apiVersion,
    fetchImpl: async () => {
      throw new TypeError('terminated');
    },
  });

  await assert.rejects(
    () => client.get('/repos/johnny4young/portavoz'),
    error => error instanceof sourceIntegration.SourceIntegrationError && /GitHub API request failed/.test(error.message),
  );
});

test('diverged release commit is rejected', async () => {
  const defaults = loadDefaults();
  const api = goodApi(defaults.contract);
  api.comparison.status = 'diverged';
  await assert.rejects(
    () => collect(api, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /not the exact default-branch head/.test(error.message),
  );
});

test('stale default-branch ancestor is rejected', async () => {
  const defaults = loadDefaults();
  const api = goodApi(defaults.contract);
  api.comparison.status = 'ahead';
  await assert.rejects(
    () => collect(api, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /not the exact default-branch head/.test(error.message),
  );
});

test('exactly one merged default-branch pull request is required', async () => {
  const defaults = loadDefaults();
  const mutations = [
    pull => { pull.merged_at = null; },
    pull => { pull.merge_commit_sha = 'c'.repeat(40); },
    pull => { pull.base.ref = 'release'; },
    pull => { pull.draft = true; },
  ];
  for (const mutate of mutations) {
    const api = goodApi(defaults.contract);
    mutate(api.pulls[0]);
    await assert.rejects(
      () => collect(api, defaults),
      error => error instanceof sourceIntegration.SourceIntegrationError
        && /exactly one reviewed pull request/.test(error.message),
    );
  }
});

test('approval must be current, human and for exact pull head', async () => {
  const defaults = loadDefaults();
  const mutations = [
    review => { review.commit_id = 'c'.repeat(40); },
    review => { review.user.login = 'robot[bot]'; review.user.type = 'Bot'; },
    review => { review.user.login = 'author'; },
    review => { review.author_association = 'NONE'; },
    review => { review.state = 'DISMISSED'; },
  ];
  for (const mutate of mutations) {
    const api = goodApi(defaults.contract);
    mutate(api.reviews[0]);
    await assert.rejects(
      () => collect(api, defaults),
      error => error instanceof sourceIntegration.SourceIntegrationError
        && /lacks a current human approval/.test(error.message),
    );
  }
});

test('outstanding change request blocks even with an approval', async () => {
  const defaults = loadDefaults();
  const api = goodApi(defaults.contract);
  api.reviews.push(makeReview({reviewId: 502, login: 'second-reviewer', state: 'CHANGES_REQUESTED'}));
  await assert.rejects(
    () => collect(api, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /outstanding change request/.test(error.message),
  );
});

test('comment after approval does not erase decisive state', async () => {
  const defaults = loadDefaults();
  const api = goodApi(defaults.contract);
  api.reviews.push(makeReview({reviewId: 503, state: 'COMMENTED'}));
  const authority = await collect(api, defaults);
  assert.equal(authority.pullRequest.approvalCount, 1);
});

test('multiple or failed unchanged CI runs are rejected', async () => {
  const defaults = loadDefaults();

  const duplicate = goodApi(defaults.contract);
  duplicate.runs.push({...structuredClone(duplicate.runs[0]), id: 102});
  await assert.rejects(
    () => collect(duplicate, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /multiple unchanged-commit runs/.test(error.message),
  );

  const failed = goodApi(defaults.contract);
  failed.runs[0].conclusion = 'failure';
  await assert.rejects(
    () => collect(failed, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /non-success unchanged-commit run/.test(error.message),
  );

  const inProgress = goodApi(defaults.contract);
  inProgress.runs.push({...structuredClone(inProgress.runs[0]), id: 103, status: 'in_progress', conclusion: null});
  await assert.rejects(
    () => collect(inProgress, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /multiple unchanged-commit runs/.test(error.message),
  );
});

test('duplicate or rerun producer cannot emit another receipt', async () => {
  const defaults = loadDefaults();

  const duplicate = goodApi(defaults.contract);
  duplicate.producerRuns.push({...structuredClone(duplicate.producerRuns[0]), id: 901});
  await assert.rejects(
    () => collect(duplicate, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError && /one unique dispatch/.test(error.message),
  );

  const rerun = goodApi(defaults.contract);
  rerun.producerRuns[0].run_attempt = 2;
  await assert.rejects(
    () => collect(rerun, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError && /does not match this dispatch/.test(error.message),
  );
});

test('producer run must be the exact main commit', async () => {
  const defaults = loadDefaults();
  for (const [key, value] of [
    ['head_branch', 'feature'],
    ['head_sha', 'c'.repeat(40)],
  ]) {
    const api = goodApi(defaults.contract);
    api.producerRuns[0][key] = value;
    await assert.rejects(
      () => collect(api, defaults),
      error => error instanceof sourceIntegration.SourceIntegrationError
        && new RegExp(`producer ${key} does not match`).test(error.message),
    );
  }
});

test('ci rerun cannot replace first-pass evidence', async () => {
  const defaults = loadDefaults();
  const api = goodApi(defaults.contract);
  api.runs[0].run_attempt = 2;
  await assert.rejects(
    () => collect(api, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError && /reruns cannot qualify/.test(error.message),
  );
});

test('a pull-request job may skip on push and nothing else may', async () => {
  const defaults = loadDefaults();
  const skipped = goodApi(defaults.contract);
  skipped.jobs.push({name: 'gate', conclusion: 'skipped'});
  const authority = await collect(skipped, defaults);
  assert.ok(!authority.hostedCI.jobs.includes('gate'));

  for (const conclusion of ['failure', 'cancelled', 'timed_out', 'neutral', 'action_required', null]) {
    const other = goodApi(defaults.contract);
    other.jobs.push({name: 'gate', conclusion});
    await assert.rejects(
      () => collect(other, defaults),
      error => error instanceof sourceIntegration.SourceIntegrationError && /non-success job/.test(error.message),
    );
  }
});

test('a required job may not skip', async () => {
  const defaults = loadDefaults();
  for (const required of ['build-and-test', 'ios-portability', 'lint', 'repository-hygiene']) {
    const api = goodApi(defaults.contract);
    api.jobs.find(job => job.name === required).conclusion = 'skipped';
    await assert.rejects(
      () => collect(api, defaults),
      error => error instanceof sourceIntegration.SourceIntegrationError
        && new RegExp(`${required} must run`).test(error.message),
    );
  }
});

test('every required ci job must run once and pass', async () => {
  const defaults = loadDefaults();
  const missing = goodApi(defaults.contract);
  missing.jobs = missing.jobs.filter(job => job.name !== 'ios-portability');
  await assert.rejects(
    () => collect(missing, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /ios-portability must run exactly once and pass/.test(error.message),
  );

  const duplicate = goodApi(defaults.contract);
  duplicate.jobs.push({name: 'repository-hygiene', conclusion: 'success'});
  await assert.rejects(
    () => collect(duplicate, defaults),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /repository-hygiene must run exactly once and pass/.test(error.message),
  );
});

test('runner has no caller-supplied contract or proof state', () => {
  const {contract} = loadDefaults();
  assert.deepEqual(
    new Set(Object.values(sourceIntegration.CLI_FLAGS)),
    new Set(['version', 'build', 'commit', 'output']),
  );
  assert.throws(
    () => sourceIntegration.requireGithubEnvironment(contract, {}),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /receipt owner is GitHub Actions/.test(error.message),
  );
});

test('dispatch environment requires exact main first attempt', () => {
  const {contract} = loadDefaults();
  const environment = {
    GITHUB_ACTIONS: 'true',
    GITHUB_EVENT_NAME: 'workflow_dispatch',
    GITHUB_REPOSITORY: contract.repository,
    GITHUB_REF: 'refs/heads/main',
    GITHUB_WORKFLOW: contract.producerWorkflowName,
    GITHUB_TOKEN: 'test-token',
    GITHUB_API_URL: contract.apiURL,
    GITHUB_RUN_ID: '900',
    GITHUB_RUN_ATTEMPT: '1',
  };
  const [apiURL, token, runId, runAttempt] = sourceIntegration.requireGithubEnvironment(contract, environment);
  assert.equal(apiURL, 'https://api.github.com');
  assert.equal(token, 'test-token');
  assert.deepEqual([runId, runAttempt], [900, 1]);

  for (const [key, value, pattern] of [
    ['GITHUB_REF', 'refs/heads/feature', /default branch/],
    ['GITHUB_RUN_ATTEMPT', '2', /reruns cannot qualify/],
  ]) {
    assert.throws(
      () => sourceIntegration.requireGithubEnvironment(contract, {...environment, [key]: value}),
      error => error instanceof sourceIntegration.SourceIntegrationError && pattern.test(error.message),
    );
  }
});

test('dispatch sha and checked-out head must match release', () => {
  let calledWith = null;
  assert.throws(
    () => sourceIntegration.requireExactDispatchSource(COMMIT, {
      env: {GITHUB_SHA: 'c'.repeat(40)},
      checkout: commit => { calledWith = commit; },
    }),
    error => error instanceof sourceIntegration.SourceIntegrationError
      && /dispatch source does not match/.test(error.message),
  );
  assert.equal(calledWith, null);

  sourceIntegration.requireExactDispatchSource(COMMIT, {
    env: {GITHUB_SHA: COMMIT},
    checkout: commit => { calledWith = commit; },
  });
  assert.equal(calledWith, COMMIT);
});
