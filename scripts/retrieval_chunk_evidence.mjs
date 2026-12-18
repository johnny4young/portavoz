#!/usr/bin/env node
// Collect clean, content-free retrieval-chunk resource/correction evidence.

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
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {homedir} from 'node:os';
import {basename, dirname, isAbsolute, join, relative, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export const ROOT = fileURLToPath(new URL('../', import.meta.url));
export const FIXTURE_GENERATION = 'public-bilingual-homogeneous-v1';
export const FIXTURE_MEETING_COUNT = 60;
export const FIXTURE_SOURCE_SEGMENT_COUNT = 480;
export const FIXTURE_ENGLISH_TURN_COUNT = 120;
export const FIXTURE_SPANISH_TURN_COUNT = 120;
export const ROLES = [
  'segment',
  'speaker-turn',
  'conversation-window',
  'semantic-boundary',
];
export const SCENARIOS = [
  'publication-fences',
  'normalized-equivalent-text',
  'text-replacement',
  'actor-reassignment',
  'language-change',
  'structural-split',
  'structural-merge',
];
export const FIXED_ADAPTERS = {
  segment: 'segment-source-v1',
  'speaker-turn': 'speaker-turn-v1',
  'conversation-window': 'conversation-window-v1',
};
export const SEMANTIC_ADAPTER = /^semantic-v1\.[0-9a-f]{64}$/;
export const COMMIT = /^[0-9a-f]{40}$/;
export const SHA256 = /^[0-9a-f]{64}$/;
export const SAFE_IDENTITY = /^[A-Za-z0-9.+_-]{1,80}$/;
export const MINIMUM_RUNS = 3;
export const MAXIMUM_RUNS = 5;
export const GIBIBYTE = 1_073_741_824;
export const HOST_PROFILES = {
  'memory-8gb': [7 * GIBIBYTE, 10 * GIBIBYTE],
  'memory-16gb': [14 * GIBIBYTE, 18 * GIBIBYTE],
  reference: [32 * GIBIBYTE, null],
};
export const SUPPORTED_OS_MAJOR = new Set([26]);
export const OS_VERSION = /(?:^|\s)(\d{1,2})\./;

const UTF8_DECODER = new TextDecoder('utf-8', {fatal: true});

export class RetrievalChunkEvidenceError extends Error {
  constructor(message) {
    super(message);
    this.name = 'RetrievalChunkEvidenceError';
  }
}

export function loadJsonFile(path, label, maximumBytes = 1024 * 1024) {
  const source = String(path);
  let stats;
  try {
    stats = statSync(source);
  } catch (error) {
    if (error?.code === 'ENOENT') {
      throw new RetrievalChunkEvidenceError(`${label} is missing`, {cause: error});
    }
    throw new RetrievalChunkEvidenceError(`${label} could not be read`, {cause: error});
  }
  if (!stats.isFile()) {
    throw new RetrievalChunkEvidenceError(`${label} is missing`);
  }
  if (stats.size > maximumBytes) {
    throw new RetrievalChunkEvidenceError(`${label} exceeds the size limit`);
  }
  let rawBytes;
  try {
    rawBytes = readFileSync(source);
  } catch (error) {
    throw new RetrievalChunkEvidenceError(`${label} could not be read`, {cause: error});
  }
  let text;
  try {
    text = UTF8_DECODER.decode(rawBytes);
  } catch (error) {
    throw new RetrievalChunkEvidenceError(`${label} is invalid JSON`, {cause: error});
  }
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new RetrievalChunkEvidenceError(`duplicate key: ${error.key}`, {cause: error});
    }
    if (error instanceof SyntaxError && error.message.startsWith('Non-finite JSON')) {
      throw new RetrievalChunkEvidenceError(`nonstandard JSON constant is not allowed: ${error.message}`, {cause: error});
    }
    throw new RetrievalChunkEvidenceError(`${label} is invalid JSON`, {cause: error});
  }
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

function requireCommand(command, root, label, {runner = runCommand} = {}) {
  const result = runner(command, root);
  if (result.returncode !== 0) {
    const detail = (result.stderr || '').trim() || (result.stdout || '').trim() || 'no diagnostic';
    throw new RetrievalChunkEvidenceError(`${label} failed: ${detail}`);
  }
  return result;
}

function sha256Bytes(data) {
  return createHash('sha256').update(data).digest('hex');
}

function sha256File(path) {
  return sha256Bytes(readFileSync(path));
}

function canonicalDigest(document) {
  return sha256Bytes(Buffer.from(canonicalJson(document, 0), 'utf8'));
}

function isFile(path) {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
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

function requireKeys(value, expected, label) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new RetrievalChunkEvidenceError(`${label} has an invalid shape`);
  }
  const expectedSet = expected instanceof Set ? expected : new Set(expected);
  const actual = Object.keys(value);
  if (actual.length !== expectedSet.size || actual.some(key => !expectedSet.has(key))) {
    throw new RetrievalChunkEvidenceError(`${label} has an invalid shape`);
  }
  return value;
}

function requireCount(value, label) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
    throw new RetrievalChunkEvidenceError(`${label} must be a nonnegative integer`);
  }
  return value;
}

function requirePositiveCount(value, label) {
  const result = requireCount(value, label);
  if (result === 0) {
    throw new RetrievalChunkEvidenceError(`${label} must be positive`);
  }
  return result;
}

function requireResource(value, label) {
  const resource = requireKeys(value, [
    'wallMilliseconds',
    'processCPUMilliseconds',
    'baselinePhysicalFootprintBytes',
    'peakPhysicalFootprintBytes',
    'incrementalPeakPhysicalFootprintBytes',
    'endingPhysicalFootprintBytes',
  ], label);
  for (const key of ['wallMilliseconds', 'processCPUMilliseconds']) {
    const sample = resource[key];
    if (typeof sample !== 'number') {
      throw new RetrievalChunkEvidenceError(`${label}.${key} must be numeric`);
    }
    if (!Number.isFinite(sample) || sample < 0) {
      throw new RetrievalChunkEvidenceError(`${label}.${key} must be finite`);
    }
  }
  for (const key of [
    'baselinePhysicalFootprintBytes',
    'peakPhysicalFootprintBytes',
    'incrementalPeakPhysicalFootprintBytes',
    'endingPhysicalFootprintBytes',
  ]) {
    requireCount(resource[key], `${label}.${key}`);
  }
  if (resource.peakPhysicalFootprintBytes < resource.baselinePhysicalFootprintBytes) {
    throw new RetrievalChunkEvidenceError(`${label} peak precedes its baseline`);
  }
  const expectedIncrement = resource.peakPhysicalFootprintBytes - resource.baselinePhysicalFootprintBytes;
  if (resource.incrementalPeakPhysicalFootprintBytes !== expectedIncrement) {
    throw new RetrievalChunkEvidenceError(`${label} incremental peak is inconsistent`);
  }
  if (resource.endingPhysicalFootprintBytes > resource.peakPhysicalFootprintBytes) {
    throw new RetrievalChunkEvidenceError(`${label} ending footprint exceeds peak`);
  }
  return resource;
}

function requireDiagnostics(value, label) {
  if (value === null || value === undefined) return null;
  const diagnostics = requireKeys(value, [
    'turnCount',
    'vectorizedTurnCount',
    'joinedBoundaryCount',
    'languageTransitionBoundaryCount',
    'unavailableLanguageBoundaryCount',
    'resourceBoundaryCount',
    'similarityBoundaryCount',
  ], label);
  for (const [key, count] of Object.entries(diagnostics)) {
    requireCount(count, `${label}.${key}`);
  }
  if (diagnostics.vectorizedTurnCount > diagnostics.turnCount) {
    throw new RetrievalChunkEvidenceError(`${label} vector count exceeds turns`);
  }
  return diagnostics;
}

function rejectPayloadKeys(value, label = 'observation') {
  const forbidden = new Set([
    'text',
    'sourceSegmentIDs',
    'meetingID',
    'unitID',
    'vectorValues',
    'modelIdentifier',
    'query',
    'path',
  ]);
  if (Array.isArray(value)) {
    for (let index = 0; index < value.length; index += 1) {
      rejectPayloadKeys(value[index], `${label}[${index}]`);
    }
  } else if (value !== null && typeof value === 'object') {
    const overlap = Object.keys(value).filter(key => forbidden.has(key)).sort();
    if (overlap.length > 0) {
      throw new RetrievalChunkEvidenceError(
        `${label} contains forbidden payload keys: ${JSON.stringify(overlap)}`,
      );
    }
    for (const [key, nested] of Object.entries(value)) {
      rejectPayloadKeys(nested, `${label}.${key}`);
    }
  }
}

function validateBoundaryAccounting(diagnostics, turnCount, meetingCount, label) {
  if (diagnostics.turnCount !== turnCount) {
    throw new RetrievalChunkEvidenceError(`${label} turn count changed`);
  }
  const decisions = [
    'joinedBoundaryCount',
    'languageTransitionBoundaryCount',
    'unavailableLanguageBoundaryCount',
    'resourceBoundaryCount',
    'similarityBoundaryCount',
  ].reduce((sum, key) => sum + diagnostics[key], 0);
  if (decisions !== turnCount - meetingCount) {
    throw new RetrievalChunkEvidenceError(`${label} boundary accounting is incomplete`);
  }
}

export function validateObservation(
  document,
  {
    role,
    build,
    commit,
    fixtureSha256,
    toolchainSha256,
    hostProfile,
    fixtureGeneration = FIXTURE_GENERATION,
  },
) {
  const root = requireKeys(document, [
    'schemaVersion',
    'kind',
    'authority',
    'contentPolicy',
    'lifecycle',
    'assetDownloadPolicy',
    'productComposition',
    'candidateSelection',
    'performanceDecision',
    'subject',
    'host',
    'preparation',
    'corpus',
    'construction',
    'corrections',
  ], 'observation');
  const expectedConstants = {
    schemaVersion: 2,
    kind: 'retrieval-chunk-resource-correction-observation',
    authority: 'research-resource-correction-only',
    contentPolicy: 'content-free',
    lifecycle: 'warm-candidate-construction-and-one-meeting-rebuild-only',
    assetDownloadPolicy: 'never',
    productComposition: 'unchanged',
    candidateSelection: 'not-evaluated',
    performanceDecision: 'not-evaluated',
  };
  for (const [key, expected] of Object.entries(expectedConstants)) {
    if (root[key] !== expected) {
      throw new RetrievalChunkEvidenceError(`observation.${key} changed`);
    }
  }

  const subject = requireKeys(root.subject, [
    'build',
    'sourceCommit',
    'fixtureGeneration',
    'fixtureSHA256',
    'toolchainSHA256',
    'hostProfile',
    'retrievalUnit',
    'adapter',
  ], 'observation.subject');
  const expectedIdentity = {
    build,
    sourceCommit: commit,
    fixtureGeneration,
    fixtureSHA256: fixtureSha256,
    toolchainSHA256: toolchainSha256,
    hostProfile,
    retrievalUnit: role,
  };
  for (const [key, expected] of Object.entries(expectedIdentity)) {
    if (subject[key] !== expected) {
      throw new RetrievalChunkEvidenceError(`observation.subject.${key} mismatch`);
    }
  }
  const adapter = subject.adapter;
  if (role === 'semantic-boundary') {
    if (typeof adapter !== 'string' || !SEMANTIC_ADAPTER.test(adapter)) {
      throw new RetrievalChunkEvidenceError('semantic adapter is not source-bound');
    }
  } else if (adapter !== FIXED_ADAPTERS[role]) {
    throw new RetrievalChunkEvidenceError(`${role} adapter mismatch`);
  }

  const host = requireKeys(root.host, [
    'operatingSystem',
    'architecture',
    'processorCount',
    'physicalMemoryBytes',
    'evidenceScope',
  ], 'observation.host');
  if (host.evidenceScope !== 'single-development-host') {
    throw new RetrievalChunkEvidenceError('host evidence scope changed');
  }
  if (
    typeof host.operatingSystem !== 'string' || !host.operatingSystem
    || typeof host.architecture !== 'string' || !host.architecture
  ) {
    throw new RetrievalChunkEvidenceError('host identity is incomplete');
  }
  if (host.architecture !== 'arm64') {
    throw new RetrievalChunkEvidenceError('host architecture must be arm64');
  }
  const version = OS_VERSION.exec(host.operatingSystem);
  if (version === null || !SUPPORTED_OS_MAJOR.has(Number(version[1]))) {
    throw new RetrievalChunkEvidenceError('host must be supported Tahoe');
  }
  requirePositiveCount(host.processorCount, 'host.processorCount');
  const memory = requirePositiveCount(host.physicalMemoryBytes, 'host.physicalMemoryBytes');
  const [minimum, maximum] = HOST_PROFILES[hostProfile];
  if (memory < minimum || (maximum !== null && memory > maximum)) {
    throw new RetrievalChunkEvidenceError('physical memory does not match host profile');
  }

  const preparation = requireKeys(root.preparation, [
    'scope',
    'semanticProposalAdmissionCount',
    'englishVectorWarmupCount',
    'spanishVectorWarmupCount',
  ], 'observation.preparation');
  const expectedPreparation = {
    scope: 'outside-resource-samples',
    semanticProposalAdmissionCount: role === 'semantic-boundary' ? 1 : 0,
    englishVectorWarmupCount: role === 'semantic-boundary' ? 1 : 0,
    spanishVectorWarmupCount: role === 'semantic-boundary' ? 1 : 0,
  };
  if (canonicalJson(preparation) !== canonicalJson(expectedPreparation)) {
    throw new RetrievalChunkEvidenceError('semantic preparation does not match the role');
  }

  const corpus = requireKeys(root.corpus, [
    'contentSource',
    'userLibraryAccess',
    'meetingCount',
    'sourceSegmentCount',
    'homogeneousEnglishTurnCount',
    'homogeneousSpanishTurnCount',
  ], 'observation.corpus');
  if (corpus.contentSource !== 'public-synthetic-only') {
    throw new RetrievalChunkEvidenceError('collector accepts only public synthetic data');
  }
  if (corpus.userLibraryAccess !== 'none') {
    throw new RetrievalChunkEvidenceError('collector may not read the user library');
  }
  const meetingCount = requirePositiveCount(corpus.meetingCount, 'corpus.meetingCount');
  const sourceSegmentCount = requirePositiveCount(corpus.sourceSegmentCount, 'corpus.sourceSegmentCount');
  const englishTurnCount = requirePositiveCount(
    corpus.homogeneousEnglishTurnCount,
    'corpus.homogeneousEnglishTurnCount',
  );
  const spanishTurnCount = requirePositiveCount(
    corpus.homogeneousSpanishTurnCount,
    'corpus.homogeneousSpanishTurnCount',
  );
  if (
    meetingCount !== FIXTURE_MEETING_COUNT
    || sourceSegmentCount !== FIXTURE_SOURCE_SEGMENT_COUNT
    || englishTurnCount !== FIXTURE_ENGLISH_TURN_COUNT
    || spanishTurnCount !== FIXTURE_SPANISH_TURN_COUNT
  ) {
    throw new RetrievalChunkEvidenceError('canonical fixture coverage changed');
  }
  const homogeneousTurnCount = englishTurnCount + spanishTurnCount;

  const constructionKeys = [
    'resultingUnitCount',
    'sourceReferenceCount',
    'turnCount',
    'resources',
    ...(role === 'semantic-boundary' ? ['diagnostics'] : []),
  ];
  const construction = requireKeys(root.construction, constructionKeys, 'observation.construction');
  for (const key of ['resultingUnitCount', 'sourceReferenceCount', 'turnCount']) {
    requireCount(construction[key], `construction.${key}`);
  }
  if (construction.resultingUnitCount === 0) {
    throw new RetrievalChunkEvidenceError('construction produced no units');
  }
  if (construction.sourceReferenceCount !== sourceSegmentCount) {
    throw new RetrievalChunkEvidenceError('construction lost or repeated sources');
  }
  const expectedTurnCount = role === 'segment' ? sourceSegmentCount : homogeneousTurnCount;
  if (construction.turnCount !== expectedTurnCount) {
    throw new RetrievalChunkEvidenceError('construction turn coverage changed');
  }
  const diagnostics = requireDiagnostics(construction.diagnostics, 'construction.diagnostics');
  if ((role === 'semantic-boundary') !== (diagnostics !== null)) {
    throw new RetrievalChunkEvidenceError('diagnostics do not match the role');
  }
  if (diagnostics !== null) {
    validateBoundaryAccounting(diagnostics, construction.turnCount, meetingCount, 'construction.diagnostics');
  }
  requireResource(construction.resources, 'construction.resources');

  const corrections = root.corrections;
  if (!Array.isArray(corrections) || corrections.length !== SCENARIOS.length) {
    throw new RetrievalChunkEvidenceError('correction matrix is incomplete');
  }
  for (let index = 0; index < SCENARIOS.length; index += 1) {
    const expectedScenario = SCENARIOS[index];
    const correctionKeys = [
      'scenario',
      'inputSegmentCount',
      'resultingUnitCount',
      'sourceReferenceCount',
      'turnCount',
      'retainedUnitCount',
      'candidateEmbeddingUpsertCount',
      'removedUnitCount',
      'resources',
      ...(role === 'semantic-boundary' ? ['diagnostics'] : []),
    ];
    const correction = requireKeys(corrections[index], correctionKeys, `corrections[${index}]`);
    if (correction.scenario !== expectedScenario) {
      throw new RetrievalChunkEvidenceError('correction scenario order changed');
    }
    for (const key of [
      'inputSegmentCount',
      'resultingUnitCount',
      'sourceReferenceCount',
      'turnCount',
      'retainedUnitCount',
      'candidateEmbeddingUpsertCount',
      'removedUnitCount',
    ]) {
      requireCount(correction[key], `${expectedScenario}.${key}`);
    }
    if (correction.resultingUnitCount === 0) {
      throw new RetrievalChunkEvidenceError(`${expectedScenario} produced no units`);
    }
    if (correction.sourceReferenceCount !== correction.inputSegmentCount) {
      throw new RetrievalChunkEvidenceError(`${expectedScenario} lost or repeated sources`);
    }
    if (correction.resultingUnitCount !== correction.retainedUnitCount + correction.candidateEmbeddingUpsertCount) {
      throw new RetrievalChunkEvidenceError(`${expectedScenario} delta does not cover current units`);
    }
    if (
      (expectedScenario === 'publication-fences' || expectedScenario === 'normalized-equivalent-text')
      && (
        correction.candidateEmbeddingUpsertCount !== 0
        || correction.removedUnitCount !== 0
        || correction.retainedUnitCount !== correction.resultingUnitCount
      )
    ) {
      throw new RetrievalChunkEvidenceError(`${expectedScenario} rebuilt equivalent units`);
    }
    const scenarioDiagnostics = requireDiagnostics(correction.diagnostics, `${expectedScenario}.diagnostics`);
    if ((role === 'semantic-boundary') !== (scenarioDiagnostics !== null)) {
      throw new RetrievalChunkEvidenceError('scenario diagnostics do not match role');
    }
    if (scenarioDiagnostics !== null) {
      validateBoundaryAccounting(scenarioDiagnostics, correction.turnCount, 1, `${expectedScenario}.diagnostics`);
    }
    requireResource(correction.resources, `${expectedScenario}.resources`);
  }

  rejectPayloadKeys(root);
  return root;
}

function structuralProjection(document) {
  const value = structuredClone(document);
  delete value.construction.resources;
  for (const correction of value.corrections) {
    delete correction.resources;
  }
  return value;
}

function roleReceipt(role, observations, paths) {
  const structures = observations.map(item => canonicalDigest(structuralProjection(item)));
  if (new Set(structures).size !== 1) {
    throw new RetrievalChunkEvidenceError(`${role} structural observations drifted across fresh processes`);
  }
  const first = observations[0];
  const construction = first.construction;
  const correctionReceipts = SCENARIOS.map((scenario, index) => {
    const template = first.corrections[index];
    return {
      scenario,
      resultingUnitCount: template.resultingUnitCount,
      retainedUnitCount: template.retainedUnitCount,
      candidateEmbeddingUpsertCount: template.candidateEmbeddingUpsertCount,
      removedUnitCount: template.removedUnitCount,
      vectorizedTurnCount: template.diagnostics ? template.diagnostics.vectorizedTurnCount : 0,
      wallMilliseconds: observations.map(item => item.corrections[index].resources.wallMilliseconds),
      processCPUMilliseconds: observations.map(item => item.corrections[index].resources.processCPUMilliseconds),
      incrementalPeakPhysicalFootprintBytes: observations.map(
        item => item.corrections[index].resources.incrementalPeakPhysicalFootprintBytes,
      ),
    };
  });
  return {
    retrievalUnit: role,
    adapter: first.subject.adapter,
    runs: observations.length,
    structuralSHA256: structures[0],
    observationSHA256: paths.map(path => sha256File(path)),
    construction: {
      resultingUnitCount: construction.resultingUnitCount,
      sourceReferenceCount: construction.sourceReferenceCount,
      turnCount: construction.turnCount,
      vectorizedTurnCount: construction.diagnostics ? construction.diagnostics.vectorizedTurnCount : 0,
      wallMilliseconds: observations.map(item => item.construction.resources.wallMilliseconds),
      processCPUMilliseconds: observations.map(item => item.construction.resources.processCPUMilliseconds),
      incrementalPeakPhysicalFootprintBytes: observations.map(
        item => item.construction.resources.incrementalPeakPhysicalFootprintBytes,
      ),
    },
    corrections: correctionReceipts,
  };
}

function writePrivateJson(path, document) {
  writeFileSync(path, `${canonicalJson(document, 2)}\n`, 'utf8');
  chmodSync(path, 0o600);
}

export function requireCleanWorktree(root, runner = runCommand) {
  const status = requireCommand(
    ['git', 'status', '--porcelain', '--untracked-files=all'],
    root,
    'worktree inspection',
    {runner},
  );
  if (status.stdout.trim()) {
    throw new RetrievalChunkEvidenceError('worktree must be clean');
  }
}

export function collectEvidence(
  rawRoot,
  rawFixture,
  rawOutput,
  build,
  hostProfile,
  {runs = MINIMUM_RUNS, runner = runCommand} = {},
) {
  const root = resolveCanonical(rawRoot);
  const fixture = resolveCanonical(rawFixture);
  const output = resolveCanonical(rawOutput);
  if (!SAFE_IDENTITY.test(build)) {
    throw new RetrievalChunkEvidenceError('build must be receipt-safe');
  }
  if (!Object.hasOwn(HOST_PROFILES, hostProfile)) {
    throw new RetrievalChunkEvidenceError('host profile is not supported');
  }
  if (typeof runs !== 'number' || !Number.isInteger(runs)) {
    throw new RetrievalChunkEvidenceError('runs must be an integer');
  }
  if (runs < MINIMUM_RUNS || runs > MAXIMUM_RUNS) {
    throw new RetrievalChunkEvidenceError(`runs must be between ${MINIMUM_RUNS} and ${MAXIMUM_RUNS}`);
  }
  if (!isFile(fixture)) {
    throw new RetrievalChunkEvidenceError(`fixture not found: ${fixture}`);
  }
  if (existsSync(output)) {
    throw new RetrievalChunkEvidenceError(`output already exists: ${output}`);
  }

  requireCleanWorktree(root, runner);
  const commit = requireCommand(
    ['git', 'rev-parse', 'HEAD'],
    root,
    'commit inspection',
    {runner},
  ).stdout.trim();
  if (!COMMIT.test(commit)) {
    throw new RetrievalChunkEvidenceError('git returned an invalid commit');
  }
  if (isWithin(output, root)) {
    const ignored = runner(['git', 'check-ignore', '--quiet', output], root);
    if (ignored.returncode !== 0) {
      throw new RetrievalChunkEvidenceError('repository output must be ignored');
    }
  }

  const fixtureVerification = requireCommand(
    [
      'node',
      join(root, 'scripts', 'retrieval_chunk_resource_fixture.mjs'),
      'verify-public',
      '--fixture',
      fixture,
      '--print-sha256',
    ],
    root,
    'fixture verification',
    {runner},
  );
  const fixtureSha256 = fixtureVerification.stdout.trim();
  if (!SHA256.test(fixtureSha256)) {
    throw new RetrievalChunkEvidenceError('fixture verification returned an invalid digest');
  }
  const toolchain = requireCommand(
    ['xcrun', 'swiftc', '--version'],
    root,
    'toolchain inspection',
    {runner},
  );
  const toolchainIdentity = Buffer.from(
    `stdout:\n${toolchain.stdout}\nstderr:\n${toolchain.stderr}`,
    'utf8',
  );
  const toolchainSha256 = sha256Bytes(toolchainIdentity);
  requireCommand(
    ['swift', 'build', '-c', 'release', '--product', 'portavoz-cli'],
    root,
    'Release CLI build',
    {runner},
  );
  requireCleanWorktree(root, runner);
  const cli = join(root, '.build', 'release', 'portavoz-cli');
  if (!isFile(cli)) {
    throw new RetrievalChunkEvidenceError('Release CLI was not published');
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
        throw new RetrievalChunkEvidenceError('output is reserved', {cause: error});
      }
      throw error;
    }
    staging = mkdtempSync(join(outputParent, `.${basename(output)}.partial.`));
    chmodSync(staging, 0o700);
    const byRole = Object.fromEntries(ROLES.map(role => [role, []]));
    for (let runIndex = 0; runIndex < runs; runIndex += 1) {
      const rotation = runIndex % ROLES.length;
      const orderedRoles = [...ROLES.slice(rotation), ...ROLES.slice(0, rotation)];
      for (const role of orderedRoles) {
        const path = join(staging, `${role}-run-${runIndex + 1}.json`);
        requireCommand(
          [
            cli,
            'bench-retrieval-chunks',
            '--fixture',
            fixture,
            '--output',
            path,
            '--build',
            build,
            '--commit',
            commit,
            '--fixture-sha256',
            fixtureSha256,
            '--toolchain-sha256',
            toolchainSha256,
            '--host-profile',
            hostProfile,
            '--retrieval-unit',
            role,
          ],
          root,
          `${role} observation ${runIndex + 1}`,
          {runner},
        );
        if (!isFile(path)) {
          throw new RetrievalChunkEvidenceError(`${role} output is missing`);
        }
        chmodSync(path, 0o600);
        const document = loadJsonFile(path, `${role} output`);
        const validated = validateObservation(document, {
          role,
          build,
          commit,
          fixtureSha256,
          toolchainSha256,
          hostProfile,
          fixtureGeneration: FIXTURE_GENERATION,
        });
        byRole[role].push([validated, path]);
      }
    }

    const roles = ROLES.map(role =>
      roleReceipt(
        role,
        byRole[role].map(item => item[0]),
        byRole[role].map(item => item[1]),
      ),
    );
    const hosts = [];
    for (const role of ROLES) {
      for (const [document] of byRole[role]) {
        hosts.push(document.host);
      }
    }
    if (new Set(hosts.map(host => canonicalDigest(host))).size !== 1) {
      throw new RetrievalChunkEvidenceError('host identity drifted across retrieval roles');
    }
    const semantic = roles.find(item => item.retrievalUnit === 'semantic-boundary');
    const blockers = [];
    const expectedVectors = FIXTURE_ENGLISH_TURN_COUNT + FIXTURE_SPANISH_TURN_COUNT;
    if (semantic.construction.vectorizedTurnCount !== expectedVectors) {
      blockers.push('public-fixture-semantic-vector-coverage-incomplete');
    }
    const receipt = {
      schemaVersion: 2,
      kind: 'retrieval-chunk-resource-correction-receipt',
      authority: 'research-resource-correction-only',
      contentPolicy: 'content-free',
      outcome: blockers.length > 0 ? 'blocked' : 'review-required',
      blockingReasons: blockers,
      candidateSelection: 'not-evaluated',
      performanceDecision: 'not-evaluated',
      productComposition: 'unchanged',
      sourceCommit: commit,
      build,
      fixtureGeneration: FIXTURE_GENERATION,
      fixtureSHA256: fixtureSha256,
      toolchainSHA256: toolchainSha256,
      hostProfile,
      host: hosts[0],
      runsPerRole: runs,
      corpusCoverage: {
        meetingCount: FIXTURE_MEETING_COUNT,
        sourceSegmentCount: FIXTURE_SOURCE_SEGMENT_COUNT,
        homogeneousEnglishTurnCount: FIXTURE_ENGLISH_TURN_COUNT,
        homogeneousSpanishTurnCount: FIXTURE_SPANISH_TURN_COUNT,
      },
      roles,
    };
    requireCleanWorktree(root, runner);
    writePrivateJson(join(staging, 'receipt.json'), receipt);
    renameSync(staging, output);
    staging = null;
    chmodSync(output, 0o700);
    for (const name of readdirSync(output)) {
      chmodSync(join(output, name), 0o600);
    }
    return join(output, 'receipt.json');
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
    hostProfile: null,
    runs: MINIMUM_RUNS,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const flag = argv[index];
    const next = () => {
      if (index + 1 >= argv.length) {
        throw new RetrievalChunkEvidenceError(`${flag} requires a value`);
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
    } else if (flag === '--host-profile') {
      options.hostProfile = next();
    } else if (flag === '--runs') {
      const raw = next();
      if (!/^-?\d+$/.test(raw)) {
        throw new RetrievalChunkEvidenceError('runs must be an integer');
      }
      options.runs = Number(raw);
    } else {
      throw new RetrievalChunkEvidenceError(`unknown argument: ${flag}`);
    }
  }
  if (!options.fixture || !options.output || !options.build || !options.hostProfile) {
    throw new RetrievalChunkEvidenceError('--fixture, --output, --build, and --host-profile are required');
  }
  return options;
}

export function main(argv = process.argv.slice(2)) {
  try {
    const args = parseCli(argv);
    const receipt = collectEvidence(ROOT, args.fixture, args.output, args.build, args.hostProfile, {
      runs: args.runs,
    });
    process.stdout.write(`${receipt}\n`);
    return 0;
  } catch (error) {
    if (error instanceof RetrievalChunkEvidenceError) {
      process.stderr.write(`retrieval-chunk-evidence error: ${error.message}\n`);
      return 64;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
