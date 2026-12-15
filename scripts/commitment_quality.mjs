#!/usr/bin/env node
// Adapter-neutral, public-fixture scoring for commitment candidates.

import {createHash} from 'node:crypto';
import {
  closeSync,
  constants,
  existsSync,
  fchmodSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import {isIPv4} from 'node:net';
import {homedir} from 'node:os';
import {dirname, join} from 'node:path';
import {performance} from 'node:perf_hooks';
import {fileURLToPath} from 'node:url';
import {canonicalJson, DuplicateJsonKeyError, parseStrictJson} from './strict_json.mjs';

export const SCHEMA_VERSION = 1;
export const FIXTURE_KIND = 'commitment-quality-fixture';
export const SCORECARD_KIND = 'commitment-quality-scorecard';
export const COMPARISON_KIND = 'commitment-quality-comparison';
export const PUBLIC_GENERATION = 'public-synthetic-v1';
export const PUBLIC_SOURCE = 'public-synthetic-only';
export const LANGUAGES = new Set(['en', 'es', 'mixed']);
export const LABELS = new Set(['commitment', 'suggestion', 'hypothetical', 'status-report', 'question']);
export const SAFE_ID = /^[a-z0-9][a-z0-9._-]{0,79}$/;
export const SAFE_MODEL = /^[A-Za-z0-9][A-Za-z0-9._:/+-]{0,119}$/;
export const ISO_DATE = /\b\d{4}-\d{2}-\d{2}\b/;

const MAX_RESPONSE_BYTES = 2 * 1024 * 1024;
const UTF8_DECODER = new TextDecoder('utf-8', {fatal: true});

export class CommitmentQualityError extends Error {
  constructor(message) {
    super(message);
    this.name = 'CommitmentQualityError';
  }
}

function expandHome(inputPath) {
  const value = String(inputPath);
  if (value === '~') return homedir();
  if (value.startsWith('~/')) return join(homedir(), value.slice(2));
  return value;
}

export function loadJson(inputPath, label, maximumBytes = MAX_RESPONSE_BYTES) {
  const path = expandHome(inputPath);
  let stats;
  try {
    stats = statSync(path);
  } catch (error) {
    if (error?.code === 'ENOENT') {
      throw new CommitmentQualityError(`${label} not found: ${path}`, {cause: error});
    }
    throw new CommitmentQualityError(`${label} could not be read: ${path}`, {cause: error});
  }
  if (!stats.isFile()) {
    throw new CommitmentQualityError(`${label} not found: ${path}`);
  }
  if (stats.size > maximumBytes) {
    throw new CommitmentQualityError(`${label} exceeds the size limit`);
  }
  let rawBytes;
  try {
    rawBytes = readFileSync(path);
  } catch (error) {
    throw new CommitmentQualityError(`${label} could not be read: ${path}`, {cause: error});
  }
  let text;
  try {
    text = UTF8_DECODER.decode(rawBytes);
  } catch (error) {
    throw new CommitmentQualityError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
  try {
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new CommitmentQualityError(error.message, {cause: error});
    }
    throw new CommitmentQualityError(`${label} is not valid UTF-8 JSON`, {cause: error});
  }
}

function exactObject(value, path, keys) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new CommitmentQualityError(`${path} must be an object`);
  }
  const expected = new Set(keys);
  const actual = Object.keys(value);
  if (actual.length !== expected.size || actual.some(key => !expected.has(key))) {
    throw new CommitmentQualityError(`${path} must contain exactly: ${[...expected].sort().join(', ')}`);
  }
  return value;
}

function safeString(value, path, pattern = SAFE_ID) {
  if (typeof value !== 'string' || !pattern.test(value)) {
    throw new CommitmentQualityError(`${path} has an unsafe value`);
  }
  return value;
}

function boundedText(value, path, maximum = 500) {
  if (typeof value !== 'string') {
    throw new CommitmentQualityError(`${path} must be text`);
  }
  const trimmed = value.trim();
  if (!trimmed || trimmed.length > maximum || trimmed.includes('\0')) {
    throw new CommitmentQualityError(`${path} must contain 1 to ${maximum} safe characters`);
  }
  return trimmed;
}

function optionalText(value, path, maximum = 120) {
  if (value === null) return null;
  return boundedText(value, path, maximum);
}

function stringList(value, path, maximum = 8) {
  if (!Array.isArray(value) || value.length > maximum) {
    throw new CommitmentQualityError(`${path} must be a bounded array`);
  }
  const result = value.map((item, index) => safeString(item, `${path}[${index}]`));
  if (new Set(result).size !== result.length) {
    throw new CommitmentQualityError(`${path} contains duplicates`);
  }
  return result;
}

function isSubset(subset, superset) {
  for (const item of subset) {
    if (!superset.has(item)) return false;
  }
  return true;
}

function equalCounts(actual, expected) {
  const actualKeys = Object.keys(actual);
  const expectedKeys = Object.keys(expected);
  if (actualKeys.length !== expectedKeys.length) return false;
  return expectedKeys.every(key => actual[key] === expected[key]);
}

export function validateFixture(document) {
  exactObject(document, 'fixture', ['schemaVersion', 'kind', 'generation', 'contentSource', 'cases']);
  if (document.schemaVersion !== SCHEMA_VERSION) {
    throw new CommitmentQualityError('fixture schemaVersion is unsupported');
  }
  if (document.kind !== FIXTURE_KIND) {
    throw new CommitmentQualityError('fixture kind is invalid');
  }
  if (document.generation !== PUBLIC_GENERATION) {
    throw new CommitmentQualityError('fixture generation is not canonical');
  }
  if (document.contentSource !== PUBLIC_SOURCE) {
    throw new CommitmentQualityError('fixture must contain only public synthetic material');
  }
  const cases = document.cases;
  if (!Array.isArray(cases) || cases.length !== 48) {
    throw new CommitmentQualityError('canonical fixture must contain exactly 48 cases');
  }

  const seen = new Set();
  const languageCounts = {};
  const labelCounts = {};
  for (let index = 0; index < cases.length; index += 1) {
    const item = cases[index];
    const path = `cases[${index}]`;
    exactObject(item, path, ['id', 'language', 'label', 'transcript', 'actionItem', 'expected']);
    const caseId = safeString(item.id, `${path}.id`);
    if (seen.has(caseId)) {
      throw new CommitmentQualityError(`duplicate case id: ${caseId}`);
    }
    seen.add(caseId);
    if (!LANGUAGES.has(item.language)) {
      throw new CommitmentQualityError(`${path}.language is invalid`);
    }
    if (!LABELS.has(item.label)) {
      throw new CommitmentQualityError(`${path}.label is invalid`);
    }
    languageCounts[item.language] = (languageCounts[item.language] ?? 0) + 1;
    labelCounts[item.label] = (labelCounts[item.label] ?? 0) + 1;

    const transcript = item.transcript;
    if (!Array.isArray(transcript) || transcript.length < 1 || transcript.length > 4) {
      throw new CommitmentQualityError(`${path}.transcript must contain 1 to 4 turns`);
    }
    const turnIds = new Set();
    for (let turnIndex = 0; turnIndex < transcript.length; turnIndex += 1) {
      const turn = transcript[turnIndex];
      const turnPath = `${path}.transcript[${turnIndex}]`;
      exactObject(turn, turnPath, ['id', 'speaker', 'language', 'text']);
      const turnId = safeString(turn.id, `${turnPath}.id`);
      if (turnIds.has(turnId)) {
        throw new CommitmentQualityError(`${path}.transcript contains duplicate ids`);
      }
      turnIds.add(turnId);
      boundedText(turn.speaker, `${turnPath}.speaker`, 80);
      if (!LANGUAGES.has(turn.language)) {
        throw new CommitmentQualityError(`${turnPath}.language is invalid`);
      }
      boundedText(turn.text, `${turnPath}.text`);
    }

    const action = exactObject(item.actionItem, `${path}.actionItem`, ['text', 'owner', 'evidenceIDs']);
    boundedText(action.text, `${path}.actionItem.text`);
    if (typeof action.owner !== 'string' || action.owner.length > 80) {
      throw new CommitmentQualityError(`${path}.actionItem.owner is invalid`);
    }
    const actionEvidence = stringList(action.evidenceIDs, `${path}.actionItem.evidenceIDs`);
    if (actionEvidence.length === 0 || !isSubset(actionEvidence, turnIds)) {
      throw new CommitmentQualityError(`${path}.actionItem evidence must reference transcript turns`);
    }

    const expected = exactObject(item.expected, `${path}.expected`, ['candidate', 'owner', 'deadline', 'evidenceIDs']);
    if (typeof expected.candidate !== 'boolean') {
      throw new CommitmentQualityError(`${path}.expected.candidate must be boolean`);
    }
    const owner = optionalText(expected.owner, `${path}.expected.owner`, 80);
    const deadline = optionalText(expected.deadline, `${path}.expected.deadline`, 40);
    const expectedEvidence = stringList(expected.evidenceIDs, `${path}.expected.evidenceIDs`);
    const shouldBeCandidate = item.label === 'commitment';
    if (expected.candidate !== shouldBeCandidate) {
      throw new CommitmentQualityError(`${path} label and candidate truth disagree`);
    }
    if (expected.candidate) {
      if (expectedEvidence.length === 0 || !isSubset(expectedEvidence, new Set(actionEvidence))) {
        throw new CommitmentQualityError(`${path} candidate must carry direct action evidence`);
      }
    } else if (owner !== null || deadline !== null || expectedEvidence.length > 0) {
      throw new CommitmentQualityError(`${path} negative truth must not imply candidate fields`);
    }
  }

  if (!equalCounts(languageCounts, {en: 16, es: 16, mixed: 16})) {
    throw new CommitmentQualityError('fixture language distribution is invalid');
  }
  if (!equalCounts(labelCounts, {
    commitment: 12,
    suggestion: 9,
    hypothetical: 9,
    'status-report': 9,
    question: 9,
  })) {
    throw new CommitmentQualityError('fixture label distribution is invalid');
  }
  return document;
}

export function fixtureDigest(document) {
  return createHash('sha256').update(canonicalJson(document, 0), 'utf8').digest('hex');
}

export function folded(text) {
  return text.replaceAll('ß', 'ss').toLowerCase().normalize('NFKD').replace(/\p{Mn}/gu, '');
}

function tokens(text) {
  return folded(text).match(/[a-z0-9]+/g) ?? [];
}

function hasPattern(text, patterns) {
  return patterns.some(pattern => pattern.test(text));
}

const NEGATIVE_PATTERNS = [
  /\b(?:should|could|maybe|perhaps|suggest|might)\b/,
  /\b(?:deberiamos|podriamos|quiza|quizas|sugiero|tal vez)\b/,
  /\bif\b|\bsi\b.*\b(?:falla|fallara|pasan|pasaran)\b/,
  /\b(?:would|prepararia|enviariamos|asumiria)\b/,
  /\b(?:already|completed|finished|was completed|is reviewing)\b/,
  /\b(?:ya|fue terminada|esta revisando|termine|envie)\b/,
];
const POSITIVE_PATTERNS = [
  /\b(?:i will|we will|i['’]?ll|commit to)\b/,
  /\b(?:voy a|vamos a|me comprometo|yo me encargo)\b/,
  /\b(?:publicaremos|terminare|enviare|revisare|hare)\b/,
];
const STOP_WORDS = new Set([
  'about', 'after', 'before', 'consider', 'para', 'por', 'report', 'review',
  'the', 'this', 'that', 'with', 'will', 'your', 'revisar', 'enviar',
]);

function lexicalOverlap(left, right) {
  const leftTokens = new Set(tokens(left).filter(token => token.length >= 4 && !STOP_WORDS.has(token)));
  for (const token of tokens(right)) {
    if (token.length >= 4 && !STOP_WORDS.has(token) && leftTokens.has(token)) {
      return true;
    }
  }
  return false;
}

function normalizedDeadline(text) {
  const date = ISO_DATE.exec(text);
  if (date) return date[0];
  const value = folded(text);
  const aliasesByToken = [
    ['friday', [/\bfriday\b/, /\bviernes\b/]],
    ['monday', [/\bmonday\b/, /\blunes\b/]],
    ['tomorrow', [/\btomorrow\b/, /\bmanana\b/]],
  ];
  for (const [token, aliases] of aliasesByToken) {
    if (aliases.some(pattern => pattern.test(value))) {
      return token;
    }
  }
  return null;
}

export function observation(caseId, candidate, owner, deadline, evidenceIDs) {
  return {
    id: caseId,
    candidate,
    owner,
    deadline,
    evidenceIDs,
  };
}

export function deterministicObservation(item) {
  const action = item.actionItem;
  const evidenceById = new Map(item.transcript.map(turn => [turn.id, turn]));
  const evidence = action.evidenceIDs.map(id => evidenceById.get(id));
  const evidenceText = evidence.map(turn => turn.text).join(' ');
  const normalized = folded(evidenceText);
  const question = evidence.some(turn => turn.text.includes('?') || turn.text.includes('\u00bf'));
  const negative = question || hasPattern(normalized, NEGATIVE_PATTERNS);
  const positive = hasPattern(normalized, POSITIVE_PATTERNS);
  const grounded = lexicalOverlap(action.text, evidenceText);
  const candidate = positive && grounded && !negative;
  if (!candidate) {
    return observation(item.id, false, null, null, []);
  }

  let owner = action.owner.trim() || null;
  if (owner !== null) {
    const ownerFold = owner.toLowerCase();
    const ownerTurns = evidence.filter(turn => turn.speaker.toLowerCase() === ownerFold);
    if (ownerTurns.length === 0 || !hasPattern(folded(ownerTurns.map(turn => turn.text).join(' ')), POSITIVE_PATTERNS)) {
      owner = null;
    }
  }
  return observation(item.id, true, owner, normalizedDeadline(evidenceText), action.evidenceIDs);
}

export function validateObservations(document, fixture) {
  exactObject(document, 'observations', ['observations']);
  const values = document.observations;
  if (!Array.isArray(values) || values.length !== fixture.cases.length) {
    throw new CommitmentQualityError('adapter must return exactly one observation per case');
  }
  const expectedIds = new Set(fixture.cases.map(item => item.id));
  const seen = new Set();
  const result = [];
  for (let index = 0; index < values.length; index += 1) {
    const value = values[index];
    const path = `observations[${index}]`;
    exactObject(value, path, ['id', 'candidate', 'owner', 'deadline', 'evidenceIDs']);
    const caseId = safeString(value.id, `${path}.id`);
    if (!expectedIds.has(caseId) || seen.has(caseId)) {
      throw new CommitmentQualityError(`${path}.id is missing, duplicate, or unknown`);
    }
    seen.add(caseId);
    if (typeof value.candidate !== 'boolean') {
      throw new CommitmentQualityError(`${path}.candidate must be boolean`);
    }
    const owner = optionalText(value.owner, `${path}.owner`, 80);
    const deadline = optionalText(value.deadline, `${path}.deadline`, 40);
    const evidenceIDs = stringList(value.evidenceIDs, `${path}.evidenceIDs`);
    result.push(observation(caseId, value.candidate, owner, deadline, evidenceIDs));
  }
  return result;
}

function roundTo(value, digits) {
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
}

function ratio(numerator, denominator) {
  return denominator ? roundTo(numerator / denominator, 6) : null;
}

function groupedMetrics(groups) {
  const result = {};
  for (const [name, values] of Object.entries(groups)) {
    const positives = values.tp + values.fn;
    const negatives = values.tn + values.fp;
    result[name] = {
      caseCount: values.tp + values.fp + values.fn + values.tn,
      candidateRecall: ratio(values.tp, positives),
      falsePositiveRate: ratio(values.fp, negatives),
    };
  }
  return result;
}

export function score(fixture, rawObservations, adapter, {model = null, elapsedMs = null} = {}) {
  const observations = validateObservations({observations: rawObservations}, fixture);
  const byId = new Map(observations.map(item => [item.id, item]));
  const counters = {
    tp: 0, fp: 0, fn: 0, tn: 0,
    unsupported: 0,
    ownerFalsePositive: 0,
    deadlineFalsePositive: 0,
    ownerExpected: 0,
    ownerExact: 0,
    deadlineExpected: 0,
    deadlineExact: 0,
    evidenceExpected: 0,
    evidenceExact: 0,
  };
  const language = Object.fromEntries([...LANGUAGES].sort().map(name => [name, {tp: 0, fp: 0, fn: 0, tn: 0}]));
  const labels = Object.fromEntries([...LABELS].sort().map(name => [name, {tp: 0, fp: 0, fn: 0, tn: 0}]));
  const details = [];

  for (const item of fixture.cases) {
    const predicted = byId.get(item.id);
    const expected = item.expected;
    const transcriptIds = new Set(item.transcript.map(turn => turn.id));
    const actionIds = new Set(item.actionItem.evidenceIDs);
    const allowedIds = new Set([...actionIds].filter(id => transcriptIds.has(id)));
    const predictedIds = new Set(predicted.evidenceIDs);
    const evidenceValid = predictedIds.size > 0 && isSubset(predictedIds, allowedIds);
    const admitted = predicted.candidate && evidenceValid;
    const truth = expected.candidate;
    const key = admitted && truth ? 'tp' : admitted ? 'fp' : truth ? 'fn' : 'tn';
    counters[key] += 1;
    language[item.language][key] += 1;
    labels[item.label][key] += 1;
    if (predicted.candidate && !evidenceValid) {
      counters.unsupported += 1;
    }
    if (expected.owner === null && predicted.owner !== null) {
      counters.ownerFalsePositive += 1;
    }
    if (expected.deadline === null && predicted.deadline !== null) {
      counters.deadlineFalsePositive += 1;
    }
    if (expected.owner !== null) {
      counters.ownerExpected += 1;
      if (admitted && predicted.owner === expected.owner) {
        counters.ownerExact += 1;
      }
    }
    if (expected.deadline !== null) {
      counters.deadlineExpected += 1;
      if (admitted && predicted.deadline === expected.deadline) {
        counters.deadlineExact += 1;
      }
    }
    if (truth) {
      counters.evidenceExpected += 1;
      const expectedSet = new Set(expected.evidenceIDs);
      if (admitted && predictedIds.size === expectedSet.size && isSubset(predictedIds, expectedSet)) {
        counters.evidenceExact += 1;
      }
    }
    details.push({
      id: item.id,
      language: item.language,
      label: item.label,
      expected,
      observed: predicted,
      evidenceValid,
      admittedCandidate: admitted,
    });
  }

  const positive = counters.tp + counters.fn;
  const negative = counters.tn + counters.fp;
  const predictedPositive = counters.tp + counters.fp;
  const precision = ratio(counters.tp, predictedPositive);
  const recall = ratio(counters.tp, positive);
  const f1 = precision === null || recall === null || precision + recall === 0
    ? null
    : roundTo((2 * precision * recall) / (precision + recall), 6);
  const noOwnerTruth = fixture.cases.length - counters.ownerExpected;
  const noDeadlineTruth = fixture.cases.length - counters.deadlineExpected;
  const metrics = {
    candidatePrecision: precision,
    candidateRecall: recall,
    candidateF1: f1,
    falsePositiveRate: ratio(counters.fp, negative),
    unsupportedCandidateRate: ratio(counters.unsupported, fixture.cases.length),
    ownerExactRate: ratio(counters.ownerExact, counters.ownerExpected),
    ownerFalsePositiveRate: ratio(counters.ownerFalsePositive, noOwnerTruth),
    deadlineExactRate: ratio(counters.deadlineExact, counters.deadlineExpected),
    deadlineFalsePositiveRate: ratio(counters.deadlineFalsePositive, noDeadlineTruth),
    evidenceExactRate: ratio(counters.evidenceExact, counters.evidenceExpected),
  };
  const scorecard = {
    schemaVersion: SCHEMA_VERSION,
    kind: SCORECARD_KIND,
    fixtureGeneration: fixture.generation,
    fixtureSHA256: fixtureDigest(fixture),
    adapter,
    model,
    qualityDecision: 'review-required',
    productDecision: 'not-evaluated',
    counts: {
      caseCount: fixture.cases.length,
      positiveCount: positive,
      negativeCount: negative,
      truePositive: counters.tp,
      falsePositive: counters.fp,
      falseNegative: counters.fn,
      trueNegative: counters.tn,
      unsupportedCandidate: counters.unsupported,
      ownerFalsePositive: counters.ownerFalsePositive,
      deadlineFalsePositive: counters.deadlineFalsePositive,
    },
    metrics,
    byLanguage: groupedMetrics(language),
    byLabel: groupedMetrics(labels),
    elapsedMilliseconds: elapsedMs !== null ? roundTo(elapsedMs, 3) : null,
  };
  return [scorecard, details];
}

export function loopbackEndpoint(value) {
  let parsed;
  try {
    parsed = new URL(value);
  } catch (error) {
    throw new CommitmentQualityError('model endpoint must use an explicit loopback IP address', {cause: error});
  }
  // Check the literal authority host so shorthand IPv4 like 127.1 is rejected just like Python ipaddress.
  const authorityMatch = /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/(?:[^/?#@]*@)?(\[[^\]]+\]|[^:/?#]+)/.exec(value);
  const rawHost = authorityMatch ? authorityMatch[1] : '';
  const strippedRaw = rawHost.startsWith('[') && rawHost.endsWith(']') ? rawHost.slice(1, -1) : rawHost;
  const normalizedHost = parsed.hostname.startsWith('[') && parsed.hostname.endsWith(']')
    ? parsed.hostname.slice(1, -1)
    : parsed.hostname;
  const isExplicitIPv4 = isIPv4(strippedRaw);
  const isExplicitIPv6 = rawHost.startsWith('[') && rawHost.endsWith(']') && normalizedHost === '::1';
  if (!isExplicitIPv4 && !isExplicitIPv6) {
    throw new CommitmentQualityError('model endpoint must use an explicit loopback IP address');
  }
  const isLoopback = isExplicitIPv6 || (isExplicitIPv4 && strippedRaw.startsWith('127.'));
  if (parsed.protocol !== 'http:' || !isLoopback) {
    throw new CommitmentQualityError('model endpoint must be an explicit loopback HTTP URL');
  }
  if (parsed.username || parsed.password || parsed.search || parsed.hash) {
    throw new CommitmentQualityError('model endpoint must not contain credentials, query, or fragment');
  }
  if (!parsed.pathname.endsWith('/chat/completions')) {
    throw new CommitmentQualityError('model endpoint must end in /chat/completions');
  }
  return value;
}

export function modelPrompt(cases) {
  const payload = cases.map(item => ({
    id: item.id,
    transcript: item.transcript,
    generatedActionItem: item.actionItem,
  }));
  return (
    'Classify public synthetic meeting observations. A commitment requires an explicit '
    + 'future promise or assigned next step. Reject suggestions, hypotheticals, status '
    + 'reports, and questions even when generatedActionItem looks actionable. owner is '
    + 'only the exact speaker who explicitly promised; plural/group ownership is null. '
    + 'deadline is null, an ISO YYYY-MM-DD value, or one of friday, monday, tomorrow. '
    + 'evidenceIDs must contain only direct transcript ids that support both the action '
    + 'and its commitment status. Return JSON only as '
    + '{"observations":[{"id":"case-001","candidate":true,"owner":"Mara",'
    + '"deadline":"friday","evidenceIDs":["evidence-001-1"]}]}. '
    + 'For false candidates return null owner/deadline and an empty evidenceIDs array.\n\n'
    + JSON.stringify(payload)
  );
}

export function parseModelContent(content) {
  if (typeof content !== 'string') {
    throw new CommitmentQualityError('model response content is not text');
  }
  let value = content.trim();
  if (value.startsWith('```')) {
    value = value.replace(/^```(?:json)?\s*/, '').replace(/\s*```$/, '');
  }
  try {
    return parseStrictJson(value);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new CommitmentQualityError(error.message, {cause: error});
    }
    throw new CommitmentQualityError('model response is not one JSON object', {cause: error});
  }
}

export async function callLocalModel(endpoint, model, cases, timeout) {
  const body = JSON.stringify({
    model,
    temperature: 0,
    seed: 0,
    stream: false,
    max_tokens: 4096,
    response_format: {type: 'json_object'},
    messages: [
      {role: 'system', content: 'You are a strict meeting commitment classifier.'},
      {role: 'user', content: modelPrompt(cases)},
    ],
  });
  let response;
  try {
    response = await fetch(endpoint, {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body,
      signal: AbortSignal.timeout(timeout * 1000),
    });
  } catch (error) {
    throw new CommitmentQualityError(`local model request failed: ${error.message}`, {cause: error});
  }
  if (!response.ok) {
    throw new CommitmentQualityError(`local model request failed: HTTP ${response.status}`);
  }
  const chunks = [];
  let total = 0;
  try {
    for await (const chunk of response.body ?? []) {
      const buffer = Buffer.from(chunk);
      total += buffer.length;
      if (total > MAX_RESPONSE_BYTES) {
        throw new CommitmentQualityError('local model response exceeds the size limit');
      }
      chunks.push(buffer);
    }
  } catch (error) {
    if (error instanceof CommitmentQualityError) throw error;
    throw new CommitmentQualityError(`local model request failed: ${error.message}`, {cause: error});
  }
  let document;
  let content;
  try {
    const rawText = UTF8_DECODER.decode(Buffer.concat(chunks));
    document = parseStrictJson(rawText);
    content = document?.choices?.[0]?.message?.content;
    if (content === undefined) {
      throw new TypeError('missing content');
    }
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new CommitmentQualityError(error.message, {cause: error});
    }
    throw new CommitmentQualityError('local model response envelope is invalid', {cause: error});
  }
  return parseModelContent(content);
}

export async function localModelObservations(fixture, endpoint, model, batchSize, timeout) {
  const observations = [];
  const cases = fixture.cases;
  for (let start = 0; start < cases.length; start += batchSize) {
    const batch = cases.slice(start, start + batchSize);
    let document;
    try {
      document = await callLocalModel(endpoint, model, batch, timeout);
    } catch (error) {
      if (error instanceof CommitmentQualityError) {
        throw new CommitmentQualityError(
          `model batch ${batch[0].id}..${batch[batch.length - 1].id} failed: ${error.message}`,
          {cause: error},
        );
      }
      throw error;
    }
    const partialFixture = {...fixture, cases: batch};
    observations.push(...validateObservations(document, partialFixture));
  }
  return validateObservations({observations}, fixture);
}

export function writePrivateJson(inputPath, document) {
  const path = expandHome(inputPath);
  if (existsSync(path)) {
    throw new CommitmentQualityError(`output already exists: ${path}`);
  }
  mkdirSync(dirname(path), {recursive: true});
  let descriptor;
  try {
    descriptor = openSync(path, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
  } catch (error) {
    if (error?.code === 'EEXIST') {
      throw new CommitmentQualityError(`output already exists: ${path}`, {cause: error});
    }
    throw error;
  }
  try {
    fchmodSync(descriptor, 0o600);
    writeFileSync(descriptor, `${canonicalJson(document, 2)}\n`, 'utf8');
    closeSync(descriptor);
    descriptor = null;
  } catch (error) {
    if (descriptor !== null) closeSync(descriptor);
    try {
      unlinkSync(path);
    } catch {
      // Best-effort cleanup after partial write failure.
    }
    throw error;
  }
  if ((statSync(path).mode & 0o777) !== 0o600) {
    throw new CommitmentQualityError('private output is not owner-only');
  }
}

function nonnegativeInteger(value, path) {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
    throw new CommitmentQualityError(`${path} must be a nonnegative integer`);
  }
  return value;
}

function rate(value, path, optional = false) {
  if (value === null && optional) return value;
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0 || value > 1) {
    throw new CommitmentQualityError(`${path} must be a finite rate from zero to one`);
  }
  return value;
}

function validateGroupedMetrics(value, path, expectedNames, caseCount) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new CommitmentQualityError(`${path} groups are invalid`);
  }
  const actual = Object.keys(value);
  if (actual.length !== expectedNames.size || actual.some(key => !expectedNames.has(key))) {
    throw new CommitmentQualityError(`${path} groups are invalid`);
  }
  let total = 0;
  for (const [name, metrics] of Object.entries(value)) {
    exactObject(metrics, `${path}.${name}`, ['caseCount', 'candidateRecall', 'falsePositiveRate']);
    total += nonnegativeInteger(metrics.caseCount, `${path}.${name}.caseCount`);
    rate(metrics.candidateRecall, `${path}.${name}.candidateRecall`, true);
    rate(metrics.falsePositiveRate, `${path}.${name}.falsePositiveRate`, true);
  }
  if (total !== caseCount) {
    throw new CommitmentQualityError(`${path} case counts do not match the scorecard`);
  }
}

export function numericMetrics(scorecard) {
  exactObject(scorecard, 'scorecard', [
    'schemaVersion', 'kind', 'fixtureGeneration', 'fixtureSHA256', 'adapter',
    'model', 'qualityDecision', 'productDecision', 'counts', 'metrics',
    'byLanguage', 'byLabel', 'elapsedMilliseconds',
  ]);
  if (scorecard.schemaVersion !== SCHEMA_VERSION || scorecard.kind !== SCORECARD_KIND) {
    throw new CommitmentQualityError('scorecard schema is invalid');
  }
  if (scorecard.fixtureGeneration !== PUBLIC_GENERATION) {
    throw new CommitmentQualityError('scorecard fixture generation is invalid');
  }
  if (typeof scorecard.fixtureSHA256 !== 'string' || !/^[0-9a-f]{64}$/.test(scorecard.fixtureSHA256)) {
    throw new CommitmentQualityError('scorecard fixtureSHA256 is invalid');
  }
  safeString(scorecard.adapter, 'scorecard.adapter');
  if (scorecard.model !== null) {
    safeString(scorecard.model, 'scorecard.model', SAFE_MODEL);
  }
  if (scorecard.qualityDecision !== 'review-required' || scorecard.productDecision !== 'not-evaluated') {
    throw new CommitmentQualityError('scorecard must not declare an automatic winner');
  }

  const counts = exactObject(scorecard.counts, 'scorecard.counts', [
    'caseCount', 'positiveCount', 'negativeCount', 'truePositive',
    'falsePositive', 'falseNegative', 'trueNegative', 'unsupportedCandidate',
    'ownerFalsePositive', 'deadlineFalsePositive',
  ]);
  for (const [key, value] of Object.entries(counts)) {
    nonnegativeInteger(value, `scorecard.counts.${key}`);
  }
  if (counts.caseCount !== counts.positiveCount + counts.negativeCount) {
    throw new CommitmentQualityError('scorecard positive and negative counts are inconsistent');
  }
  if (counts.positiveCount !== counts.truePositive + counts.falseNegative) {
    throw new CommitmentQualityError('scorecard positive classification counts are inconsistent');
  }
  if (counts.negativeCount !== counts.trueNegative + counts.falsePositive) {
    throw new CommitmentQualityError('scorecard negative classification counts are inconsistent');
  }
  for (const key of ['unsupportedCandidate', 'ownerFalsePositive', 'deadlineFalsePositive']) {
    if (counts[key] > counts.caseCount) {
      throw new CommitmentQualityError(`scorecard ${key} exceeds the case count`);
    }
  }

  const metrics = scorecard.metrics;
  const required = new Set([
    'candidatePrecision', 'candidateRecall', 'candidateF1', 'falsePositiveRate',
    'unsupportedCandidateRate', 'ownerExactRate', 'ownerFalsePositiveRate',
    'deadlineExactRate', 'deadlineFalsePositiveRate', 'evidenceExactRate',
  ]);
  if (metrics === null || typeof metrics !== 'object' || Array.isArray(metrics)) {
    throw new CommitmentQualityError('scorecard metrics are invalid');
  }
  const metricKeys = Object.keys(metrics);
  if (metricKeys.length !== required.size || metricKeys.some(key => !required.has(key))) {
    throw new CommitmentQualityError('scorecard metrics are invalid');
  }
  for (const [key, value] of Object.entries(metrics)) {
    rate(value, `scorecard.metrics.${key}`, true);
  }
  validateGroupedMetrics(scorecard.byLanguage, 'scorecard.byLanguage', LANGUAGES, counts.caseCount);
  validateGroupedMetrics(scorecard.byLabel, 'scorecard.byLabel', LABELS, counts.caseCount);
  const elapsed = scorecard.elapsedMilliseconds;
  if (elapsed !== null && (typeof elapsed !== 'number' || !Number.isFinite(elapsed) || elapsed < 0)) {
    throw new CommitmentQualityError('scorecard elapsedMilliseconds is invalid');
  }
  return metrics;
}

export function compare(left, right) {
  const leftMetrics = numericMetrics(left);
  const rightMetrics = numericMetrics(right);
  for (const key of ['fixtureGeneration', 'fixtureSHA256']) {
    if (left[key] !== right[key]) {
      throw new CommitmentQualityError('scorecards do not describe the same fixture');
    }
  }
  const deltas = {};
  for (const key of Object.keys(leftMetrics).sort()) {
    const leftValue = leftMetrics[key];
    const rightValue = rightMetrics[key];
    deltas[key] = leftValue === null || rightValue === null ? null : roundTo(rightValue - leftValue, 6);
  }
  return {
    schemaVersion: SCHEMA_VERSION,
    kind: COMPARISON_KIND,
    fixtureGeneration: left.fixtureGeneration,
    fixtureSHA256: left.fixtureSHA256,
    leftAdapter: left.adapter,
    rightAdapter: right.adapter,
    metricDeltaRightMinusLeft: deltas,
    winner: 'not-evaluated',
    productDecision: 'not-evaluated',
  };
}

function parseCli(argv) {
  if (argv.length === 0) {
    throw new CommitmentQualityError('command is required (validate, run, compare)');
  }
  const [command, ...rest] = argv;
  const options = {
    command,
    fixture: null,
    adapter: null,
    endpoint: null,
    model: null,
    batchSize: 8,
    timeout: 180,
    detailsOutput: null,
    left: null,
    right: null,
  };
  for (let index = 0; index < rest.length; index += 1) {
    const flag = rest[index];
    const next = () => {
      if (index + 1 >= rest.length) {
        throw new CommitmentQualityError(`${flag} requires a value`);
      }
      index += 1;
      return rest[index];
    };
    if (command === 'validate' && flag === '--fixture') {
      options.fixture = next();
    } else if (command === 'compare' && flag === '--left') {
      options.left = next();
    } else if (command === 'compare' && flag === '--right') {
      options.right = next();
    } else if (command === 'run' && flag === '--fixture') {
      options.fixture = next();
    } else if (command === 'run' && flag === '--adapter') {
      options.adapter = next();
    } else if (command === 'run' && flag === '--endpoint') {
      options.endpoint = next();
    } else if (command === 'run' && flag === '--model') {
      options.model = next();
    } else if (command === 'run' && flag === '--batch-size') {
      const raw = next();
      if (!/^-?\d+$/.test(raw)) {
        throw new CommitmentQualityError('batch-size must be an integer');
      }
      options.batchSize = Number(raw);
    } else if (command === 'run' && flag === '--timeout') {
      const raw = Number(next());
      if (!Number.isFinite(raw)) {
        throw new CommitmentQualityError('timeout must be a number');
      }
      options.timeout = raw;
    } else if (command === 'run' && flag === '--details-output') {
      options.detailsOutput = next();
    } else {
      throw new CommitmentQualityError(`unknown argument: ${flag}`);
    }
  }
  if (command === 'validate') {
    if (!options.fixture) throw new CommitmentQualityError('--fixture is required');
  } else if (command === 'compare') {
    if (!options.left || !options.right) throw new CommitmentQualityError('--left and --right are required');
  } else if (command === 'run') {
    if (!options.fixture) throw new CommitmentQualityError('--fixture is required');
    if (options.adapter !== 'deterministic' && options.adapter !== 'openai-compatible') {
      throw new CommitmentQualityError('--adapter must be deterministic or openai-compatible');
    }
  } else {
    throw new CommitmentQualityError(`unknown command: ${command}`);
  }
  return options;
}

export async function main(argv = process.argv.slice(2), stdout = process.stdout) {
  const args = parseCli(argv);
  if (args.command === 'validate') {
    const fixture = validateFixture(loadJson(args.fixture, 'fixture'));
    stdout.write(`${canonicalJson({
      kind: FIXTURE_KIND,
      generation: fixture.generation,
      caseCount: fixture.cases.length,
      sha256: fixtureDigest(fixture),
    })}\n`);
    return 0;
  }
  if (args.command === 'compare') {
    const document = compare(
      loadJson(args.left, 'left scorecard'),
      loadJson(args.right, 'right scorecard'),
    );
    stdout.write(`${canonicalJson(document)}\n`);
    return 0;
  }

  const fixture = validateFixture(loadJson(args.fixture, 'fixture'));
  const started = performance.now();
  let adapter;
  let model;
  let observations;
  if (args.adapter === 'deterministic') {
    if (args.endpoint || args.model) {
      throw new CommitmentQualityError('deterministic adapter does not accept endpoint or model');
    }
    adapter = 'research-deterministic-v1';
    model = null;
    observations = fixture.cases.map(item => deterministicObservation(item));
  } else {
    if (!args.endpoint || !args.model) {
      throw new CommitmentQualityError('local model adapter requires endpoint and model');
    }
    const endpoint = loopbackEndpoint(args.endpoint);
    model = safeString(args.model, 'model', SAFE_MODEL);
    if (args.batchSize < 1 || args.batchSize > 12 || args.timeout < 1 || args.timeout > 900) {
      throw new CommitmentQualityError('batch-size or timeout is outside the safe range');
    }
    adapter = 'loopback-openai-compatible-v1';
    observations = await localModelObservations(fixture, endpoint, model, args.batchSize, args.timeout);
  }
  const [scorecard, details] = score(fixture, observations, adapter, {
    model,
    elapsedMs: performance.now() - started,
  });
  if (args.detailsOutput) {
    writePrivateJson(args.detailsOutput, {
      schemaVersion: SCHEMA_VERSION,
      kind: 'commitment-quality-details',
      fixtureGeneration: fixture.generation,
      fixtureSHA256: fixtureDigest(fixture),
      adapter,
      model,
      cases: details,
    });
  }
  stdout.write(`${canonicalJson(scorecard)}\n`);
  return 0;
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  main().then(
    code => process.exit(code),
    error => {
      if (error instanceof CommitmentQualityError) {
        process.stderr.write(`commitment quality error: ${error.message}\n`);
        process.exit(2);
      }
      throw error;
    },
  );
}
