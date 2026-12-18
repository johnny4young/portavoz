import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  ContractError,
  DEFAULT_CONTRACT,
  INTERACTION_SOURCE_PATHS,
  PERFORMANCE_EVIDENCE_PATHS,
  PERFORMANCE_MEASUREMENT_LIMITATIONS,
  REPOSITORY,
  UI_TEST_RELATIVE,
  readJson,
  uiTestCatalog,
  validateContract,
  writeSnapshot,
} from './meeting_detail_contract.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'meeting_detail_contract.mjs');

function makeSandbox() {
  const dir = mkdtempSync(join(tmpdir(), 'meeting-detail-contract-'));
  const paths = [...INTERACTION_SOURCE_PATHS, UI_TEST_RELATIVE, ...PERFORMANCE_EVIDENCE_PATHS];
  for (const relativePath of paths) {
    const destination = join(dir, relativePath);
    mkdirSync(dirname(destination), {recursive: true});
    copyFileSync(join(REPOSITORY, relativePath), destination);
  }
  return {dir, document: readJson(DEFAULT_CONTRACT)};
}

test('tracked contract is current and complete', () => {
  const document = readJson(DEFAULT_CONTRACT);
  const validated = validateContract(document, REPOSITORY);
  assert.deepEqual(validated.requiredLocales, ['en', 'es']);
  assert.deepEqual(validated.interactionSources, [...INTERACTION_SOURCE_PATHS]);
  assert.equal(validated.featureOwnership.length, 20);
  assert.equal(
    validated.featureOwnership.reduce((sum, owner) => sum + owner.tests.length, 0),
    41,
  );
  assert.deepEqual(validated.performanceMeasurementLimitations, [
    ...PERFORMANCE_MEASUREMENT_LIMITATIONS,
  ]);
});

test('source interaction change requires a reviewed snapshot', () => {
  const {dir, document} = makeSandbox();
  try {
    const file = join(dir, 'Sources/portavoz-app/MeetingPlayerBar.swift');
    writeFileSync(
      file,
      `${readFileSync(file, 'utf8')}\nprivate let unexpected = Button("Unreviewed") {}\n`,
      'utf8',
    );
    assert.throws(
      () => validateContract(document, dir),
      e => e instanceof ContractError && /interaction signals differ/.test(e.message),
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('boundary source, locale, and measurement limit sets are closed', () => {
  const {dir, document} = makeSandbox();
  try {
    for (const [field, value, pattern] of [
      ['interactionSources', document.interactionSources.slice(0, -1), /reviewed boundary/],
      ['requiredLocales', ['en'], /cover en and es/],
      [
        'performanceMeasurementLimitations',
        document.performanceMeasurementLimitations.slice(0, -1),
        /changed or hidden/,
      ],
    ]) {
      const changed = structuredClone(document);
      changed[field] = value;
      assert.throws(
        () => validateContract(changed, dir),
        e => e instanceof ContractError && pattern.test(e.message),
      );
    }
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('every UI journey has exactly one owner', () => {
  const {dir, document} = makeSandbox();
  try {
    const testsFile = join(dir, UI_TEST_RELATIVE);
    writeFileSync(
      testsFile,
      `${readFileSync(testsFile, 'utf8')}\nextension MeetingDetailUITests {\n    func testNewJourney() {}\n}\n`,
      'utf8',
    );
    assert.throws(
      () => validateContract(document, dir),
      e => e instanceof ContractError && /missing=.*testNewJourney/.test(e.message),
    );

    const duplicated = structuredClone(document);
    duplicated.featureOwnership[0].tests.push('testMostRecentRecipeRemainsVisibleAfterReload');
    duplicated.featureOwnership[0].tests.sort();
    assert.throws(
      () => validateContract(duplicated, REPOSITORY),
      e => e instanceof ContractError && /multiple owners/.test(e.message),
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('screenshot ownership is derived from each test body and rejects dynamic names', () => {
  const {dir, document} = makeSandbox();
  try {
    const catalog = uiTestCatalog(REPOSITORY);
    assert.deepEqual(catalog.testMeetingReviewSurfacesRemainCompleteAndActionable, [
      'meeting-detail-generated-document',
      'meeting-detail-my-notes',
      'meeting-detail-privacy-receipt',
      'meeting-detail-transcript-navigation',
    ]);

    const changed = structuredClone(document);
    changed.featureOwnership.find(item => item.feature === 'detail-scale').screenshots = [];
    assert.throws(
      () => validateContract(changed, dir),
      e => e instanceof ContractError && /screenshot ownership differs/.test(e.message),
    );

    const testsFile = join(dir, UI_TEST_RELATIVE);
    const source = readFileSync(testsFile, 'utf8');
    writeFileSync(
      testsFile,
      source.replace('named: "meeting-detail-my-notes"', 'named: dynamicEvidenceName'),
      'utf8',
    );
    assert.throws(
      () => uiTestCatalog(dir),
      e => e instanceof ContractError && /non-literal screenshot attachment/.test(e.message),
    );

    writeFileSync(
      testsFile,
      source.replace(
        'names: [\n' +
          '                "meeting-detail-privacy-receipt",\n' +
          '                "meeting-detail-transcript-navigation",\n' +
          '            ]',
        'names: dynamicEvidenceNames',
      ),
      'utf8',
    );
    assert.throws(
      () => uiTestCatalog(dir),
      e =>
        e instanceof ContractError &&
        /non-literal multi-name screenshot attachment/.test(e.message),
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('feature source anchors, performance evidence digests, and strict JSON keys fail closed', () => {
  const {dir, document} = makeSandbox();
  try {
    const missingAnchor = structuredClone(document);
    missingAnchor.featureOwnership[0].sourceAnchors[0].anchor = 'missing-anchor';
    assert.throws(
      () => validateContract(missingAnchor, dir),
      e => e instanceof ContractError && /source anchor is missing/.test(e.message),
    );

    const outsideAnchor = structuredClone(document);
    outsideAnchor.featureOwnership[0].sourceAnchors[0].path = 'README.md';
    assert.throws(
      () => validateContract(outsideAnchor, dir),
      e => e instanceof ContractError && /outside the reviewed boundary/.test(e.message),
    );

    writeFileSync(join(dir, PERFORMANCE_EVIDENCE_PATHS[0]), '{}\n', 'utf8');
    assert.throws(
      () => validateContract(document, dir),
      e => e instanceof ContractError && /evidence digest changed/.test(e.message),
    );

    const shortEvidence = structuredClone(document);
    shortEvidence.performanceEvidence = shortEvidence.performanceEvidence.slice(0, -1);
    assert.throws(
      () => validateContract(shortEvidence, REPOSITORY),
      e => e instanceof ContractError && /paths do not match/.test(e.message),
    );

    const unknownKey = structuredClone(document);
    unknownKey.unreviewed = true;
    assert.throws(
      () => validateContract(unknownKey, REPOSITORY),
      e => e instanceof ContractError && /unknown=.*unreviewed/.test(e.message),
    );

    const protoKey = join(dir, 'proto.json');
    writeFileSync(protoKey, `{"__proto__":{},${JSON.stringify(document).slice(1)}`, 'utf8');
    assert.throws(
      () => validateContract(readJson(protoKey), REPOSITORY),
      e => e instanceof ContractError && /unknown=.*__proto__/.test(e.message),
    );

    const duplicate = join(dir, 'duplicate.json');
    writeFileSync(duplicate, '{"schemaVersion":1,"schemaVersion":1}\n', 'utf8');
    assert.throws(
      () => readJson(duplicate),
      e => e instanceof ContractError && /duplicate JSON key/.test(e.message),
    );

    writeFileSync(duplicate, '{"schemaVersion":2.0}\n', 'utf8');
    assert.throws(() => readJson(duplicate), ContractError);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('snapshot is canonical, round-trips, and verify CLI reports reviewed counts', () => {
  const {dir, document} = makeSandbox();
  try {
    const candidate = join(dir, 'candidate.json');
    writeSnapshot(candidate, REPOSITORY);
    assert.deepEqual(validateContract(readJson(candidate), REPOSITORY), document);
    assert.equal(readFileSync(candidate, 'utf8').endsWith('\n'), true);

    const result = spawnSync(process.execPath, [SCRIPT, 'verify'], {
      cwd: ROOT,
      encoding: 'utf8',
    });
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /\d+ signals, 20 owners, 41 UI tests/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
