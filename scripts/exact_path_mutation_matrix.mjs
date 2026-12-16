#!/usr/bin/env node
// Validate exact-path mutation observations into a threshold-free host receipt.

import {realpathSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import * as foundation from './exact_path_matrix.mjs';
import {canonicalJson} from './strict_json.mjs';

export {foundation};

export const REPOSITORY = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const DEFAULT_CONTRACT = join(REPOSITORY, 'docs', 'evidence', 'exact-path-mutation-matrix.json');
export const DEFAULT_RESOURCE_CONTRACT = join(REPOSITORY, 'docs', 'evidence', 'resource-baseline-matrix.json');

export const CONTRACT_KEYS = new Set([
  'schemaVersion',
  'hostReceiptSchemaVersion',
  'fixtureVersion',
  'measurementPolicyVersion',
  'reviewPolicyVersion',
  'buildConfiguration',
  'canonicalScales',
  'dimension',
  'runsPerBatch',
  'resultLimit',
  'batchSizes',
  'minimumObservations',
  'rebuildLifecycle',
  'mutationLifecycle',
  'supportedOperatingSystemMajors',
]);

export const OBSERVATION_KEYS = new Set([
  'schemaVersion',
  'fixtureVersion',
  'measurementPolicyVersion',
  'buildConfiguration',
  'host',
  'configuration',
  'engines',
  'agreement',
]);

export const CONFIGURATION_KEYS = new Set([
  'corpusSize',
  'dimension',
  'runsPerBatch',
  'resultLimit',
  'batchSizes',
  'rawEmbeddingBytes',
  'fixturePreparationMilliseconds',
  'rebuildLifecycle',
  'mutationLifecycle',
]);

export const ENGINE_KEYS = new Set(['engine', 'fullRebuildMilliseconds', 'mutations']);
export const MUTATION_KEYS = new Set(['operation', 'batchSize', 'wallMilliseconds']);
export const AGREEMENT_KEYS = new Set([
  'comparisonCount',
  'expectedTopHitCount',
  'topHitMatchCount',
  'exactRankMatchCount',
  'topKSetMatchCount',
]);

export const RECEIPT_KEYS = new Set([
  'schemaVersion',
  'kind',
  'generatedAt',
  'sourceCommit',
  'toolchain',
  'fixtureVersion',
  'measurementPolicyVersion',
  'reviewPolicyVersion',
  'buildConfiguration',
  'hostProfile',
  'host',
  'configuration',
  'outcome',
  'scales',
]);

export const RECEIPT_CONFIGURATION_KEYS = new Set([
  'dimension',
  'runsPerBatch',
  'resultLimit',
  'batchSizes',
  'minimumObservations',
  'rebuildLifecycle',
  'mutationLifecycle',
]);

export const RECEIPT_SCALE_KEYS = new Set([
  'corpusSize',
  'state',
  'observationCount',
  'rawEmbeddingBytes',
  'fixturePreparationMilliseconds',
  'engines',
  'agreement',
]);

export const RECEIPT_ENGINE_KEYS = new Set([
  'engine',
  'fullRebuildMilliseconds',
  'mutations',
]);

export const RECEIPT_MUTATION_KEYS = new Set([
  'operation',
  'batchSize',
  'wallMilliseconds',
]);

export const RECEIPT_WALL_KEYS = new Set([
  'p50Observation',
  'p95Observation',
  'maximumObservation',
  'withinObservationP95ToP50Ratio',
]);

export const ENGINE_ORDER = Object.freeze(['accelerateExact', 'sqliteVecExact']);
export const OPERATION_ORDER = Object.freeze(['add', 'update', 'delete']);
export const SCALE_STATES = new Set(['review-required', 'incomplete', 'agreement-failed']);

export const MatrixError = foundation.MatrixError;

function arrayEquals(left, right) {
  return Array.isArray(left)
    && Array.isArray(right)
    && left.length === right.length
    && left.every((item, index) => item === right[index]);
}

function nowUtcSeconds() {
  return new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
}

export function loadContract(contractPath = DEFAULT_CONTRACT) {
  const raw = foundation.exactObject(
    foundation.readJson(contractPath, 'mutation matrix contract'),
    CONTRACT_KEYS,
    'contract',
  );
  const expectedVersions = {
    schemaVersion: 1,
    hostReceiptSchemaVersion: 1,
    fixtureVersion: 'synthetic-exact-path-mutation-v1',
    measurementPolicyVersion: 'alternating-mutation-engine-order-v1',
    reviewPolicyVersion: 'human-threshold-free-mutation-review-v1',
    buildConfiguration: 'release',
    rebuildLifecycle: 'control-source-publication-vs-candidate-prepared-vectors-v1',
    mutationLifecycle: 'control-authoritative-source-publication-vs-candidate-prepared-vectors-v1',
  };
  for (const [key, expected] of Object.entries(expectedVersions)) {
    if (raw[key] !== expected) {
      throw new MatrixError(`contract.${key} is not supported`);
    }
  }
  const scales = raw.canonicalScales;
  if (
    !Array.isArray(scales)
    || scales.some(value => typeof value !== 'number' || !Number.isInteger(value))
    || !arrayEquals(scales, [1_000, 10_000, 50_000, 100_000])
  ) {
    throw new MatrixError('contract canonical scales are not supported');
  }
  const batchSizes = raw.batchSizes;
  if (
    !Array.isArray(batchSizes)
    || batchSizes.some(value => typeof value !== 'number' || !Number.isInteger(value))
    || !arrayEquals(batchSizes, [1, 10, 100])
  ) {
    throw new MatrixError('contract batch sizes are not supported');
  }
  for (const [key, expected] of [
    ['dimension', 512],
    ['runsPerBatch', 5],
    ['resultLimit', 10],
    ['minimumObservations', 3],
  ]) {
    if (foundation.integer(raw[key], `contract.${key}`, 1) !== expected) {
      throw new MatrixError(`contract.${key} is not supported`);
    }
  }
  const majors = raw.supportedOperatingSystemMajors;
  if (
    !Array.isArray(majors)
    || majors.some(value => typeof value !== 'number' || !Number.isInteger(value))
    || !arrayEquals(majors, [26])
  ) {
    throw new MatrixError('contract operating-system matrix is not supported');
  }
  return raw;
}

export function validateDistribution(raw, expectedCount, label) {
  const distribution = foundation.exactObject(raw, foundation.DISTRIBUTION_KEYS, label);
  if (foundation.integer(distribution.sampleCount, `${label}.sampleCount`, 1) !== expectedCount) {
    throw new MatrixError(`${label}.sampleCount is inconsistent`);
  }
  const p50 = foundation.finite(distribution.p50Milliseconds, `${label}.p50Milliseconds`);
  const p95 = foundation.finite(distribution.p95Milliseconds, `${label}.p95Milliseconds`);
  const maximum = foundation.finite(distribution.maximumMilliseconds, `${label}.maximumMilliseconds`);
  if (!(p50 <= p95 && p95 <= maximum)) {
    throw new MatrixError(`${label} percentiles are not monotonic`);
  }
  return {
    sampleCount: expectedCount,
    p50Milliseconds: p50,
    p95Milliseconds: p95,
    maximumMilliseconds: maximum,
  };
}

export function expectedAgreement(contract) {
  const comparisons = 1 + contract.batchSizes.length * contract.runsPerBatch * OPERATION_ORDER.length;
  const expectedTopHits = 1 + contract.batchSizes.length * contract.runsPerBatch * 2;
  return [comparisons, expectedTopHits];
}

export function validateConfiguration(raw, contract, label) {
  const configuration = foundation.exactObject(raw, CONFIGURATION_KEYS, label);
  const corpusSize = foundation.integer(configuration.corpusSize, `${label}.corpusSize`, 1);
  if (!contract.canonicalScales.includes(corpusSize)) {
    throw new MatrixError(`${label}.corpusSize is not canonical`);
  }
  for (const key of ['dimension', 'runsPerBatch', 'resultLimit']) {
    if (foundation.integer(configuration[key], `${label}.${key}`, 1) !== contract[key]) {
      throw new MatrixError(`${label}.${key} does not match the contract`);
    }
  }
  if (!arrayEquals(configuration.batchSizes, contract.batchSizes)) {
    throw new MatrixError(`${label}.batchSizes does not match the contract`);
  }
  const expectedBytes = corpusSize * contract.dimension * 4;
  if (foundation.integer(configuration.rawEmbeddingBytes, `${label}.rawEmbeddingBytes`, 1) !== expectedBytes) {
    throw new MatrixError(`${label}.rawEmbeddingBytes is inconsistent`);
  }
  const fixture = foundation.finite(
    configuration.fixturePreparationMilliseconds,
    `${label}.fixturePreparationMilliseconds`,
  );
  for (const key of ['rebuildLifecycle', 'mutationLifecycle']) {
    if (configuration[key] !== contract[key]) {
      throw new MatrixError(`${label}.${key} does not match the contract`);
    }
  }
  return {
    ...configuration,
    fixturePreparationMilliseconds: fixture,
  };
}

export function validateEngines(raw, contract, label) {
  if (!Array.isArray(raw) || raw.length !== ENGINE_ORDER.length) {
    throw new MatrixError(`${label}.engines must contain the two exact engines`);
  }
  const expectedMutations = [];
  for (const batch of contract.batchSizes) {
    for (const operation of OPERATION_ORDER) {
      expectedMutations.push([operation, batch]);
    }
  }
  const engines = [];
  for (let engineIndex = 0; engineIndex < ENGINE_ORDER.length; engineIndex += 1) {
    const engineName = ENGINE_ORDER[engineIndex];
    const engineLabel = `${label}.engines[${engineIndex}]`;
    const engine = foundation.exactObject(raw[engineIndex], ENGINE_KEYS, engineLabel);
    if (engine.engine !== engineName) {
      throw new MatrixError(`${label}.engines must use canonical order`);
    }
    const {mutations} = engine;
    if (!Array.isArray(mutations) || mutations.length !== expectedMutations.length) {
      throw new MatrixError(`${engineLabel}.mutations must cover every batch operation`);
    }
    const parsedMutations = [];
    for (let mutationIndex = 0; mutationIndex < expectedMutations.length; mutationIndex += 1) {
      const [operation, batchSize] = expectedMutations[mutationIndex];
      const mutationLabel = `${engineLabel}.mutations[${mutationIndex}]`;
      const mutation = foundation.exactObject(mutations[mutationIndex], MUTATION_KEYS, mutationLabel);
      if (
        mutation.operation !== operation
        || foundation.integer(mutation.batchSize, `${mutationLabel}.batchSize`, 1) !== batchSize
      ) {
        throw new MatrixError(`${engineLabel}.mutations must use canonical order`);
      }
      parsedMutations.push({
        operation,
        batchSize,
        wallMilliseconds: validateDistribution(
          mutation.wallMilliseconds,
          contract.runsPerBatch,
          `${mutationLabel}.wallMilliseconds`,
        ),
      });
    }
    engines.push({
      engine: engineName,
      fullRebuildMilliseconds: foundation.finite(
        engine.fullRebuildMilliseconds,
        `${engineLabel}.fullRebuildMilliseconds`,
      ),
      mutations: parsedMutations,
    });
  }
  return engines;
}

export function validateAgreement(raw, contract, label) {
  const agreement = foundation.exactObject(raw, AGREEMENT_KEYS, label);
  const [comparisons, expectedTopHits] = expectedAgreement(contract);
  if (foundation.integer(agreement.comparisonCount, `${label}.comparisonCount`, 1) !== comparisons) {
    throw new MatrixError(`${label}.comparisonCount is inconsistent`);
  }
  if (foundation.integer(agreement.expectedTopHitCount, `${label}.expectedTopHitCount`, 1) !== expectedTopHits) {
    throw new MatrixError(`${label}.expectedTopHitCount is inconsistent`);
  }
  const result = {
    comparisonCount: comparisons,
    expectedTopHitCount: expectedTopHits,
  };
  for (const key of ['topHitMatchCount', 'exactRankMatchCount', 'topKSetMatchCount']) {
    const value = foundation.integer(agreement[key], `${label}.${key}`);
    if (value > comparisons) {
      throw new MatrixError(`${label}.${key} exceeds its bound`);
    }
    result[key] = value;
  }
  return result;
}

export function validateObservation(raw, contract, profiles, profileId, label) {
  const observation = foundation.exactObject(raw, OBSERVATION_KEYS, label);
  if (foundation.integer(observation.schemaVersion, `${label}.schemaVersion`, 1) !== 1) {
    throw new MatrixError(`${label}.schemaVersion must be 1`);
  }
  for (const key of ['fixtureVersion', 'measurementPolicyVersion', 'buildConfiguration']) {
    if (observation[key] !== contract[key]) {
      throw new MatrixError(`${label}.${key} does not match the contract`);
    }
  }
  const host = foundation.validateHost(observation.host, contract, profiles, profileId, `${label}.host`);
  const configuration = validateConfiguration(observation.configuration, contract, `${label}.configuration`);
  const engines = validateEngines(observation.engines, contract, label);
  const agreement = validateAgreement(observation.agreement, contract, `${label}.agreement`);
  return {
    host,
    configuration,
    engines,
    agreement,
  };
}

export function observationWall(distributions) {
  const ratios = distributions.map(distribution => foundation.timingRatio(
    distribution.p50Milliseconds,
    distribution.p95Milliseconds,
  ));
  return {
    p50Observation: foundation.nearestRank(distributions.map(distribution => distribution.p50Milliseconds)),
    p95Observation: foundation.nearestRank(distributions.map(distribution => distribution.p95Milliseconds)),
    maximumObservation: foundation.nearestRank(distributions.map(distribution => distribution.maximumMilliseconds)),
    withinObservationP95ToP50Ratio: ratios.some(ratio => ratio === null)
      ? null
      : foundation.nearestRank(ratios),
  };
}

export function aggregateScale(corpusSize, observations, contract) {
  const required = contract.minimumObservations;
  if (observations.length > required) {
    throw new MatrixError(`scale ${corpusSize} has excess observations`);
  }
  if (observations.length < required) {
    return {
      corpusSize,
      state: 'incomplete',
      observationCount: observations.length,
      rawEmbeddingBytes: corpusSize * contract.dimension * 4,
      fixturePreparationMilliseconds: null,
      engines: [],
      agreement: null,
    };
  }
  const engineRows = [];
  const mutationCount = contract.batchSizes.length * OPERATION_ORDER.length;
  for (let engineIndex = 0; engineIndex < ENGINE_ORDER.length; engineIndex += 1) {
    const engineName = ENGINE_ORDER[engineIndex];
    const sourceEngines = observations.map(item => item.engines[engineIndex]);
    const mutations = [];
    for (let mutationIndex = 0; mutationIndex < mutationCount; mutationIndex += 1) {
      const sourceMutations = sourceEngines.map(engine => engine.mutations[mutationIndex]);
      mutations.push({
        operation: sourceMutations[0].operation,
        batchSize: sourceMutations[0].batchSize,
        wallMilliseconds: observationWall(sourceMutations.map(mutation => mutation.wallMilliseconds)),
      });
    }
    engineRows.push({
      engine: engineName,
      fullRebuildMilliseconds: foundation.nearestRank(
        sourceEngines.map(engine => engine.fullRebuildMilliseconds),
      ),
      mutations,
    });
  }
  const agreement = {};
  for (const key of AGREEMENT_KEYS) {
    agreement[key] = observations.reduce((sum, item) => sum + item.agreement[key], 0);
  }
  const [comparisons, expectedTopHits] = expectedAgreement(contract);
  const expectedComparisons = required * comparisons;
  const expectedHits = required * expectedTopHits;
  const agreementComplete = (
    agreement.comparisonCount === expectedComparisons
    && agreement.expectedTopHitCount === expectedHits
    && agreement.topHitMatchCount === expectedComparisons
    && agreement.topKSetMatchCount === expectedComparisons
  );
  return {
    corpusSize,
    state: agreementComplete ? 'review-required' : 'agreement-failed',
    observationCount: required,
    rawEmbeddingBytes: corpusSize * contract.dimension * 4,
    fixturePreparationMilliseconds: foundation.nearestRank(
      observations.map(item => item.configuration.fixturePreparationMilliseconds),
    ),
    engines: engineRows,
    agreement,
  };
}

export function validateNearestRank(raw, expectedCount, label, minimum = 0) {
  const distribution = foundation.exactObject(raw, foundation.NEAREST_RANK_KEYS, label);
  if (foundation.integer(distribution.sampleCount, `${label}.sampleCount`, 1) !== expectedCount) {
    throw new MatrixError(`${label}.sampleCount is inconsistent`);
  }
  const p50 = foundation.finite(distribution.p50, `${label}.p50`, minimum);
  const p95 = foundation.finite(distribution.p95, `${label}.p95`, minimum);
  const maximum = foundation.finite(distribution.maximum, `${label}.maximum`, minimum);
  if (!(p50 <= p95 && p95 <= maximum)) {
    throw new MatrixError(`${label} percentiles are not monotonic`);
  }
  return distribution;
}

export function validateReceiptWall(raw, required, label) {
  const wall = foundation.exactObject(raw, RECEIPT_WALL_KEYS, label);
  for (const key of ['p50Observation', 'p95Observation', 'maximumObservation']) {
    validateNearestRank(wall[key], required, `${label}.${key}`);
  }
  const ratios = wall.withinObservationP95ToP50Ratio;
  if (ratios !== null) {
    validateNearestRank(ratios, required, `${label}.withinObservationP95ToP50Ratio`, 1);
  }
  return wall;
}

export function validateReceiptEngines(raw, contract, label) {
  if (!Array.isArray(raw) || raw.length !== ENGINE_ORDER.length) {
    throw new MatrixError(`${label}.engines must contain the two exact engines`);
  }
  const required = contract.minimumObservations;
  const expectedMutations = [];
  for (const batch of contract.batchSizes) {
    for (const operation of OPERATION_ORDER) {
      expectedMutations.push([operation, batch]);
    }
  }
  for (let engineIndex = 0; engineIndex < ENGINE_ORDER.length; engineIndex += 1) {
    const engineName = ENGINE_ORDER[engineIndex];
    const engineLabel = `${label}.engines[${engineIndex}]`;
    const engine = foundation.exactObject(raw[engineIndex], RECEIPT_ENGINE_KEYS, engineLabel);
    if (engine.engine !== engineName) {
      throw new MatrixError(`${label}.engines must use canonical order`);
    }
    validateNearestRank(engine.fullRebuildMilliseconds, required, `${engineLabel}.fullRebuildMilliseconds`);
    const {mutations} = engine;
    if (!Array.isArray(mutations) || mutations.length !== expectedMutations.length) {
      throw new MatrixError(`${engineLabel}.mutations are incomplete`);
    }
    for (let mutationIndex = 0; mutationIndex < expectedMutations.length; mutationIndex += 1) {
      const [operation, batchSize] = expectedMutations[mutationIndex];
      const mutationLabel = `${engineLabel}.mutations[${mutationIndex}]`;
      const mutation = foundation.exactObject(mutations[mutationIndex], RECEIPT_MUTATION_KEYS, mutationLabel);
      if (
        mutation.operation !== operation
        || foundation.integer(mutation.batchSize, `${mutationLabel}.batchSize`, 1) !== batchSize
      ) {
        throw new MatrixError(`${engineLabel}.mutations must use canonical order`);
      }
      validateReceiptWall(mutation.wallMilliseconds, required, `${mutationLabel}.wallMilliseconds`);
    }
  }
}

export function validateReceiptAgreement(raw, contract, required, label) {
  const agreement = foundation.exactObject(raw, AGREEMENT_KEYS, label);
  const [comparisons, expectedHits] = expectedAgreement(contract);
  const expectedComparisons = comparisons * required;
  const expectedTopHits = expectedHits * required;
  if (foundation.integer(agreement.comparisonCount, `${label}.comparisonCount`, 1) !== expectedComparisons) {
    throw new MatrixError(`${label}.comparisonCount is inconsistent`);
  }
  if (foundation.integer(agreement.expectedTopHitCount, `${label}.expectedTopHitCount`, 1) !== expectedTopHits) {
    throw new MatrixError(`${label}.expectedTopHitCount is inconsistent`);
  }
  const values = {};
  for (const key of ['topHitMatchCount', 'exactRankMatchCount', 'topKSetMatchCount']) {
    values[key] = foundation.integer(agreement[key], `${label}.${key}`);
    if (values[key] > expectedComparisons) {
      throw new MatrixError(`${label}.${key} exceeds its bound`);
    }
  }
  return values.topHitMatchCount === expectedComparisons && values.topKSetMatchCount === expectedComparisons;
}

export function validateReceiptScale(raw, corpusSize, contract, label) {
  const scale = foundation.exactObject(raw, RECEIPT_SCALE_KEYS, label);
  if (foundation.integer(scale.corpusSize, `${label}.corpusSize`, 1) !== corpusSize) {
    throw new MatrixError(`${label}.corpusSize is inconsistent`);
  }
  const state = foundation.boundedString(scale.state, `${label}.state`, 32);
  if (!SCALE_STATES.has(state)) {
    throw new MatrixError(`${label}.state is invalid`);
  }
  const count = foundation.integer(scale.observationCount, `${label}.observationCount`);
  const required = contract.minimumObservations;
  if (count > required) {
    throw new MatrixError(`${label}.observationCount exceeds the contract`);
  }
  const expectedBytes = corpusSize * contract.dimension * 4;
  if (foundation.integer(scale.rawEmbeddingBytes, `${label}.rawEmbeddingBytes`, 1) !== expectedBytes) {
    throw new MatrixError(`${label}.rawEmbeddingBytes is inconsistent`);
  }
  if (count < required) {
    if (
      state !== 'incomplete'
      || scale.fixturePreparationMilliseconds !== null
      || !Array.isArray(scale.engines)
      || scale.engines.length !== 0
      || scale.agreement !== null
    ) {
      throw new MatrixError(`${label} incomplete state is inconsistent`);
    }
    return scale;
  }
  if (state === 'incomplete') {
    throw new MatrixError(`${label} complete evidence cannot be incomplete`);
  }
  validateNearestRank(scale.fixturePreparationMilliseconds, required, `${label}.fixturePreparationMilliseconds`);
  validateReceiptEngines(scale.engines, contract, label);
  const agreementComplete = validateReceiptAgreement(scale.agreement, contract, required, `${label}.agreement`);
  const expectedState = agreementComplete ? 'review-required' : 'agreement-failed';
  if (state !== expectedState) {
    throw new MatrixError(`${label}.state is inconsistent with agreement`);
  }
  return scale;
}

export function validateHostReceipt(raw, contract, profiles, label = 'mutation host receipt') {
  const receipt = foundation.exactObject(raw, RECEIPT_KEYS, label);
  if (foundation.integer(receipt.schemaVersion, `${label}.schemaVersion`, 1) !== contract.hostReceiptSchemaVersion) {
    throw new MatrixError(`${label}.schemaVersion is not supported`);
  }
  if (receipt.kind !== 'exact-path-mutation-host-receipt') {
    throw new MatrixError(`${label}.kind is not supported`);
  }
  foundation.utcTimestamp(receipt.generatedAt, `${label}.generatedAt`);
  if (typeof receipt.sourceCommit !== 'string' || !foundation.COMMIT.test(receipt.sourceCommit)) {
    throw new MatrixError(`${label}.sourceCommit is invalid`);
  }
  if (typeof receipt.toolchain !== 'string' || !foundation.TOOLCHAIN.test(receipt.toolchain)) {
    throw new MatrixError(`${label}.toolchain is invalid`);
  }
  for (const key of [
    'fixtureVersion',
    'measurementPolicyVersion',
    'reviewPolicyVersion',
    'buildConfiguration',
  ]) {
    if (receipt[key] !== contract[key]) {
      throw new MatrixError(`${label}.${key} does not match the contract`);
    }
  }
  const profileId = foundation.boundedString(receipt.hostProfile, `${label}.hostProfile`, 64);
  foundation.validateHost(receipt.host, contract, profiles, profileId, `${label}.host`);
  const configuration = foundation.exactObject(
    receipt.configuration,
    RECEIPT_CONFIGURATION_KEYS,
    `${label}.configuration`,
  );
  for (const key of ['dimension', 'runsPerBatch', 'resultLimit', 'minimumObservations']) {
    if (foundation.integer(configuration[key], `${label}.configuration.${key}`, 1) !== contract[key]) {
      throw new MatrixError(`${label}.configuration.${key} is inconsistent`);
    }
  }
  if (!arrayEquals(configuration.batchSizes, contract.batchSizes)) {
    throw new MatrixError(`${label}.configuration.batchSizes is inconsistent`);
  }
  for (const key of ['rebuildLifecycle', 'mutationLifecycle']) {
    if (configuration[key] !== contract[key]) {
      throw new MatrixError(`${label}.configuration.${key} is inconsistent`);
    }
  }
  const {scales} = receipt;
  if (!Array.isArray(scales) || scales.length !== contract.canonicalScales.length) {
    throw new MatrixError(`${label}.scales must cover every canonical scale`);
  }
  const validatedScales = contract.canonicalScales.map((corpusSize, index) => validateReceiptScale(
    scales[index],
    corpusSize,
    contract,
    `${label}.scales[${index}]`,
  ));
  const expectedOutcome = validatedScales.every(scale => scale.state === 'review-required')
    ? 'review-required'
    : 'blocked';
  if (receipt.outcome !== expectedOutcome) {
    throw new MatrixError(`${label}.outcome is inconsistent with its scales`);
  }
  return receipt;
}

export function buildReceipt(
  rawObservations,
  contract,
  profiles,
  profileId,
  sourceCommit,
  toolchain,
  generatedAt = null,
) {
  if (!Array.isArray(rawObservations) || rawObservations.length === 0) {
    throw new MatrixError('observation stream is empty');
  }
  if (typeof sourceCommit !== 'string' || !foundation.COMMIT.test(sourceCommit)) {
    throw new MatrixError('source commit is invalid');
  }
  if (typeof toolchain !== 'string' || !foundation.TOOLCHAIN.test(toolchain)) {
    throw new MatrixError('toolchain is invalid');
  }
  const timestamp = generatedAt ?? nowUtcSeconds();
  foundation.utcTimestamp(timestamp, 'generatedAt');
  const validated = rawObservations.map((observation, index) => validateObservation(
    observation,
    contract,
    profiles,
    profileId,
    `observations[${index}]`,
  ));
  const canonical = validated.map(item => canonicalJson(item, 0));
  if (new Set(canonical).size !== canonical.length) {
    throw new MatrixError('observation stream repeats an identical observation');
  }
  const host = validated[0].host;
  const hostCanonical = canonicalJson(host, 0);
  if (validated.slice(1).some(item => canonicalJson(item.host, 0) !== hostCanonical)) {
    throw new MatrixError('observation stream mixes different hosts');
  }
  const scales = contract.canonicalScales.map(corpusSize => aggregateScale(
    corpusSize,
    validated.filter(item => item.configuration.corpusSize === corpusSize),
    contract,
  ));
  const outcome = scales.every(scale => scale.state === 'review-required') ? 'review-required' : 'blocked';
  const receipt = {
    schemaVersion: contract.hostReceiptSchemaVersion,
    kind: 'exact-path-mutation-host-receipt',
    generatedAt: timestamp,
    sourceCommit,
    toolchain,
    fixtureVersion: contract.fixtureVersion,
    measurementPolicyVersion: contract.measurementPolicyVersion,
    reviewPolicyVersion: contract.reviewPolicyVersion,
    buildConfiguration: contract.buildConfiguration,
    hostProfile: profileId,
    host,
    configuration: {
      dimension: contract.dimension,
      runsPerBatch: contract.runsPerBatch,
      resultLimit: contract.resultLimit,
      batchSizes: contract.batchSizes,
      minimumObservations: contract.minimumObservations,
      rebuildLifecycle: contract.rebuildLifecycle,
      mutationLifecycle: contract.mutationLifecycle,
    },
    outcome,
    scales,
  };
  return validateHostReceipt(receipt, contract, profiles);
}

function parseArguments(argv) {
  const options = {
    input: null,
    profile: null,
    commit: null,
    toolchain: null,
    contract: DEFAULT_CONTRACT,
    resourceContract: DEFAULT_RESOURCE_CONTRACT,
  };
  const flagMap = {
    '--input': 'input',
    '--profile': 'profile',
    '--commit': 'commit',
    '--toolchain': 'toolchain',
    '--contract': 'contract',
    '--resource-contract': 'resourceContract',
  };
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!Object.prototype.hasOwnProperty.call(flagMap, token)) {
      throw new MatrixError(`unrecognized argument: ${token}`);
    }
    if (index + 1 >= argv.length) {
      throw new MatrixError(`option ${token} requires a value`);
    }
    options[flagMap[token]] = argv[index + 1];
    index += 1;
  }
  for (const field of ['input', 'profile', 'commit', 'toolchain']) {
    if (options[field] === null) {
      throw new MatrixError(`missing required option: --${field}`);
    }
  }
  return options;
}

export function mainFromArgs(argv = process.argv.slice(2), {stdout = process.stdout} = {}) {
  const options = parseArguments(argv);
  const contract = loadContract(options.contract);
  const profiles = foundation.loadProfiles(options.resourceContract);
  const observations = foundation.readObservations(options.input);
  const receipt = buildReceipt(
    observations,
    contract,
    profiles,
    options.profile,
    options.commit,
    options.toolchain,
  );
  stdout.write(`${canonicalJson(receipt, 0)}\n`);
  return receipt.outcome === 'review-required' ? 0 : 1;
}

export function main(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr} = {}) {
  try {
    return mainFromArgs(argv, {stdout});
  } catch (error) {
    if (error instanceof MatrixError) {
      stderr.write(`exact-path mutation matrix error: ${error.message}\n`);
      return 2;
    }
    throw error;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exitCode = main();
}
