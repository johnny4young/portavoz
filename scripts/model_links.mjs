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
export const MAX_ISSUE_BODY_BYTES = 60_000;
const ISSUE_AUTHOR = 'github-actions[bot]';
const MODEL_DIR_REL = join('Sources', 'ModelStoreKit');
const REDIRECT_STATUSES = new Set([301, 302, 303, 307, 308]);
const LOGIN_HOST_RE = /^(login|auth|signin|oauth)\./i;
const LOGIN_PATH_RE = /\/(login|signin|oauth|auth)(?:\/|$)/i;
const EMPTY_CONTENT_RANGE_RE = /^bytes\s+\*\/0$/i;
const IPV4_RE = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/;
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

function isForbiddenIpv4(octets) {
  const [a, b] = octets;
  return a === 0
    || a === 10
    || a === 127
    || (a === 169 && b === 254)
    || (a === 172 && b >= 16 && b <= 31)
    || (a === 192 && b === 168);
}

function parseIpv4(host) {
  const match = IPV4_RE.exec(host);
  if (!match) return null;
  const octets = match.slice(1).map(Number);
  return octets.every(octet => octet >= 0 && octet <= 255) ? octets : null;
}

function parseIpv6Groups(host) {
  if (!host.includes(':')) return null;
  const halves = host.split('::');
  if (halves.length > 2) return null;
  const parsePart = part => {
    if (!part) return [];
    const tokens = part.split(':');
    const out = [];
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i];
      if (token.includes('.') && i === tokens.length - 1) {
        const v4 = parseIpv4(token);
        if (!v4) return null;
        out.push((v4[0] << 8) | v4[1], (v4[2] << 8) | v4[3]);
      } else if (/^[0-9a-f]{1,4}$/i.test(token)) {
        out.push(parseInt(token, 16));
      } else {
        return null;
      }
    }
    return out;
  };
  const left = parsePart(halves[0]);
  const right = halves.length === 2 ? parsePart(halves[1]) : [];
  if (!left || !right) return null;
  if (halves.length === 1) return left.length === 8 ? left : null;
  const missing = 8 - left.length - right.length;
  if (missing < 0) return null;
  return [...left, ...Array(missing).fill(0), ...right];
}

function isForbiddenRedirectHost(hostname) {
  const host = hostname.toLowerCase().replace(/^\[|\]$/g, '').replace(/\.+$/, '');
  if (host === 'localhost' || host.endsWith('.localhost')) return true;
  const v4 = parseIpv4(host);
  if (v4) return isForbiddenIpv4(v4);
  const v6 = parseIpv6Groups(host);
  if (!v6) return false;
  if (v6.every(group => group === 0)) return true;
  if (v6.slice(0, 7).every(group => group === 0) && v6[7] === 1) return true;
  if ((v6[0] & 0xfe00) === 0xfc00 || (v6[0] & 0xffc0) === 0xfe80) return true;
  if (v6.slice(0, 5).every(group => group === 0) && v6[5] === 0xffff) {
    return isForbiddenIpv4([v6[6] >> 8, v6[6] & 0xff, v6[7] >> 8, v6[7] & 0xff]);
  }
  return false;
}

export function sanitizeMarkdown(value, maxLength = 200) {
  const normalized = String(value)
    .replace(/[\r\n\t]+/g, ' ')
    .replace(/[\u0000-\u001f\u007f]/g, '')
    .replace(/\s+/g, ' ')
    .trim();
  const truncated = normalized.length > maxLength ? `${normalized.slice(0, maxLength)}...` : normalized;
  return truncated
    .replace(/\\/g, '\\\\')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/([[\]()`])/g, '\\$1')
    .replace(/@([A-Za-z0-9_-])/g, '@\u200b$1');
}

export function escapeWorkflowCommand(value) {
  return String(value).replace(/%/g, '%25').replace(/\r/g, '%0D').replace(/\n/g, '%0A');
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
      let parsedBase;
      try {
        parsedBase = new URL(resolveBase);
      } catch {
        throw new Error(`Invalid resolveBase in ${context}: ${resolveBase}`);
      }
      if (parsedBase.protocol !== 'https:') {
        throw new Error(`Non-HTTPS resolveBase in ${context}: ${resolveBase}`);
      }
      if (parsedBase.username || parsedBase.password) {
        throw new Error(`resolveBase must not include credentials in ${context}`);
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
      const rawLocation = REDIRECT_STATUSES.has(status) ? res.headers?.get?.('location') : null;
      const location = rawLocation === null || rawLocation === undefined ? '' : rawLocation.trim();
      const contentRange = status === 416 ? (res.headers?.get?.('content-range')?.trim() ?? '') : '';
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
        if (nextUrl.username || nextUrl.password) {
          return {url, status: 'broken', statusCode: status, reason: 'redirect URL contains credentials'};
        }
        if (isForbiddenRedirectHost(nextUrl.hostname)) {
          return {url, status: 'broken', statusCode: status, reason: `forbidden redirect host (${nextUrl.hostname})`};
        }
        if (LOGIN_HOST_RE.test(nextUrl.hostname) || LOGIN_PATH_RE.test(nextUrl.pathname)) {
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

      if (status === 200 || (method === 'GET' && (status === 206 || (status === 416 && EMPTY_CONTENT_RANGE_RE.test(contentRange))))) {
        return {url, status: 'ok', statusCode: status, reason: `HTTP ${status}`};
      }

      // Signed CDN URLs may reject HEAD (405 or cross-host 403) while serving ranged GET.
      if (!usedGetFallback && (status === 405 || (method === 'HEAD' && status === 403 && crossedHost))) {
        usedGetFallback = true;
        method = 'GET';
        restartWithGet = true;
        break;
      }

      if (status === 408 || status === 429 || status >= 500) {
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
  const header = `Checked ${summary.total} pinned model artifact URLs: ${summary.ok.length} ok, ${summary.broken.length} broken, ${summary.inconclusive.length} inconclusive.`;
  const footer = runUrl ? `\n\nRun: ${sanitizeMarkdown(runUrl, 500)}` : '';
  const sections = [
    ['Broken', summary.broken],
    ['Inconclusive', summary.inconclusive],
  ].filter(([, items]) => items.length > 0);
  const parts = [header];
  let usedBytes = Buffer.byteLength(header + footer, 'utf8');

  for (let s = 0; s < sections.length; s++) {
    const [heading, items] = sections[s];
    const sectionHeader = `\n\n### ${heading}\n`;
    const reserveNotice = `\n- ... and ${items.length} more`;
    let reservedLaterBytes = 0;
    for (let k = s + 1; k < sections.length; k++) {
      const [laterHeading, laterItems] = sections[k];
      reservedLaterBytes += Buffer.byteLength(`\n\n### ${laterHeading}\n\n- ... and ${laterItems.length} more`, 'utf8');
    }
    if (usedBytes + Buffer.byteLength(sectionHeader + reserveNotice, 'utf8') + reservedLaterBytes > MAX_ISSUE_BODY_BYTES) {
      break;
    }
    parts.push(sectionHeader);
    usedBytes += Buffer.byteLength(sectionHeader, 'utf8');
    let omitted = 0;
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      const safeModelId = sanitizeMarkdown(String(item.modelId).replace(/`/g, "'"), 120);
      const line = `\n- \`${safeModelId}\` (${sanitizeMarkdown(item.reason, 200)}): ${sanitizeMarkdown(item.url, 500)}`;
      const remainingAfter = items.length - i - 1;
      const noticeBytes = remainingAfter > 0 ? Buffer.byteLength(`\n- ... and ${remainingAfter} more`, 'utf8') : 0;
      const lineBytes = Buffer.byteLength(line, 'utf8');
      if (usedBytes + lineBytes + noticeBytes + reservedLaterBytes > MAX_ISSUE_BODY_BYTES) {
        omitted = items.length - i;
        break;
      }
      parts.push(line);
      usedBytes += lineBytes;
    }
    if (omitted > 0) {
      const notice = `\n- ... and ${omitted} more`;
      parts.push(notice);
      usedBytes += Buffer.byteLength(notice, 'utf8');
    }
  }
  if (footer) parts.push(footer);
  return parts.join('');
}

export function buildGhIssueArgs(action, {repository, body = '', total = 0, runUrl = ''} = {}) {
  if (action.kind === 'list') {
    return ['issue', 'list', '--repo', repository, '--state', 'open', '--author', ISSUE_AUTHOR,
      '--limit', '100', '--json', 'number,title'];
  }
  if (action.kind === 'create') {
    return ['issue', 'create', '--repo', repository, '--title', ISSUE_TITLE, '--body', body];
  }
  if (action.kind === 'edit') {
    return ['issue', 'edit', String(action.number), '--repo', repository, '--body', body];
  }
  if (action.kind === 'close') {
    return ['issue', 'close', String(action.number), '--repo', repository, '--comment',
      `All ${total} pinned model artifact URLs are reachable again. ${runUrl}`];
  }
  throw new Error(`Unsupported gh issue action: ${action.kind}`);
}

const execFileAsync = promisify(execFile);
async function gh(args) {
  const {stdout} = await execFileAsync('gh', args, {encoding: 'utf8', timeout: 60_000, maxBuffer: 16 * 1024 * 1024});
  return stdout;
}

async function openIssueNumber(repository) {
  const found = JSON.parse(await gh(buildGhIssueArgs({kind: 'list'}, {repository})));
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
      const action = issueAction(summary, await openIssueNumber(options.repository));
      if (action.kind !== 'none') {
        await gh(buildGhIssueArgs(action, {
          repository: options.repository,
          body,
          total: summary.total,
          runUrl: options.runUrl,
        }));
      }
      process.stdout.write(`Issue action: ${action.kind}\n`);
    }
    if (summary.broken.length > 0) {
      process.stderr.write(`::error::${escapeWorkflowCommand(`${ISSUE_TITLE} (${summary.broken.length} broken, ${summary.inconclusive.length} inconclusive)`)}\n`);
    } else if (summary.inconclusive.length > 0) {
      process.stderr.write(`::error::${escapeWorkflowCommand(`Pinned ML model link check is inconclusive (${summary.inconclusive.length} inconclusive)`)}\n`);
    }
    process.exitCode = exitCodeFor(summary);
  } catch (error) {
    process.stderr.write(`::error::${escapeWorkflowCommand(`Pinned ML model link check failed: ${error.message}`)}\n`);
    process.exitCode = 1;
  }
}
