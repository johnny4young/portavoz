#!/usr/bin/env node
// Run one source-bound segment versus one declared Ask retrieval candidate.

import {spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {
  chmodSync,
  closeSync,
  constants,
  existsSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import {homedir} from 'node:os';
import {basename, dirname, isAbsolute, join, relative, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson} from './strict_json.mjs';

export const ROOT = fileURLToPath(new URL('../', import.meta.url));
export const COMMIT = /^[0-9a-f]{40}$/;
export const SAFE_BUILD = /^[A-Za-z0-9.+_-]{1,80}$/;
export const OUTCOMES = new Set(['candidate-parity', 'blocked']);
export const CANDIDATES = new Set(['speaker-turn', 'conversation-window', 'semantic-boundary']);
export const MINIMUM_RUNS = 3;
export const MAXIMUM_RUNS = 5;
export const SEGMENT_ADAPTER = 'local-hybrid-preindexed-segment-no-expansion-evidence-v3';
export const CANDIDATE_ADAPTERS = {
  'speaker-turn': 'local-hybrid-preindexed-speaker-turn-v1-no-expansion-evidence-v1',
  'conversation-window': 'local-hybrid-preindexed-conversation-window-v1-no-expansion-evidence-v1',
};
export const SEMANTIC_BOUNDARY_ADAPTER = /^semantic-v1\.[0-9a-f]{64}$/;

export class AskQualityPairError extends Error {
  constructor(message) {
    super(message);
    this.name = 'AskQualityPairError';
  }
}

export function candidateAdapterMatches(candidate, adapter) {
  if (candidate === 'semantic-boundary') {
    return typeof adapter === 'string' && SEMANTIC_BOUNDARY_ADAPTER.test(adapter);
  }
  return adapter === CANDIDATE_ADAPTERS[candidate];
}

export function runCommand(command, root) {
  const result = spawnSync(command[0], command.slice(1), {
    cwd: root,
    encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024,
  });
  return {
    returncode: result.status ?? 1,
    stdout: result.stdout ?? '',
    stderr: result.stderr ?? (result.error ? result.error.message : ''),
  };
}

function requireCommand(command, root, label, {accepted = [0], runner = runCommand} = {}) {
  const result = runner(command, root);
  if (!accepted.includes(result.returncode)) {
    const detail = (result.stderr || '').trim() || (result.stdout || '').trim() || 'no diagnostic';
    throw new AskQualityPairError(`${label} failed: ${detail}`);
  }
  return result;
}

function isFile(path) {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

function ensurePrivateFile(path, label) {
  if (!isFile(path)) {
    throw new AskQualityPairError(`${label} did not publish its output`);
  }
  chmodSync(path, 0o600);
}

function sha256(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex');
}

function filesEqual(first, second) {
  return readFileSync(first).equals(readFileSync(second));
}

export function publishDeterministicObservation(paths, destination, label) {
  if (paths.length === 0) {
    throw new AskQualityPairError(`${label} observation runs are missing`);
  }
  const digest = sha256(paths[0]);
  for (const path of paths.slice(1)) {
    if (!filesEqual(paths[0], path)) {
      throw new AskQualityPairError(
        `${label} observations are not deterministic across fresh processes`,
      );
    }
  }
  renameSync(paths[0], destination);
  chmodSync(destination, 0o600);
  for (const path of paths.slice(1)) {
    unlinkSync(path);
  }
  return digest;
}

function writePrivateJson(path, document) {
  writeFileSync(path, `${canonicalJson(document, 2)}\n`, 'utf8');
  chmodSync(path, 0o600);
}

function expandHome(inputPath) {
  const value = String(inputPath);
  if (value === '~') return homedir();
  if (value.startsWith('~/')) return join(homedir(), value.slice(2));
  return value;
}

function resolveCanonical(inputPath) {
  const expanded = resolve(expandHome(inputPath));
  try {
    return realpathSync(expanded);
  } catch {
    try {
      return join(realpathSync(dirname(expanded)), basename(expanded));
    } catch {
      return expanded;
    }
  }
}

function isWithin(path, directory) {
  const rel = relative(directory, path);
  return rel === '' || (!rel.startsWith('..') && !isAbsolute(rel));
}

export function collectPair(
  rawRoot,
  rawFixture,
  rawOutput,
  build,
  {candidate = 'speaker-turn', runs = MINIMUM_RUNS, runner = runCommand} = {},
) {
  const root = resolveCanonical(rawRoot);
  const fixture = resolveCanonical(rawFixture);
  const output = resolveCanonical(rawOutput);
  if (!SAFE_BUILD.test(build)) {
    throw new AskQualityPairError('build must be a bounded receipt-safe identifier');
  }
  if (!CANDIDATES.has(candidate)) {
    throw new AskQualityPairError(`unsupported candidate: ${candidate}`);
  }
  if (typeof runs !== 'number' || !Number.isInteger(runs)) {
    throw new AskQualityPairError('runs must be an integer');
  }
  if (runs < MINIMUM_RUNS || runs > MAXIMUM_RUNS) {
    throw new AskQualityPairError(`runs must be between ${MINIMUM_RUNS} and ${MAXIMUM_RUNS}`);
  }
  if (!isFile(fixture)) {
    throw new AskQualityPairError(`fixture not found: ${fixture}`);
  }
  if (existsSync(output)) {
    throw new AskQualityPairError(`output already exists: ${output}`);
  }

  const status = requireCommand(
    ['git', 'status', '--porcelain', '--untracked-files=all'],
    root,
    'worktree inspection',
    {runner},
  );
  if (status.stdout.trim()) {
    throw new AskQualityPairError(
      'the worktree must be clean so both candidates match one commit',
    );
  }
  const commit = requireCommand(
    ['git', 'rev-parse', 'HEAD'],
    root,
    'commit inspection',
    {runner},
  ).stdout.trim();
  if (!COMMIT.test(commit)) {
    throw new AskQualityPairError('git did not return one full lowercase commit SHA');
  }

  if (isWithin(output, root)) {
    const ignored = runner(['git', 'check-ignore', '--quiet', output], root);
    if (ignored.returncode !== 0) {
      throw new AskQualityPairError('repository-local output must be covered by .gitignore');
    }
  }

  const quality = join(root, 'scripts', 'ask_quality.mjs');
  requireCommand(
    [process.execPath, quality, 'verify-public', '--fixture', fixture],
    root,
    'canonical fixture verification',
    {runner},
  );
  requireCommand(
    ['swift', 'build', '-c', 'release', '--product', 'portavoz-cli'],
    root,
    'Release CLI build',
    {runner},
  );
  const cli = join(root, '.build', 'release', 'portavoz-cli');
  if (!isFile(cli)) {
    throw new AskQualityPairError('Release CLI build did not publish portavoz-cli');
  }

  const outputParent = dirname(output);
  mkdirSync(outputParent, {recursive: true, mode: 0o700});
  const lock = join(outputParent, `.${basename(output)}.lock`);
  let lockDescriptor = null;
  let staging = null;
  try {
    try {
      lockDescriptor = openSync(lock, constants.O_CREAT | constants.O_EXCL | constants.O_WRONLY, 0o600);
    } catch (error) {
      if (error?.code === 'EEXIST') {
        throw new AskQualityPairError(`output is reserved by another run: ${output}`, {cause: error});
      }
      throw error;
    }
    staging = mkdtempSync(join(outputParent, `.${basename(output)}.partial.`));
    chmodSync(staging, 0o700);

    const artifacts = {
      segmentObservations: join(staging, 'segment-observations.json'),
      segmentScorecard: join(staging, 'segment-scorecard.json'),
      candidateObservations: join(staging, `${candidate}-observations.json`),
      candidateScorecard: join(staging, `${candidate}-scorecard.json`),
      comparison: join(staging, 'comparison.json'),
      determinism: join(staging, 'determinism.json'),
    };
    const runPaths = {
      segmentObservations: [],
      candidateObservations: [],
    };
    for (let runIndex = 0; runIndex < runs; runIndex += 1) {
      for (const [unit, key] of [
        ['segment', 'segmentObservations'],
        [candidate, 'candidateObservations'],
      ]) {
        const runPath = join(staging, `.${unit}-run-${runIndex + 1}.json`);
        requireCommand(
          [
            cli,
            'bench-ask-quality',
            '--fixture',
            fixture,
            '--output',
            runPath,
            '--build',
            build,
            '--commit',
            commit,
            '--retrieval-unit',
            unit,
            '--asset-download',
            'never',
          ],
          root,
          `${unit} observation run ${runIndex + 1}`,
          {runner},
        );
        ensurePrivateFile(runPath, `${unit} observation run ${runIndex + 1}`);
        runPaths[key].push(runPath);
      }
    }

    const observationDigests = {
      control: publishDeterministicObservation(
        runPaths.segmentObservations,
        artifacts.segmentObservations,
        'segment',
      ),
      candidate: publishDeterministicObservation(
        runPaths.candidateObservations,
        artifacts.candidateObservations,
        candidate,
      ),
    };

    for (const [observationKey, scorecardKey, label] of [
      ['segmentObservations', 'segmentScorecard', 'segment'],
      ['candidateObservations', 'candidateScorecard', candidate],
    ]) {
      requireCommand(
        [
          process.execPath,
          quality,
          'evaluate',
          '--fixture',
          fixture,
          '--observations',
          artifacts[observationKey],
          '--output',
          artifacts[scorecardKey],
        ],
        root,
        `${label} evaluation`,
        {accepted: [0, 1], runner},
      );
      ensurePrivateFile(artifacts[scorecardKey], `${label} evaluation`);
    }

    const comparisonResult = requireCommand(
      [
        process.execPath,
        quality,
        'compare',
        '--fixture',
        fixture,
        '--control',
        artifacts.segmentScorecard,
        '--candidate',
        artifacts.candidateScorecard,
        '--output',
        artifacts.comparison,
      ],
      root,
      'paired comparison',
      {accepted: [0, 1], runner},
    );
    ensurePrivateFile(artifacts.comparison, 'paired comparison');
    let outcome;
    let subject;
    try {
      const comparison = JSON.parse(readFileSync(artifacts.comparison, 'utf8'));
      outcome = comparison.outcome;
      subject = comparison.subject;
    } catch (error) {
      throw new AskQualityPairError('paired comparison receipt is malformed', {cause: error});
    }
    if (!OUTCOMES.has(outcome)) {
      throw new AskQualityPairError('paired comparison receipt has an invalid outcome');
    }
    if (subject === null || typeof subject !== 'object' || Array.isArray(subject)) {
      throw new AskQualityPairError('paired comparison receipt is malformed');
    }
    if (subject.build !== build || subject.commit !== commit) {
      throw new AskQualityPairError('paired comparison receipt lost source identity');
    }
    if (
      subject.controlAdapter !== SEGMENT_ADAPTER
      || !candidateAdapterMatches(candidate, subject.candidateAdapter)
    ) {
      throw new AskQualityPairError('paired comparison receipt lost selected adapter identity');
    }
    const expectedCode = outcome === 'candidate-parity' ? 0 : 1;
    if (comparisonResult.returncode !== expectedCode) {
      throw new AskQualityPairError('paired comparison exit status contradicts its receipt');
    }

    writePrivateJson(artifacts.determinism, {
      schemaVersion: 1,
      kind: 'ask-quality-determinism',
      outcome: 'deterministic',
      runsPerRole: runs,
      subject: {
        build,
        commit,
        observationSchemaVersion: 2,
        controlAdapter: SEGMENT_ADAPTER,
        candidateAdapter: subject.candidateAdapter,
      },
      digests: {
        controlObservationSHA256: observationDigests.control,
        candidateObservationSHA256: observationDigests.candidate,
        comparisonSHA256: sha256(artifacts.comparison),
      },
    });

    if (existsSync(output)) {
      throw new AskQualityPairError(`output already exists: ${output}`);
    }
    renameSync(staging, output);
    staging = null;
    return [expectedCode, join(output, 'comparison.json')];
  } finally {
    if (lockDescriptor !== null) {
      closeSync(lockDescriptor);
    }
    rmSync(lock, {force: true});
    if (staging !== null) {
      rmSync(staging, {recursive: true, force: true});
    }
  }
}

function parseCli(argv) {
  const options = {
    fixture: null,
    output: null,
    build: null,
    candidate: 'speaker-turn',
    runs: MINIMUM_RUNS,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const flag = argv[index];
    const next = () => {
      if (index + 1 >= argv.length) {
        throw new AskQualityPairError(`${flag} requires a value`);
      }
      index += 1;
      return argv[index];
    };
    if (flag === '--fixture') {
      options.fixture = next();
    } else if (flag === '--output') {
      options.output = next();
    } else if (flag === '--build') {
      options.build = next();
    } else if (flag === '--candidate') {
      options.candidate = next();
    } else if (flag === '--runs') {
      const raw = next();
      if (!/^-?\d+$/.test(raw)) {
        throw new AskQualityPairError('runs must be an integer');
      }
      options.runs = Number(raw);
    } else {
      throw new AskQualityPairError(`unknown argument: ${flag}`);
    }
  }
  if (!options.fixture || !options.output || !options.build) {
    throw new AskQualityPairError('--fixture, --output, and --build are required');
  }
  return options;
}

export function main(argv = process.argv.slice(2)) {
  try {
    const args = parseCli(argv);
    const [status, receipt] = collectPair(ROOT, args.fixture, args.output, args.build, {
      candidate: args.candidate,
      runs: args.runs,
    });
    process.stdout.write(`Ask quality comparison: ${receipt}\n`);
    return status;
  } catch (error) {
    if (error instanceof AskQualityPairError) {
      process.stderr.write(`ask-quality-pair error: ${error.message}\n`);
      return 64;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
