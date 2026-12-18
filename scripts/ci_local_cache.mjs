#!/usr/bin/env node
// Atomic, size-bounded local host cache for self-hosted Tart runners (VirtioFS).
// Falls back cleanly to a cache miss when the host share is not mounted so
// GitHub-hosted runners and unconfigured hosts behave identically.

import {execFileSync} from 'node:child_process';
import {randomBytes} from 'node:crypto';
import {
  appendFileSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
export const DEFAULT_CACHE_ROOT = '/Volumes/My Shared Files/ci-cache';
export const REPO_NAMESPACE = 'portavoz';
export const DEFAULT_KEEP = 2;
export const STALE_TMP_MS = 2 * 60 * 60 * 1000;
const SAFE_TOKEN = /^[A-Za-z0-9._-]+$/;
const ARCHIVE_SUFFIX = '.tar.zst';

function isSafeToken(value) {
  return typeof value === 'string' && value.length > 0 && value !== '.' && value !== '..' && SAFE_TOKEN.test(value);
}

function assertSafeToken(name, value) {
  if (!isSafeToken(value)) {
    throw new UsageError(`Invalid ${name}: ${value ?? ''}`);
  }
}

class UsageError extends Error {
  constructor(message) {
    super(message);
    this.exitCode = 64;
  }
}

function writeGithubOutput(outputPath, entries) {
  if (!outputPath) return;
  const lines = Object.entries(entries).map(([k, v]) => `${k}=${v}\n`).join('');
  appendFileSync(outputPath, lines, 'utf8');
}

function resolveCacheRoot(explicitRoot, env = process.env) {
  return explicitRoot || env.PORTAVOZ_LOCAL_CACHE_ROOT || DEFAULT_CACHE_ROOT;
}

function namespaceDir(cacheRoot, namespace) {
  return join(cacheRoot, REPO_NAMESPACE, namespace);
}

function isTempEntry(name) {
  return name.startsWith('.') && name.includes('.tmp.');
}

function listEntries(dir, {suffix = ''} = {}) {
  if (!existsSync(dir)) return [];
  const items = [];
  for (const name of readdirSync(dir)) {
    if (isTempEntry(name)) continue;
    if (suffix && !name.endsWith(suffix)) continue;
    const full = join(dir, name);
    try {
      const st = statSync(full);
      if (!st.isFile()) continue;
      items.push({
        name,
        key: suffix ? name.slice(0, -suffix.length) : name,
        full,
        mtimeMs: st.mtimeMs,
      });
    } catch {
      // Entry may have been pruned concurrently by a sibling Tart slot.
    }
  }
  items.sort((a, b) => (b.mtimeMs !== a.mtimeMs ? b.mtimeMs - a.mtimeMs : (a.name < b.name ? 1 : a.name > b.name ? -1 : 0)));
  return items;
}

export function pruneNamespace(dir, {keep = DEFAULT_KEEP, protectName = '', suffix = '', nowMs = Date.now()} = {}) {
  if (!existsSync(dir)) return;
  for (const name of readdirSync(dir)) {
    if (!isTempEntry(name)) continue;
    const full = join(dir, name);
    try {
      const st = statSync(full);
      if (nowMs - st.mtimeMs > STALE_TMP_MS) {
        rmSync(full, {force: true});
      }
    } catch {
      // Ignore concurrent cleanup.
    }
  }
  const entries = listEntries(dir, {suffix});
  let kept = 0;
  for (const entry of entries) {
    if (entry.name === protectName) {
      kept += 1;
      continue;
    }
    if (kept < keep) {
      kept += 1;
      continue;
    }
    try {
      rmSync(entry.full, {force: true});
    } catch {
      // Ignore concurrent cleanup.
    }
  }
}

function findMatch(dir, key, restoreKeys, {suffix = ''} = {}) {
  const entries = listEntries(dir, {suffix});
  const exact = entries.find(entry => entry.key === key);
  if (exact) {
    return {hit: true, entry: exact};
  }
  for (const prefix of restoreKeys) {
    const matched = entries.find(entry => entry.key.startsWith(prefix));
    if (matched) {
      return {hit: false, entry: matched};
    }
  }
  return {hit: false, entry: null};
}

export function mlxMetallibKey(repoRoot = ROOT, {exec = execFileSync} = {}) {
  const resolved = JSON.parse(readFileSync(join(repoRoot, 'Package.resolved'), 'utf8'));
  const pin = resolved.pins?.find(item => item.identity === 'mlx-swift');
  const revision = pin?.state?.revision;
  if (typeof revision !== 'string' || !/^[0-9a-f]{40}$/.test(revision)) {
    throw new Error('Cannot read mlx-swift revision from Package.resolved');
  }
  const xcodeRaw = String(exec('xcodebuild', ['-version'], {encoding: 'utf8', timeout: 30_000, stdio: ['ignore', 'pipe', 'pipe']})).trim();
  const versionMatch = /^Xcode\s+([0-9]+(?:\.[0-9]+)*)/m.exec(xcodeRaw);
  const buildMatch = /^Build version\s+([A-Za-z0-9]+)/m.exec(xcodeRaw);
  if (!versionMatch || !buildMatch) {
    throw new Error(`Unexpected xcodebuild -version output: ${xcodeRaw}`);
  }
  return `mlx-metallib-v1-xcode-${versionMatch[1]}-${buildMatch[1]}-${revision.slice(0, 12)}`;
}

function tempSibling(dir, name) {
  return join(dir, `.${name}.tmp.${process.pid}.${randomBytes(4).toString('hex')}`);
}

export function restoreDir({cacheRoot, namespace, key, restoreKeys = [], target, githubOutput, stdout = process.stdout, stderr = process.stderr}) {
  assertSafeToken('namespace', namespace);
  assertSafeToken('key', key);
  for (const rk of restoreKeys) assertSafeToken('restore-key', rk);
  if (!target) throw new UsageError('Missing required --target');

  if (!existsSync(cacheRoot)) {
    stdout.write(`Local cache unavailable at ${cacheRoot}; skipping restore for ${namespace}.\n`);
    writeGithubOutput(githubOutput, {'cache-hit': 'false', 'cache-matched-key': ''});
    return 0;
  }

  const nsDir = namespaceDir(cacheRoot, namespace);
  const {hit, entry} = findMatch(nsDir, key, restoreKeys, {suffix: ARCHIVE_SUFFIX});
  if (!entry) {
    stdout.write(`Local cache miss for ${namespace}/${key}.\n`);
    writeGithubOutput(githubOutput, {'cache-hit': 'false', 'cache-matched-key': ''});
    return 0;
  }

  try {
    rmSync(target, {recursive: true, force: true});
    mkdirSync(target, {recursive: true});
    execFileSync('bash', ['-eo', 'pipefail', '-c', 'zstd -dc "$1" | tar -xf - -C "$2"', '_', entry.full, target], {
      stdio: ['ignore', 'pipe', 'pipe'],
      timeout: 300_000,
    });
    stdout.write(`Restored local cache ${namespace}/${entry.key} (${hit ? 'exact' : 'prefix'} match).\n`);
    writeGithubOutput(githubOutput, {'cache-hit': hit ? 'true' : 'false', 'cache-matched-key': entry.key});
    return 0;
  } catch (error) {
    rmSync(target, {recursive: true, force: true});
    stderr.write(`::warning::Local cache restore failed for ${namespace}/${entry.key}: ${error?.message ?? error}\n`);
    writeGithubOutput(githubOutput, {'cache-hit': 'false', 'cache-matched-key': ''});
    return 0;
  }
}

export function saveDir({cacheRoot, namespace, key, source, keep = DEFAULT_KEEP, githubOutput, stdout = process.stdout, stderr = process.stderr}) {
  assertSafeToken('namespace', namespace);
  assertSafeToken('key', key);
  if (!source) throw new UsageError('Missing required --source');

  if (!existsSync(cacheRoot)) {
    stdout.write(`Local cache unavailable at ${cacheRoot}; skipping save for ${namespace}.\n`);
    writeGithubOutput(githubOutput, {saved: 'false'});
    return 0;
  }
  if (!existsSync(source) || !statSync(source).isDirectory()) {
    stderr.write(`::warning::Local cache source directory missing: ${source}\n`);
    writeGithubOutput(githubOutput, {saved: 'false'});
    return 0;
  }

  const nsDir = namespaceDir(cacheRoot, namespace);
  const fileName = `${key}${ARCHIVE_SUFFIX}`;
  const finalPath = join(nsDir, fileName);
  let tmpPath = '';
  try {
    mkdirSync(nsDir, {recursive: true});
    if (existsSync(finalPath)) {
      pruneNamespace(nsDir, {keep, protectName: fileName, suffix: ARCHIVE_SUFFIX});
      stdout.write(`Local cache already holds ${namespace}/${key}.\n`);
      writeGithubOutput(githubOutput, {saved: 'true'});
      return 0;
    }
    tmpPath = tempSibling(nsDir, fileName);
    execFileSync('bash', ['-eo', 'pipefail', '-c', 'COPYFILE_DISABLE=1 tar -C "$1" -cf - . | zstd -T0 -1 -q -f -o "$2"', '_', source, tmpPath], {
      stdio: ['ignore', 'pipe', 'pipe'],
      timeout: 300_000,
    });
    renameSync(tmpPath, finalPath);
    tmpPath = '';
    pruneNamespace(nsDir, {keep, protectName: fileName, suffix: ARCHIVE_SUFFIX});
    stdout.write(`Saved local cache ${namespace}/${key}.\n`);
    writeGithubOutput(githubOutput, {saved: 'true'});
    return 0;
  } catch (error) {
    if (tmpPath) rmSync(tmpPath, {force: true});
    stderr.write(`::warning::Local cache save failed for ${namespace}/${key}: ${error?.message ?? error}\n`);
    writeGithubOutput(githubOutput, {saved: 'false'});
    return 0;
  }
}

export function restoreFile({cacheRoot, namespace, key, restoreKeys = [], target, githubOutput, stdout = process.stdout, stderr = process.stderr}) {
  assertSafeToken('namespace', namespace);
  assertSafeToken('key', key);
  for (const rk of restoreKeys) assertSafeToken('restore-key', rk);
  if (!target) throw new UsageError('Missing required --target');

  if (!existsSync(cacheRoot)) {
    stdout.write(`Local cache unavailable at ${cacheRoot}; skipping restore for ${namespace}.\n`);
    writeGithubOutput(githubOutput, {'cache-hit': 'false', 'cache-matched-key': ''});
    return 0;
  }

  const nsDir = namespaceDir(cacheRoot, namespace);
  const {hit, entry} = findMatch(nsDir, key, restoreKeys);
  if (!entry) {
    stdout.write(`Local cache miss for ${namespace}/${key}.\n`);
    writeGithubOutput(githubOutput, {'cache-hit': 'false', 'cache-matched-key': ''});
    return 0;
  }

  try {
    mkdirSync(dirname(target), {recursive: true});
    copyFileSync(entry.full, target);
    stdout.write(`Restored local file ${namespace}/${entry.key} (${hit ? 'exact' : 'prefix'} match).\n`);
    writeGithubOutput(githubOutput, {'cache-hit': hit ? 'true' : 'false', 'cache-matched-key': entry.key});
    return 0;
  } catch (error) {
    rmSync(target, {force: true});
    stderr.write(`::warning::Local file restore failed for ${namespace}/${entry.key}: ${error?.message ?? error}\n`);
    writeGithubOutput(githubOutput, {'cache-hit': 'false', 'cache-matched-key': ''});
    return 0;
  }
}

export function saveFile({cacheRoot, namespace, key, source, keep = DEFAULT_KEEP, githubOutput, stdout = process.stdout, stderr = process.stderr}) {
  assertSafeToken('namespace', namespace);
  assertSafeToken('key', key);
  if (!source) throw new UsageError('Missing required --source');

  if (!existsSync(cacheRoot)) {
    stdout.write(`Local cache unavailable at ${cacheRoot}; skipping save for ${namespace}.\n`);
    writeGithubOutput(githubOutput, {saved: 'false'});
    return 0;
  }
  if (!existsSync(source) || !statSync(source).isFile()) {
    stderr.write(`::warning::Local cache source file missing: ${source}\n`);
    writeGithubOutput(githubOutput, {saved: 'false'});
    return 0;
  }

  const nsDir = namespaceDir(cacheRoot, namespace);
  const finalPath = join(nsDir, key);
  let tmpPath = '';
  try {
    mkdirSync(nsDir, {recursive: true});
    if (existsSync(finalPath)) {
      pruneNamespace(nsDir, {keep, protectName: key});
      stdout.write(`Local cache already holds ${namespace}/${key}.\n`);
      writeGithubOutput(githubOutput, {saved: 'true'});
      return 0;
    }
    tmpPath = tempSibling(nsDir, key);
    copyFileSync(source, tmpPath);
    renameSync(tmpPath, finalPath);
    tmpPath = '';
    pruneNamespace(nsDir, {keep, protectName: key});
    stdout.write(`Saved local file ${namespace}/${key}.\n`);
    writeGithubOutput(githubOutput, {saved: 'true'});
    return 0;
  } catch (error) {
    if (tmpPath) rmSync(tmpPath, {force: true});
    stderr.write(`::warning::Local file save failed for ${namespace}/${key}: ${error?.message ?? error}\n`);
    writeGithubOutput(githubOutput, {saved: 'false'});
    return 0;
  }
}

function parseCli(argv) {
  const [command, ...rest] = argv;
  if (!['restore-dir', 'save-dir', 'restore-file', 'save-file', 'mlx-key'].includes(command)) {
    throw new UsageError('Usage: ci_local_cache.mjs <restore-dir|save-dir|restore-file|save-file|mlx-key> [options]');
  }
  const opts = {command, restoreKeys: [], keep: DEFAULT_KEEP};
  for (let i = 0; i < rest.length; i += 2) {
    const flag = rest[i];
    const value = rest[i + 1];
    if (value === undefined) throw new UsageError(`Missing value for ${flag}`);
    switch (flag) {
      case '--namespace': opts.namespace = value; break;
      case '--key': opts.key = value; break;
      case '--restore-key': opts.restoreKeys.push(value); break;
      case '--target': opts.target = value; break;
      case '--source': opts.source = value; break;
      case '--root': opts.root = value; break;
      case '--repo-root': opts.repoRoot = value; break;
      case '--github-output': opts.githubOutput = value; break;
      case '--keep': {
        const parsed = Number(value);
        if (!Number.isInteger(parsed) || parsed < 1) throw new UsageError(`Invalid --keep: ${value}`);
        opts.keep = parsed;
        break;
      }
      default:
        throw new UsageError(`Unknown option: ${flag}`);
    }
  }
  return opts;
}

export function main(argv = process.argv.slice(2), {env = process.env, stdout = process.stdout, stderr = process.stderr, exec = execFileSync} = {}) {
  try {
    const opts = parseCli(argv);
    if (opts.command === 'mlx-key') {
      const key = mlxMetallibKey(opts.repoRoot || ROOT, {exec});
      if (opts.githubOutput) {
        writeGithubOutput(opts.githubOutput, {key});
      } else {
        stdout.write(`key=${key}\n`);
      }
      return 0;
    }
    const cacheRoot = resolveCacheRoot(opts.root, env);
    const shared = {...opts, cacheRoot, stdout, stderr};
    if (opts.command === 'restore-dir') return restoreDir(shared);
    if (opts.command === 'save-dir') return saveDir(shared);
    if (opts.command === 'restore-file') return restoreFile(shared);
    return saveFile(shared);
  } catch (error) {
    stderr.write(`${error?.message ?? error}\n`);
    return error?.exitCode || 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
