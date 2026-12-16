#!/usr/bin/env node
// Shared fail-closed publication primitives for private research baselines.

import {spawnSync} from 'node:child_process';
import {createHash, randomBytes} from 'node:crypto';
import {
  chmodSync,
  closeSync,
  constants,
  existsSync,
  fchmodSync,
  fsyncSync,
  linkSync,
  mkdirSync,
  openSync,
  readSync,
  realpathSync,
  statSync,
  unlinkSync,
  writeSync,
} from 'node:fs';
import {homedir} from 'node:os';
import {basename, dirname, join, relative, resolve} from 'node:path';
import {canonicalJson} from './strict_json.mjs';

const COMMIT = /^[0-9a-f]{40}$/;
const SHA256 = /^[0-9a-f]{64}$/;

export class BaselineError extends Error {
  constructor(message) {
    super(message);
    this.name = 'BaselineError';
  }
}

export class BaselineNotAdmissible extends BaselineError {
  constructor(message) {
    super(message);
    this.name = 'BaselineNotAdmissible';
  }
}

export function expandHome(inputPath) {
  const value = String(inputPath);
  if (value === '~') {
    return homedir();
  }
  if (value.startsWith('~/')) {
    return join(homedir(), value.slice(2));
  }
  return value;
}

export function resolvePathNonStrict(inputPath) {
  const absolute = resolve(expandHome(inputPath));
  const trailing = [];
  let cursor = absolute;
  while (true) {
    try {
      const real = realpathSync(cursor);
      return trailing.length === 0 ? real : join(real, ...trailing.reverse());
    } catch {
      const parent = dirname(cursor);
      if (parent === cursor) {
        return absolute;
      }
      trailing.push(basename(cursor));
      cursor = parent;
    }
  }
}

export function runCommand(command, root) {
  const result = spawnSync(command[0], command.slice(1), {
    cwd: root,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  return {
    returncode: result.error ? 1 : (result.status ?? 1),
    stdout: result.stdout ?? '',
    stderr: result.stderr ?? '',
  };
}

export function readBoundedBytes(filePath, label, maximumBytes) {
  const expanded = expandHome(filePath);
  let fd = null;
  try {
    const info = statSync(expanded);
    if (!info.isFile()) {
      throw new BaselineError(`${label} was not found`);
    }
    fd = openSync(expanded, 'r');
    const chunks = [];
    let total = 0;
    const buffer = Buffer.allocUnsafe(Math.min(65_536, maximumBytes + 1));
    while (total <= maximumBytes) {
      const want = Math.min(buffer.length, maximumBytes + 1 - total);
      const bytesRead = readSync(fd, buffer, 0, want, null);
      if (bytesRead === 0) {
        break;
      }
      chunks.push(Buffer.from(buffer.subarray(0, bytesRead)));
      total += bytesRead;
    }
    if (total > maximumBytes) {
      throw new BaselineError(`${label} exceeds its size limit`);
    }
    return Buffer.concat(chunks, total);
  } catch (error) {
    if (error instanceof BaselineError) {
      throw error;
    }
    if (error && (error.code === 'ENOENT' || error.code === 'ENOTDIR')) {
      throw new BaselineError(`${label} was not found`);
    }
    throw new BaselineError(`cannot read ${label}`);
  } finally {
    if (fd !== null) {
      closeSync(fd);
    }
  }
}

export function sha256Bytes(value) {
  return createHash('sha256').update(value).digest('hex');
}

export function validateSha256(value, label) {
  if (typeof value !== 'string' || !SHA256.test(value)) {
    throw new BaselineError(`${label} must be one lowercase SHA-256 digest`);
  }
  return value;
}

export function validateCommit(value, label) {
  if (typeof value !== 'string' || !COMMIT.test(value)) {
    throw new BaselineError(`${label} must be one full lowercase commit SHA`);
  }
  return value;
}

export function requireSourceCheckout(root, expectedCommit, runner = runCommand) {
  const commit = validateCommit(expectedCommit, 'accepted source commit');
  const status = runner(['git', 'status', '--porcelain', '--untracked-files=all'], root);
  if (status.returncode !== 0) {
    throw new BaselineError('source worktree could not be inspected');
  }
  if (status.stdout.trim()) {
    throw new BaselineError('source worktree must be clean for baseline retention');
  }
  const head = runner(['git', 'rev-parse', 'HEAD'], root);
  if (head.returncode !== 0) {
    throw new BaselineError('source commit could not be inspected');
  }
  const actual = head.stdout.trim();
  if (!COMMIT.test(actual) || actual !== commit) {
    throw new BaselineError('source checkout does not match the accepted commit');
  }
}

export function isWithin(targetPath, directory) {
  const rel = relative(directory, targetPath);
  return rel === '' || (!rel.startsWith('..') && !rel.startsWith('/'));
}

export function validateOutputDestination(outputPath, inputs, root, runner = runCommand) {
  const output = resolvePathNonStrict(outputPath);
  const resolvedInputs = new Set(inputs.map(item => resolvePathNonStrict(item)));
  if (resolvedInputs.has(output)) {
    throw new BaselineError('baseline output must not replace its evidence inputs');
  }
  if (existsSync(output)) {
    throw new BaselineError('baseline output already exists');
  }
  const resolvedRoot = resolvePathNonStrict(root);
  if (isWithin(output, resolvedRoot)) {
    const ignored = runner(['git', 'check-ignore', '--quiet', output], resolvedRoot);
    if (ignored.returncode !== 0) {
      throw new BaselineError('repository-local baseline output must be ignored');
    }
  }
  return output;
}

function fsyncDirectory(dirPath) {
  let fd = null;
  try {
    fd = openSync(dirPath, constants.O_RDONLY);
    fsyncSync(fd);
  } finally {
    if (fd !== null) {
      closeSync(fd);
    }
  }
}

export function writeOwnerOnly(filePath, document, maximumBytes) {
  const missingDirectories = [];
  let cursor = dirname(filePath);
  while (!existsSync(cursor)) {
    missingDirectories.push(cursor);
    const parent = dirname(cursor);
    if (parent === cursor) {
      break;
    }
    cursor = parent;
  }
  try {
    if (!statSync(cursor).isDirectory()) {
      throw new BaselineError('baseline directory parent is not a directory');
    }
    for (const dir of missingDirectories.reverse()) {
      mkdirSync(dir, {mode: 0o700});
      chmodSync(dir, 0o700);
    }
    if (!statSync(dirname(filePath)).isDirectory()) {
      throw new BaselineError('baseline directory parent is not a directory');
    }
  } catch (error) {
    if (error instanceof BaselineError) {
      throw error;
    }
    throw new BaselineError('baseline directory could not be prepared');
  }

  const data = Buffer.from(`${canonicalJson(document, 2)}\n`, 'utf8');
  if (data.length > maximumBytes) {
    throw new BaselineError('baseline exceeds its publication size limit');
  }

  let fd = null;
  let temporary = null;
  try {
    const token = randomBytes(6).toString('hex');
    temporary = join(dirname(filePath), `.${basename(filePath)}.${process.pid}.${token}.tmp`);
    fd = openSync(temporary, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    fchmodSync(fd, 0o600);
    let offset = 0;
    while (offset < data.length) {
      offset += writeSync(fd, data, offset, data.length - offset);
    }
    fsyncSync(fd);
    closeSync(fd);
    fd = null;
    linkSync(temporary, filePath);
    fsyncDirectory(dirname(filePath));
  } catch (error) {
    if (error && error.code === 'EEXIST') {
      throw new BaselineError('baseline output already exists');
    }
    throw new BaselineError('baseline could not be published');
  } finally {
    if (fd !== null) {
      try {
        closeSync(fd);
      } catch {
        // Ignore close error during cleanup.
      }
    }
    if (temporary !== null) {
      try {
        unlinkSync(temporary);
      } catch {
        // Ignore missing temp file.
      }
    }
  }
}

export function withdrawOutput(filePath) {
  try {
    try {
      unlinkSync(filePath);
    } catch (error) {
      if (!error || error.code !== 'ENOENT') {
        throw error;
      }
    }
    fsyncDirectory(dirname(filePath));
  } catch {
    throw new BaselineError('source changed after publication and baseline withdrawal failed');
  }
}
