import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdirSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join} from 'node:path';
import {main, verifyNightlyForRelease} from './verify_nightly_for_release.mjs';

function withGitRepo(fn) {
  const dir = mkdtempSync(join(tmpdir(), 'verify-nightly-release-'));
  try {
    const git = (...args) => execFileSync('git', args, {cwd: dir, encoding: 'utf8'}).trim();
    git('init', '-q', '-b', 'main');
    git('config', 'user.email', 'fixture@example.invalid');
    git('config', 'user.name', 'Fixture');
    const commitFile = (rel, content, msg = rel) => {
      const full = join(dir, rel);
      mkdirSync(dirname(full), {recursive: true});
      writeFileSync(full, content);
      git('add', '-A');
      git('commit', '-q', '-m', msg);
      return git('rev-parse', 'HEAD');
    };
    return fn({dir, git, commitFile});
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function runRecord(headSha, overrides = {}) {
  return {
    databaseId: 1001,
    headSha,
    status: 'completed',
    conclusion: 'success',
    event: 'schedule',
    url: 'https://github.com/owner/repo/actions/runs/1001',
    createdAt: '2026-12-18T03:23:00Z',
    ...overrides,
  };
}

test('accepts exact match and direct-ancestor metadata-only release commit', () => withGitRepo(({dir, commitFile}) => {
  const baseSha = commitFile('Sources/App.swift', 'let a = 1\n');
  const exact = verifyNightlyForRelease({
    root: dir,
    commit: baseSha,
    fetchRuns: () => [runRecord(baseSha)],
  });
  assert.equal(exact.ok, true);
  assert.equal(exact.mode, 'exact');

  commitFile('CHANGELOG.md', '## 2.6.0\n');
  commitFile('README.md', '**Current release: 2.6.0.**\n');
  const releaseSha = commitFile('site/index.html', '<span>Portavoz 2.6.0</span>\n');
  const ancestor = verifyNightlyForRelease({
    root: dir,
    commit: releaseSha,
    fetchRuns: () => [runRecord(baseSha)],
  });
  assert.equal(ancestor.ok, true);
  assert.equal(ancestor.mode, 'ancestor-metadata-only');
  assert.deepEqual(ancestor.changedFiles.sort(), ['CHANGELOG.md', 'README.md', 'site/index.html']);
}));

test('rejects non-metadata changes, red latest nightly, non-ancestor, and non-eligible events', () => withGitRepo(({dir, commitFile}) => {
  const baseSha = commitFile('Sources/App.swift', 'let a = 1\n');
  const codeSha = commitFile('Sources/App.swift', 'let a = 2\n');

  const changedCode = verifyNightlyForRelease({
    root: dir,
    commit: codeSha,
    fetchRuns: () => [runRecord(baseSha)],
  });
  assert.equal(changedCode.ok, false);
  assert.equal(changedCode.mode, 'non-metadata-changes');
  assert.deepEqual(changedCode.nonMetadata, ['Sources/App.swift']);

  // Red latest nightly blocks even if an older green run exists.
  const redLatest = verifyNightlyForRelease({
    root: dir,
    commit: baseSha,
    fetchRuns: () => [
      runRecord(baseSha, {databaseId: 2002, conclusion: 'failure'}),
      runRecord(baseSha, {databaseId: 1001, conclusion: 'success'}),
    ],
  });
  assert.equal(redLatest.ok, false);
  assert.equal(redLatest.mode, 'red-latest');

  // Non-eligible events (e.g. pull_request) are ignored -> missing.
  const wrongEvent = verifyNightlyForRelease({
    root: dir,
    commit: baseSha,
    fetchRuns: () => [runRecord(baseSha, {event: 'pull_request'})],
  });
  assert.equal(wrongEvent.ok, false);
  assert.equal(wrongEvent.mode, 'missing');

  // A nightly on a newer commit is not an ancestor of an older release target.
  const notAncestor = verifyNightlyForRelease({
    root: dir,
    commit: baseSha,
    fetchRuns: () => [runRecord(codeSha)],
  });
  assert.equal(notAncestor.ok, false);
  assert.equal(notAncestor.mode, 'not-ancestor');
}));

test('a rename into site/ reports both sides, an unknown nightly fails, and only completed runs count', () => withGitRepo(({dir, git, commitFile}) => {
  commitFile('Sources/App.swift', 'let a = 1\n');
  const baseSha = commitFile('site/index.html', '<p>Hi</p>\n');
  git('mv', 'Sources/App.swift', 'site/App.swift');
  git('commit', '-q', '-m', 'move');
  const movedSha = git('rev-parse', 'HEAD');

  const renamed = verifyNightlyForRelease({root: dir, commit: movedSha, fetchRuns: () => [runRecord(baseSha)]});
  assert.equal(renamed.ok, false);
  assert.equal(renamed.mode, 'non-metadata-changes');
  assert.deepEqual(renamed.nonMetadata, ['Sources/App.swift']);

  const unknown = verifyNightlyForRelease({root: dir, commit: baseSha, fetchRuns: () => [runRecord('f'.repeat(40))]});
  assert.equal(unknown.ok, false);
  assert.equal(unknown.mode, 'not-ancestor');

  const pending = verifyNightlyForRelease({
    root: dir,
    commit: baseSha,
    fetchRuns: () => [runRecord(baseSha, {databaseId: 2002, status: 'in_progress', conclusion: ''}), runRecord(baseSha)],
  });
  assert.equal(pending.ok, true);
  assert.equal(pending.runId, 1001);
}));

test('CLI outputs actionable failure message and JSON mode', () => withGitRepo(({dir, commitFile}) => {
  const baseSha = commitFile('Sources/App.swift', 'let a = 1\n');
  const scriptSha = commitFile('scripts/make-release.sh', '#!/bin/sh\n');

  let out = '';
  let err = '';
  const failCode = main(['--commit', scriptSha, '--branch', 'main'], {
    root: dir,
    fetchRuns: () => [runRecord(baseSha)],
    stdout: {write(c) { out += c; }},
    stderr: {write(c) { err += c; }},
  });
  assert.equal(failCode, 1);
  assert.match(err, /scripts\/make-release\.sh/);
  assert.match(err, /gh workflow run ui-nightly\.yml --ref main/);

  out = '';
  err = '';
  const okCode = main(['--commit', baseSha, '--format', 'json'], {
    root: dir,
    fetchRuns: () => [runRecord(baseSha)],
    stdout: {write(c) { out += c; }},
    stderr: {write(c) { err += c; }},
  });
  assert.equal(okCode, 0);
  assert.equal(JSON.parse(out).mode, 'exact');
}));
