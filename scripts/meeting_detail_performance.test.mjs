import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  EvidenceError,
  PROFILES,
  XMLTable,
  buildDocument,
} from './meeting_detail_performance.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const SCRIPT = join(ROOT, 'scripts', 'meeting_detail_performance.mjs');

function makeTraceRoot() {
  const dir = mkdtempSync(join(tmpdir(), 'detail-perf-'));
  writeFileSync(join(dir, 'xcode-version.txt'), 'Xcode 26.6\nBuild version 17F113\n', 'utf8');
  writeFileSync(join(dir, 'xctrace-version.txt'), 'xctrace version 16.0 (17F113)\n', 'utf8');
  writeFileSync(
    join(dir, 'sw-vers.txt'),
    'ProductName:\t\tmacOS\nProductVersion:\t\t26.5.2\nBuildVersion:\t\t25F84\n',
    'utf8',
  );
  const writeTable = (slug, name, rows) => {
    writeFileSync(
      join(dir, `${slug}-${name}.xml`),
      `<trace-query-result>${rows}</trace-query-result>`,
      'utf8',
    );
  };
  const writeSignposts = (slug, interaction, sampleCount = 5) => {
    const rows = [
      '<row><start-time>1000</start-time><duration>91000000</duration>' +
        '<string>Meeting Detail First Content</string></row>',
    ];
    for (let index = 0; index < sampleCount; index += 1) {
      const name =
        index === 0
          ? `<string id='interaction-name'>${interaction}</string>`
          : "<string ref='interaction-name'/>";
      rows.push(
        `<row><start-time>${2000 + index}</start-time>` +
          `<duration>${(index + 1) * 1000000}</duration>${name}</row>`,
      );
    }
    writeTable(slug, 'os-signpost-interval', rows.join(''));
  };

  for (const [slug, , interaction] of PROFILES) {
    writeSignposts(slug, interaction);
    writeTable(slug, 'swiftui-updates', '<row><name>body</name></row>');
    writeTable(
      slug,
      'hitches',
      '<row><duration>12000000</duration><process>Portavoz Dev</process></row>' +
        '<row><duration>999000000</duration><process>WindowServer</process></row>',
    );
    writeTable(
      slug,
      'potential-hangs',
      '<row><duration>260000000</duration><process>Portavoz Dev</process></row>',
    );
    writeFileSync(
      join(dir, `${slug}-time-profile.xml`),
      'MeetingDetailView.body.getter TranscriptSegmentsView',
      'utf8',
    );
    writeFileSync(join(dir, `${slug}-swiftui.log`), '', 'utf8');
  }
  return {dir, writeTable, writeSignposts};
}

test('builds two-profile baseline without counting system events', () => {
  const {dir} = makeTraceRoot();
  try {
    const document = buildDocument(dir, 10);
    assert.equal(document.schemaVersion, 2);
    assert.deepEqual(
      document.profiles.map(p => p.fixture.segmentCount),
      [5_000, 20_000],
    );
    for (const profile of document.profiles) {
      assert.equal(profile.interaction.sampleCount, 5);
      assert.equal(profile.interaction.p50Milliseconds, 3);
      assert.equal(profile.interaction.p95Milliseconds, 5);
      assert.equal(profile.animationHitches.count, 1);
      assert.equal(profile.responsiveness.potentialHangCount, 1);
      assert.equal(profile.fixture.summaryMutation.excludedFromInteractionTrace, true);
    }
    assert.deepEqual(document.limitations, []);
    assert.equal(document.reproduction.applicationKind, 'installed-dev-bundle');
    assert.equal(document.reproduction.userLibraryAccess, 'none');
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('scratch bundle capture is disclosed without a local path and invalid kinds fail', () => {
  const {dir} = makeTraceRoot();
  try {
    const document = buildDocument(dir, 10, 'development-bundle-override');
    assert.equal(document.reproduction.applicationKind, 'development-bundle-override');
    assert.equal('application' in document.reproduction, false);
    assert.throws(
      () => buildDocument(dir, 10, 'release'),
      e => e instanceof EvidenceError && /unsupported application kind/.test(e.message),
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('empty SwiftUI export is explicitly unavailable not zero', () => {
  const {dir, writeTable} = makeTraceRoot();
  try {
    const slug = PROFILES[1][0];
    writeTable(slug, 'swiftui-updates', '');
    writeFileSync(join(dir, `${slug}-swiftui.log`), 'Trace file had no SwiftUI data', 'utf8');
    const document = buildDocument(dir, 10);
    const profile = document.profiles[1];
    assert.equal(profile.bodyInvalidations.status, 'unavailable-toolchain');
    assert.equal(profile.bodyInvalidations.updateRowCount, 0);
    assert.equal(profile.bodyInvalidations.xctraceWarningPresent, true);
    assert.match(document.limitations[0], /does not represent body invalidations as zero/);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('profiler and SwiftUI log must be valid UTF-8', () => {
  const {dir} = makeTraceRoot();
  try {
    const slug = PROFILES[0][0];
    for (const name of [`${slug}-time-profile.xml`, `${slug}-swiftui.log`]) {
      const path = join(dir, name);
      const original = readFileSync(path);
      writeFileSync(path, Buffer.from([0x66, 0xff, 0x66]));
      assert.throws(
        () => buildDocument(dir, 10),
        e => e instanceof EvidenceError && /cannot read trace (export|log)/.test(e.message),
      );
      writeFileSync(path, original);
    }
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('incomplete or excess interaction samples fail closed', () => {
  const {dir, writeSignposts} = makeTraceRoot();
  try {
    const [slug, , interaction] = PROFILES[0];
    writeSignposts(slug, interaction, 4);
    assert.throws(
      () => buildDocument(dir, 10),
      e => e instanceof EvidenceError && /at least 5/.test(e.message),
    );
    writeSignposts(slug, interaction, 6);
    assert.throws(
      () => buildDocument(dir, 10),
      e => e instanceof EvidenceError && /at most 5/.test(e.message),
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('trace references are resolved and cycles fail', () => {
  const {dir} = makeTraceRoot();
  try {
    const file = join(dir, 'references.xml');
    writeFileSync(
      file,
      "<trace-query-result><row><duration id='d1'>5000000</duration></row>" +
        "<row><duration ref='d1'/></row></trace-query-result>",
      'utf8',
    );
    const table = XMLTable.read(file);
    assert.equal(table.nanoseconds(table.rows[1], 'duration'), 5_000_000);

    writeFileSync(
      file,
      '<trace-query-result><row><duration fmt="ModifiedContent&lt;Text, _PaddingLayout&gt;">7</duration></row></trace-query-result>',
      'utf8',
    );
    const escaped = XMLTable.read(file);
    assert.equal(escaped.nanoseconds(escaped.rows[0], 'duration'), 7);

    writeFileSync(
      file,
      "<trace-query-result><duration id='a' ref='b'/><duration id='b' ref='a'/>" +
        "<row><duration ref='a'/></row></trace-query-result>",
      'utf8',
    );
    const cyclic = XMLTable.read(file);
    assert.throws(
      () => cyclic.nanoseconds(cyclic.rows[0], 'duration'),
      e => e instanceof EvidenceError && /invalid duration reference/.test(e.message),
    );
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI writes canonical JSON', () => {
  const {dir} = makeTraceRoot();
  try {
    const output = join(dir, 'baseline.json');
    const result = spawnSync(
      process.execPath,
      [SCRIPT, '--input', dir, '--output', output, '--trace-duration', '10'],
      {cwd: ROOT, encoding: 'utf8'},
    );
    assert.equal(result.status, 0, result.stderr);
    const raw = readFileSync(output, 'utf8');
    assert.equal(JSON.parse(raw).schemaVersion, 2);
    assert.equal(raw.endsWith('\n'), true);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
