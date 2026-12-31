#!/usr/bin/env node
// Verifies pinned Hugging Face model artifact URLs in Sources/ModelStoreKit.
// Keeps one issue open while any pinned URL is broken; inconclusive results fail closed.
import {execFile} from 'node:child_process';
import {readdirSync, readFileSync} from 'node:fs';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {promisify} from 'node:util';

export const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
export const ISSUE_TITLE = 'Pinned ML model links are unreachable';
const ISSUE_AUTHOR = 'github-actions[bot]';
const MODEL_DIR_REL = join('Sources', 'ModelStoreKit');
const REDIRECT_STATUSES = new Set([301, 302, 303, 307, 308]);
const LOGIN_PATH_RE = /\/(login|signin|oauth|auth)\b/i;
const HEX_SHA_RE = /^[0-9a-f]{40}$/;
const REPO_RE = /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/;
const RESOLVE_LITERAL_RE = /https?:\/\/[^"\s]+\/resolve\/[0-9a-f]{40}[^"\s]*/g;
const CONST_STRING_RE = /\bstatic\s+let\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*String)?\s*=\s*"((?:[^"\\]|\\.)*)"/g;
const DESCRIPTOR_DECL_RE = /\bstatic\s+let\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*ModelDescriptor)?\s*=\s*ModelDescriptor\s*\(/g;

// Strips Swift line and nested block comments while leaving string literals intact.
function stripSwiftComments(source) {
  let out = '';
  let i = 0;
  let blockDepth = 0;
  while (i < source.length) {
    const ch = source[i];
    const next = source[i + 1];
    if (blockDepth > 0) {
      if (ch === '/' && next === '*') {
        blockDepth++;
        i += 2;
      } else if (ch === '*' && next === '/') {
        blockDepth--;
        i += 2;
      } else {
        if (ch === '\n') out += '\n';
        i++;
      }
      continue;
    }
    if (ch === '/' && next === '/') {
      while (i < source.length && source[i] !== '\n') i++;
      continue;
    }
    if (ch === '/' && next === '*') {
      blockDepth = 1;
      i += 2;
      continue;
    }
    if (source.startsWith('"""', i)) {
      out += '"""';
      i += 3;
      while (i < source.length && !source.startsWith('"""', i)) {
        if (source[i] === '\\' && i + 1 < source.length) {
          out += source[i] + source[i + 1];
          i += 2;
        } else {
          out += source[i++];
        }
      }
      if (i < source.length) {
        out += '"""';
        i += 3;
      }
      continue;
    }
    if (ch === '"') {
      out += '"';
      i++;
      while (i < source.length && source[i] !== '"') {
        if (source[i] === '\\' && i + 1 < source.length) {
          out += source[i] + source[i + 1];
          i += 2;
        } else {
          out += source[i++];
        }
      }
      if (i < source.length) out += source[i++];
      continue;
    }
    out += source[i++];
  }
  return out;
}

function findBalanced(text, openIndex, openChar, closeChar) {
  let depth = 0;
  let i = openIndex;
  while (i < text.length) {
    const ch = text[i];
    if (ch === '"') {
      i++;
      while (i < text.length && text[i] !== '"') {
        if (text[i] === '\\' && i + 1 < text.length) i += 2;
        else i++;
      }
      i++;
      continue;
    }
    if (ch === openChar) depth++;
    else if (ch === closeChar) {
      depth--;
      if (depth === 0) return i;
    }
    i++;
  }
  return -1;
}

function splitTopLevel(text) {
  const parts = [];
  let start = 0;
  let paren = 0;
  let bracket = 0;
  let brace = 0;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (ch === '"') {
      i++;
      while (i < text.length && text[i] !== '"') {
        if (text[i] === '\\' && i + 1 < text.length) i += 2;
        else i++;
      }
      continue;
    }
    if (ch === '(') paren++;
    else if (ch === ')') paren--;
    else if (ch === '[') bracket++;
    else if (ch === ']') bracket--;
    else if (ch === '{') brace++;
    else if (ch === '}') brace--;
    else if (ch === ',' && paren === 0 && bracket === 0 && brace === 0) {
      parts.push(text.slice(start, i));
      start = i + 1;
    }
  }
  parts.push(text.slice(start));
  return parts.map(part => part.trim()).filter(Boolean);
}

function resolveInterpolations(raw, constants, context) {
  const resolved = raw.replace(/\\\(([A-Za-z_][A-Za-z0-9_]*)\)/g, (match, name) => {
    if (!constants.has(name)) {
      throw new Error(`Unresolved interpolation ${match} in ${context}`);
    }
    return constants.get(name);
  });
  if (resolved.includes('\\(')) {
    throw new Error(`Unresolved interpolation in ${context}: ${raw}`);
  }
  return resolved;
}

function extractStringArg(body, label, constants, context) {
  const match = new RegExp(`\\b${label}\\s*:\\s*"((?:[^"\\\\]|\\\\.)*)"`).exec(body);
  if (!match) throw new Error(`Missing ${label} in ${context}`);
  return resolveInterpolations(match[1], constants, `${context}.${label}`);
}

function extractResolveBase(body, constants, context) {
  const match = /\bresolveBase\s*:\s*URL\s*\(\s*string\s*:\s*"((?:[^"\\]|\\.)*)"\s*\)\s*!/.exec(body);
  if (!match) throw new Error(`Missing resolveBase in ${context}`);
  return resolveInterpolations(match[1], constants, `${context}.resolveBase`);
}

function extractArtifacts(body, constants, context) {
  const key = /\bartifacts\s*:\s*\[/.exec(body);
  if (!key) throw new Error(`Missing artifacts array in ${context}`);
  const openIndex = key.index + key[0].length - 1;
  const closeIndex = findBalanced(body, openIndex, '[', ']');
  if (closeIndex === -1) throw new Error(`Unbalanced artifacts array in ${context}`);
  const entries = splitTopLevel(body.slice(openIndex + 1, closeIndex));
  if (entries.length === 0) throw new Error(`Model ${context} has zero artifacts`);
  return entries.map((entry, idx) => {
    const match = /^(?:ModelArtifact\(\s*path:\s*|artifact\(\s*)"((?:[^"\\]|\\.)*)"/.exec(entry);
    if (!match) {
      throw new Error(`Unrecognized artifact entry #${idx + 1} in ${context}: ${entry.slice(0, 80)}`);
    }
    return resolveInterpolations(match[1], constants, `${context}.artifacts[${idx}]`);
  });
}

export function parseCatalog(root = ROOT) {
  const modelDir = join(root, MODEL_DIR_REL);
  const files = readdirSync(modelDir).filter(name => name.endsWith('.swift')).sort();
  const sources = files.map(name => ({
    name,
    code: stripSwiftComments(readFileSync(join(modelDir, name), 'utf8')),
  }));

  const constants = new Map();
  for (const {code} of sources) {
    for (const match of code.matchAll(CONST_STRING_RE)) {
      constants.set(match[1], match[2]);
    }
  }

  let totalDescriptorCalls = 0;
  const allResolveLiterals = new Set();
  const models = [];
  const seenIds = new Set();
  const accountedBases = new Set();

  for (const {name, code} of sources) {
    for (const match of code.matchAll(/\bModelDescriptor\s*\(/g)) {
      void match;
      totalDescriptorCalls++;
    }
    for (const match of code.matchAll(RESOLVE_LITERAL_RE)) {
      allResolveLiterals.add(match[0]);
    }
    for (const match of code.matchAll(DESCRIPTOR_DECL_RE)) {
      const property = match[1];
      const openIndex = match.index + match[0].length - 1;
      const closeIndex = findBalanced(code, openIndex, '(', ')');
      if (closeIndex === -1) {
        throw new Error(`Unbalanced ModelDescriptor declaration for ${property} in ${name}`);
      }
      const body = code.slice(openIndex + 1, closeIndex);
      const context = `${name}:${property}`;
      const id = extractStringArg(body, 'id', constants, context);
      if (seenIds.has(id)) throw new Error(`Duplicate model id: ${id}`);
      seenIds.add(id);
      const resolveBase = extractResolveBase(body, constants, context);
      if (!resolveBase.startsWith('https://')) {
        throw new Error(`Non-HTTPS resolveBase in ${context}: ${resolveBase}`);
      }
      const revision = extractStringArg(body, 'revision', constants, context);
      if (!HEX_SHA_RE.test(revision)) {
        throw new Error(`Invalid revision SHA in ${context}: ${revision}`);
      }
      if (!resolveBase.includes(revision)) {
        throw new Error(`resolveBase missing revision ${revision} in ${context}`);
      }
      const artifacts = extractArtifacts(body, constants, context);
      const base = resolveBase.replace(/\/+$/, '');
      accountedBases.add(resolveBase);
      models.push({
        property,
        id,
        revision,
        resolveBase: base,
        urls: artifacts.map(artifactPath => `${base}/${artifactPath.replace(/^\/+/, '')}`),
      });
    }
  }

  if (models.length === 0) {
    throw new Error(`No models found in ${MODEL_DIR_REL}`);
  }
  if (models.length !== totalDescriptorCalls) {
    throw new Error(`Parsed ${models.length} ModelDescriptor declarations but found ${totalDescriptorCalls} calls`);
  }
  for (const literal of allResolveLiterals) {
    if (!accountedBases.has(literal)) {
      throw new Error(`Unaccounted /resolve/ URL literal: ${literal}`);
    }
  }
  return models;
}

const defaultSleep = ms => new Promise(done => setTimeout(done, ms));

function retryDelayMs(res, attempt) {
  const retryAfter = res?.headers?.get?.('retry-after');
  if (retryAfter && /^\d+$/.test(retryAfter.trim())) {
    return Math.min(5_000, Number(retryAfter.trim()) * 1000);
  }
  return Math.min(5_000, 500 * (attempt + 1));
}

async function cancelBody(res) {
  try {
    await res?.body?.cancel?.();
  } catch {
    // Closing unused bodies prevents socket leaks; errors here do not change HTTP status.
  }
}

export async function checkUrl(url, {
  fetchImpl = globalThis.fetch,
  timeoutMs = 10_000,
  maxRedirects = 5,
  maxRetries = 2,
  sleep = defaultSleep,
  deadlineMs = Infinity,
  now = () => Date.now(),
} = {}) {
  const originalHost = new URL(url).host;
  let method = 'HEAD';
  let usedGetFallback = false;

  for (let attempt = 0; ; attempt++) {
    let currentUrl = url;
    let hops = 0;
    let crossedHost = false;
    let restartWithGet = false;
    let retryWait = null;
    let failureReason = '';
    let lastStatus = null;

    while (true) {
      const remainingTimeout = Math.min(timeoutMs, deadlineMs - now());
      if (remainingTimeout <= 0) {
        return {url, status: 'inconclusive', statusCode: null, reason: 'deadline exceeded'};
      }
      let res;
      try {
        const init = {
          method,
          redirect: 'manual',
          signal: AbortSignal.timeout(remainingTimeout),
        };
        if (method === 'GET') init.headers = {Range: 'bytes=0-0'};
        res = await fetchImpl(currentUrl, init);
      } catch (error) {
        if (deadlineMs - now() <= 0) {
          return {url, status: 'inconclusive', statusCode: null, reason: 'deadline exceeded'};
        }
        failureReason = error?.message || 'network error';
        retryWait = Math.min(5_000, 500 * (attempt + 1));
        break;
      }

      const status = res.status;
      lastStatus = status;
      const location = REDIRECT_STATUSES.has(status) ? res.headers?.get?.('location') : null;
      await cancelBody(res);

      if (REDIRECT_STATUSES.has(status)) {
        if (!location) {
          return {url, status: 'broken', statusCode: status, reason: `HTTP ${status} missing Location`};
        }
        let nextUrl;
        try {
          nextUrl = new URL(location, currentUrl);
        } catch {
          return {url, status: 'broken', statusCode: status, reason: `HTTP ${status} invalid Location`};
        }
        if (nextUrl.protocol !== 'https:') {
          return {url, status: 'broken', statusCode: status, reason: `non-HTTPS redirect (${nextUrl.protocol})`};
        }
        if (LOGIN_PATH_RE.test(nextUrl.pathname)) {
          return {url, status: 'broken', statusCode: status, reason: `gated/login redirect (${nextUrl.pathname})`};
        }
        if (hops >= maxRedirects) {
          return {url, status: 'broken', statusCode: status, reason: `too many redirects (>${maxRedirects})`};
        }
        if (nextUrl.host !== originalHost) crossedHost = true;
        currentUrl = nextUrl.toString();
        hops++;
        continue;
      }

      if (status === 200 || (method === 'GET' && status === 206)) {
        return {url, status: 'ok', statusCode: status, reason: `HTTP ${status}`};
      }

      // Signed CDN URLs may reject HEAD (405 or cross-host 403) while serving ranged GET.
      if (!usedGetFallback && (status === 405 || (method === 'HEAD' && status === 403 && crossedHost))) {
        usedGetFallback = true;
        method = 'GET';
        restartWithGet = true;
        break;
      }

      if (status === 429 || status >= 500) {
        failureReason = `HTTP ${status}`;
        retryWait = retryDelayMs(res, attempt);
        break;
      }

      return {url, status: 'broken', statusCode: status, reason: `HTTP ${status}`};
    }

    if (restartWithGet) {
      attempt--;
      continue;
    }

    if (attempt >= maxRetries) {
      return {
        url,
        status: 'inconclusive',
        statusCode: lastStatus,
        reason: `${failureReason} after ${attempt + 1} attempts`,
      };
    }

    const boundedWait = Math.min(retryWait ?? 500, deadlineMs - now());
    if (boundedWait <= 0) {
      return {url, status: 'inconclusive', statusCode: lastStatus, reason: 'deadline exceeded'};
    }
    await sleep(boundedWait);
  }
}

export async function checkCatalog(models, {
  concurrency = 6,
  overallTimeoutMs = 420_000,
  now = () => Date.now(),
  ...checkOptions
} = {}) {
  const targets = [];
  for (const model of models) {
    for (const url of model.urls) {
      targets.push({modelId: model.id, url});
    }
  }
  if (targets.length === 0) {
    throw new Error('No URLs to check');
  }

  const deadlineMs = now() + overallTimeoutMs;
  const results = new Array(targets.length);
  let nextIndex = 0;

  async function worker() {
    while (true) {
      const index = nextIndex++;
      if (index >= targets.length) return;
      const target = targets[index];
      if (deadlineMs - now() <= 0) {
        results[index] = {
          modelId: target.modelId,
          url: target.url,
          status: 'inconclusive',
          statusCode: null,
          reason: 'deadline exceeded',
        };
        continue;
      }
      const result = await checkUrl(target.url, {...checkOptions, deadlineMs, now});
      results[index] = {modelId: target.modelId, ...result};
    }
  }

  const workerCount = Math.min(Math.max(1, concurrency), targets.length);
  await Promise.all(Array.from({length: workerCount}, () => worker()));

  return {
    total: results.length,
    ok: results.filter(r => r.status === 'ok'),
    broken: results.filter(r => r.status === 'broken'),
    inconclusive: results.filter(r => r.status === 'inconclusive'),
  };
}

export function modelLinksArguments(args, env = {}) {
  const dryRunEnv = env.MODEL_LINKS_DRY_RUN ?? '';
  if (!['', 'false', 'true'].includes(dryRunEnv)) {
    throw new TypeError(`Invalid MODEL_LINKS_DRY_RUN value: ${dryRunEnv}`);
  }
  let dryRun = dryRunEnv === 'true';
  const fields = {};
  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (arg === '--dry-run') {
      dryRun = true;
      continue;
    }
    if (!['--repository', '--run-url', '--root'].includes(arg) || arg in fields) {
      throw new TypeError(`Unexpected argument: ${arg}`);
    }
    const value = args[++i];
    if (!value) throw new TypeError(`Missing value for ${arg}`);
    fields[arg] = value;
  }

  const repository = fields['--repository'] ?? '';
  const runUrl = fields['--run-url'] ?? '';
  if (!dryRun) {
    if (!REPO_RE.test(repository) || repository.includes('..')) {
      throw new TypeError('Missing or invalid --repository OWNER/REPO');
    }
    let parsedRunUrl;
    try {
      parsedRunUrl = new URL(runUrl);
    } catch {
      throw new TypeError('Missing or invalid --run-url');
    }
    if (parsedRunUrl.protocol !== 'https:') {
      throw new TypeError('--run-url must use https://');
    }
  }
  return {dryRun, repository, runUrl, root: fields['--root'] ? resolve(fields['--root']) : ROOT};
}

export function issueAction(summary, openNumber) {
  if (summary.broken.length > 0) {
    return openNumber === null ? {kind: 'create'} : {kind: 'edit', number: openNumber};
  }
  if (summary.inconclusive.length > 0) {
    return {kind: 'none'};
  }
  return openNumber === null ? {kind: 'none'} : {kind: 'close', number: openNumber};
}

export function exitCodeFor(summary) {
  return summary.broken.length === 0 && summary.inconclusive.length === 0 ? 0 : 1;
}

export function issueBody(summary, {runUrl = ''} = {}) {
  const lines = [
    `Checked ${summary.total} pinned model artifact URLs: ${summary.ok.length} ok, ${summary.broken.length} broken, ${summary.inconclusive.length} inconclusive.`,
  ];
  if (summary.broken.length > 0) {
    lines.push('', '### Broken', '');
    for (const item of summary.broken) {
      lines.push(`- \`${item.modelId}\` (${item.reason}): ${item.url}`);
    }
  }
  if (summary.inconclusive.length > 0) {
    lines.push('', '### Inconclusive', '');
    for (const item of summary.inconclusive) {
      lines.push(`- \`${item.modelId}\` (${item.reason}): ${item.url}`);
    }
  }
  if (runUrl) lines.push('', `Run: ${runUrl}`);
  return lines.join('\n');
}

const execFileAsync = promisify(execFile);
async function gh(args) {
  const {stdout} = await execFileAsync('gh', args, {encoding: 'utf8', timeout: 60_000, maxBuffer: 16 * 1024 * 1024});
  return stdout;
}

async function openIssueNumber() {
  const found = JSON.parse(await gh(['issue', 'list', '--state', 'open', '--author', ISSUE_AUTHOR,
    '--limit', '100', '--json', 'number,title']));
  return found.find(issue => issue.title === ISSUE_TITLE)?.number ?? null;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const options = modelLinksArguments(process.argv.slice(2), process.env);
    const models = parseCatalog(options.root);
    const summary = await checkCatalog(models);
    const body = issueBody(summary, {runUrl: options.runUrl});
    process.stdout.write(`${body}\n`);
    if (!options.dryRun) {
      const action = issueAction(summary, await openIssueNumber());
      if (action.kind === 'create') await gh(['issue', 'create', '--title', ISSUE_TITLE, '--body', body]);
      if (action.kind === 'edit') await gh(['issue', 'edit', String(action.number), '--body', body]);
      if (action.kind === 'close') {
        await gh(['issue', 'close', String(action.number), '--comment',
          `All ${summary.total} pinned model artifact URLs are reachable again. ${options.runUrl}`]);
      }
      process.stdout.write(`Issue action: ${action.kind}\n`);
    }
    if (summary.broken.length > 0) {
      process.stderr.write(`::error::${ISSUE_TITLE} (${summary.broken.length} broken, ${summary.inconclusive.length} inconclusive)\n`);
    } else if (summary.inconclusive.length > 0) {
      process.stderr.write(`::error::Pinned ML model link check is inconclusive (${summary.inconclusive.length} inconclusive)\n`);
    }
    process.exitCode = exitCodeFor(summary);
  } catch (error) {
    process.stderr.write(`::error::Pinned ML model link check failed: ${error.message}\n`);
    process.exitCode = 1;
  }
}
