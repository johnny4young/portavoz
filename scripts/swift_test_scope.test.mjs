import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {
  DECLARATION,
  NO_SWIFT_REQUIRED_FILES,
  NO_SWIFT_REQUIRED_PREFIXES,
  ROOT,
  RUNS_THE_SUITE,
  TESTS,
  changedFiles,
  main,
  readingClasses,
  selection,
  swiftRequired,
} from './swift_test_scope.mjs';

const REPOSITORY_PATH = /"(docs|site|scripts|\.github|Tests\/Tooling|README|CHANGELOG|AGENTS|CONTRIBUTING|Makefile|project\.yml)[/."]/;

function walkSwift(dir, out = []) {
  for (const entry of readdirSync(dir, {withFileTypes: true})) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) walkSwift(full, out);
    else if (entry.isFile() && entry.name.endsWith('.swift')) out.push(full);
  }
  return out;
}

test('documentation, site, and tooling diffs select only checkout readers', () => {
  const cases = [
    ['docs/GAPS.md'],
    ['README.md', 'site/index.html'],
    ['Tests/Tooling/test_ci_workflow.py', 'docs/specs/08-quality.md'],
    ['LICENSE'],
    ['.github/workflows/ui-nightly.yml', 'scripts/ui_test_scope.mjs'],
    ['docs/a.md', 'Makefile'],
  ];
  for (const changed of cases) {
    const selected = selection(ROOT, changed);
    assert.ok(selected.startsWith('^Portavoz(Kit|App)Tests\\.('), selected);
    for (const name of ['ArchitectureDependencyTests', 'LocalizationTests']) {
      assert.ok(selected.includes(name), `${name} missing from ${selected}`);
    }
    assert.equal(selected.includes('WaveformTests'), false);
    assert.equal(selected.includes('MeetingDetailLayoutStabilityTests'), false);
  }
});

test('release-prep, Linux-only workflows, and site-only diffs require no Swift build and no Swift test reads those paths', () => {
  for (const changed of [
    ['CHANGELOG.md', 'README.md', 'site/index.html'],
    ['site/feed.xml', 'site/styles.css'],
    ['AGENTS.md'],
    ['LICENSE'],
    ['.github/workflows/pages.yml', '.github/workflows/sequoia-smoke.yml', '.github/workflows/update-cask.yml'],
    ['.github/workflows/centinela.yml', '.github/workflows/centinela-execute.yml', '.github/workflows/ci-time-slo.yml'],
  ]) {
    assert.equal(swiftRequired(changed), false, JSON.stringify(changed));
  }
  for (const changed of [
    [],
    ['docs/GAPS.md'],
    ['CHANGELOG.md', 'docs/ARCHITECTURE.md'],
    ['CHANGELOG.md', 'scripts/release_notes.mjs'],
    ['.github/workflows/source-integration-evidence.yml'],
    ['Sources/portavoz-app/ContentView.swift'],
  ]) {
    assert.equal(swiftRequired(changed), true, JSON.stringify(changed));
  }
  // Any string literal naming a skipped file or a `site` component (bare, relative, or
  // concatenated), and any listing of the checkout root itself, counts as a reader.
  const escape = value => value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const names = [...NO_SWIFT_REQUIRED_FILES].map(f => escape(f.replace(/\.md$/, '')));
  const prefixes = NO_SWIFT_REQUIRED_PREFIXES.map(prefix => escape(prefix.replace(/\/$/, '')));
  const skippedPattern = new RegExp(`"(?:[^"\\n]*/)?(?:(?:${names.join('|')})(?:\\.md)?|${prefixes.join('|')})(?:"|/|\\.)`);
  const rootListing = /(?:enumerator|contentsOfDirectory|subpathsOfDirectory)\((?:at(?:Path)?:\s*)?(?:Self\.)?(?:repoRoot|repositoryRoot)\b/;
  for (const probe of [
    '"../site/index.html"',
    '"site"',
    '"README" + ".md"',
    '"../../CHANGELOG.md"',
    '"LICENSE"',
    '".github/workflows/pages.yml"',
  ]) {
    assert.equal(skippedPattern.test(probe), true, probe);
  }
  assert.equal(rootListing.test('FileManager.default.enumerator(atPath: repoRoot.path)'), true);
  for (const source of walkSwift(join(ROOT, 'Tests'))) {
    const text = readFileSync(source, 'utf8');
    assert.equal(skippedPattern.test(text), false, `${source} references a no-Swift-required path`);
    assert.equal(rootListing.test(text), false, `${source} lists the checkout root`);
  }
});

test('a path that runs the suite always requires Swift, even if allowlisted', () => {
  for (const path of RUNS_THE_SUITE) {
    NO_SWIFT_REQUIRED_FILES.add(path);
    try {
      assert.equal(swiftRequired([path]), true, path);
    } finally {
      NO_SWIFT_REQUIRED_FILES.delete(path);
    }
  }
});

test('app-only diffs select app tests plus checkout readers', () => {
  const cases = [
    ['Sources/portavoz-app/RecordingView.swift'],
    ['Sources/portavoz-app/MenuBarView.swift', 'docs/GAPS.md'],
    ['Tests/PortavozAppTests/ActiveCallNudgeTests.swift'],
  ];
  for (const changed of cases) {
    const selected = selection(ROOT, changed);
    assert.ok(selected.startsWith('^(PortavozAppTests\\.|PortavozKitTests\\.('), selected);
    for (const name of ['ArchitectureDependencyTests', 'LocalizationTests']) {
      assert.ok(selected.includes(name), `${name} missing from ${selected}`);
    }
    assert.equal(selected.includes('WaveformTests'), false);
    assert.equal(selected.includes('RecordingPersistenceTests'), false);
  }
});

test('anything that can change the build or runner selects everything', () => {
  const cases = [
    ['Sources/StorageKit/MeetingStore.swift'],
    ['Tests/PortavozKitTests/StorageTests.swift'],
    ['Package.resolved'],
    ['Resources/Localization/Portavoz/Localizable.xcstrings'],
    ['Fixtures/AskQuality/corpus.json'],
    ['Sources/README.md'],
    [],
    ...[...RUNS_THE_SUITE].sort().map(path => [path]),
  ];
  for (const changed of cases) {
    assert.equal(selection(ROOT, changed), '', JSON.stringify(changed));
  }
});

test('the suite runner files keep their paths on disk', () => {
  for (const path of RUNS_THE_SUITE) {
    assert.ok(statSync(join(ROOT, path)).isFile(), path);
  }
});

test('every Swift test class that names a repository path is selected', () => {
  const selected = new Set(readingClasses(ROOT));
  for (const target of TESTS) {
    for (const source of walkSwift(join(ROOT, target))) {
      const text = readFileSync(source, 'utf8');
      if (REPOSITORY_PATH.test(text)) {
        for (const match of text.matchAll(DECLARATION)) {
          if (match[1].endsWith('Tests')) {
            assert.ok(selected.has(match[1]), `${match[1]} in ${source} not selected`);
          }
        }
      }
    }
  }
});

test('assertion helper file: StaticString = #filePath defaults do not mark checkout readers', () => {
  const dir = mkdtempSync(join(tmpdir(), 'swift-scope-staticstring-'));
  try {
    mkdirSync(join(dir, TESTS[0]), {recursive: true});
    mkdirSync(join(dir, TESTS[1]), {recursive: true});
    writeFileSync(
      join(dir, TESTS[0], 'HelperOnlyTests.swift'),
      'final class HelperOnlyTests {\n  func check(file: StaticString = #filePath, line: UInt = #line) {}\n}\n',
    );
    writeFileSync(
      join(dir, TESTS[0], 'RealReaderTests.swift'),
      'final class RealReaderTests {\n  let root = URL(fileURLWithPath: #filePath)\n  func check(file: StaticString = #filePath) {}\n}\n',
    );
    writeFileSync(
      join(dir, TESTS[0], 'FixtureRootTests.swift'),
      'final class FixtureRootTests {\n  func fixtureRoot(_ source: StaticString = #filePath) -> URL { URL(fileURLWithPath: "\\(source)") }\n}\n',
    );
    assert.deepEqual(readingClasses(dir), ['FixtureRootTests', 'RealReaderTests']);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('a tree without checkout readers fails instead of selecting nothing', () => {
  const dir = mkdtempSync(join(tmpdir(), 'swift-scope-empty-'));
  try {
    mkdirSync(join(dir, TESTS[0]), {recursive: true});
    mkdirSync(join(dir, TESTS[1]), {recursive: true});
    writeFileSync(join(dir, TESTS[0], 'PlainTests.swift'), 'final class PlainTests {}\n');
    assert.throws(() => selection(dir, ['docs/a.md']));
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});

test('CLI fails closed to the complete suite on git error', () => {
  let out = '';
  let err = '';
  const code = main(['--base', '0'.repeat(40), '--head', 'f'.repeat(40)], {
    stdout: {write(chunk) { out += chunk; }},
    stderr: {write(chunk) { err += chunk; }},
  });
  assert.equal(code, 0);
  assert.equal(out, 'required=true\nfilter=\n');
  assert.match(err, /failed closed/);
});

test('renames report both sides', () => {
  const dir = mkdtempSync(join(tmpdir(), 'swift-scope-rename-'));
  try {
    const git = (...args) => execFileSync('git', args, {cwd: dir, encoding: 'utf8'});
    git('init', '-q', '-b', 'main');
    git('config', 'user.email', 'fixture@example.invalid');
    git('config', 'user.name', 'Fixture');
    mkdirSync(join(dir, 'Sources'));
    writeFileSync(join(dir, 'Sources/Note.md'), 'note\n'.repeat(20));
    git('add', '-A');
    git('commit', '-q', '-m', 'base');
    const base = git('rev-parse', 'HEAD').trim();
    mkdirSync(join(dir, 'docs'));
    git('mv', 'Sources/Note.md', 'docs/Note.md');
    git('commit', '-q', '-m', 'move');
    assert.deepEqual(changedFiles(dir, base, 'HEAD').sort(), ['Sources/Note.md', 'docs/Note.md']);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
