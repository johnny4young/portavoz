#!/usr/bin/env node
// Keep the landing page's DMG size labels equal to the release's notarized DMG.

import {readFileSync, writeFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

export const SITE_HTML_RELATIVE = 'site/index.html';
const DEFAULT_REPOSITORY = 'johnny4young/portavoz';
const LABEL_ELEMENT_RE = /(<([a-zA-Z0-9]+)\b[^>]*\bdata-release-dmg-size\b[^>]*>)([^<]*)(<\/\2>)/g;
const LABEL_RE = /^\d+\.\d MB$/;

export class SiteReleaseSyncError extends Error {}

/** Decimal megabytes, as Finder and GitHub's asset list show them. */
export function formatDmgSize(bytes) {
  if (!Number.isSafeInteger(bytes) || bytes <= 0) {
    throw new SiteReleaseSyncError('DMG byte size must be a positive integer');
  }
  return `${(bytes / 1_000_000).toFixed(1)} MB`;
}

/** Size label of the `Portavoz-<version>.dmg` asset of a GitHub release payload. */
export function dmgSizeFromRelease(rawJson) {
  if (typeof rawJson !== 'string' || !rawJson.trim()) {
    throw new SiteReleaseSyncError('GitHub release payload is empty');
  }
  let release;
  try {
    release = JSON.parse(rawJson);
  } catch (error) {
    throw new SiteReleaseSyncError(`GitHub release payload is not valid JSON: ${error.message}`);
  }
  const tag = typeof release?.tag_name === 'string' ? release.tag_name : '';
  const version = tag.replace(/^v/, '');
  if (!/^\d+\.\d+\.\d+$/.test(version)) {
    throw new SiteReleaseSyncError(`invalid GitHub release tag_name: "${tag}"`);
  }
  const name = `Portavoz-${version}.dmg`;
  const asset = (Array.isArray(release.assets) ? release.assets : []).find((a) => a?.name === name);
  if (!asset) throw new SiteReleaseSyncError(`GitHub release ${tag} has no asset named ${name}`);
  return {name, label: formatDmgSize(asset.size)};
}

/** Every label agrees and is well formed; returns it. */
export function checkHtmlDmgSize(html) {
  const labels = [...html.matchAll(LABEL_ELEMENT_RE)].map((match) => match[3].trim());
  if (labels.length === 0) {
    throw new SiteReleaseSyncError('site HTML contains no data-release-dmg-size elements');
  }
  const distinct = [...new Set(labels)];
  if (distinct.length !== 1 || !LABEL_RE.test(distinct[0])) {
    throw new SiteReleaseSyncError(`site HTML DMG size labels disagree or are malformed: ${distinct.join(', ')}`);
  }
  return distinct[0];
}

export function syncHtmlDmgSize(html, label) {
  checkHtmlDmgSize(html);
  return html.replace(LABEL_ELEMENT_RE, (_all, open, _tag, _value, close) => `${open}${label}${close}`);
}

async function fetchRelease(tag, repo, env) {
  const path = tag === 'latest' ? 'latest' : `tags/${encodeURIComponent(tag)}`;
  const url = `https://api.github.com/repos/${repo}/releases/${path}`;
  const headers = {Accept: 'application/vnd.github+json', 'User-Agent': 'portavoz-sync-site-release'};
  const token = env.GH_TOKEN || env.GITHUB_TOKEN;
  if (token) headers.Authorization = `Bearer ${token}`;
  const response = await fetch(url, {headers, signal: AbortSignal.timeout(15_000)});
  if (!response.ok) throw new SiteReleaseSyncError(`GitHub release lookup failed (${response.status}) at ${url}`);
  return response.text();
}

function parseArgs(argv) {
  const options = {mode: '', source: '', repo: DEFAULT_REPOSITORY, html: SITE_HTML_RELATIVE};
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    const value = () => {
      const next = argv[++index];
      if (!next) throw new SiteReleaseSyncError(`${arg} requires a value`);
      return next;
    };
    if (arg === '--check') options.mode = 'check';
    else if (arg === '--from-github-release') { options.mode = 'github'; options.source = value(); }
    else if (arg === '--from-github-json') { options.mode = 'json'; options.source = value(); }
    else if (arg === '--repo') options.repo = value();
    else if (arg === '--html') options.html = value();
    else throw new SiteReleaseSyncError(`unknown argument: ${arg}`);
  }
  if (!options.mode) {
    throw new SiteReleaseSyncError(
      'usage: sync_site_release.mjs (--check | --from-github-release <tag|latest> | --from-github-json <file>) [--repo owner/name] [--html path]',
    );
  }
  return options;
}

export async function main(argv = process.argv.slice(2), io = {stdout: process.stdout, stderr: process.stderr, cwd: process.cwd(), env: process.env}) {
  try {
    const options = parseArgs(argv);
    const htmlPath = resolve(io.cwd, options.html);
    const html = readFileSync(htmlPath, 'utf8');
    if (options.mode === 'check') {
      io.stdout.write(`✓ site DMG size labels agree (${checkHtmlDmgSize(html)})\n`);
      return 0;
    }
    const raw = options.mode === 'github'
      ? await fetchRelease(options.source, options.repo, io.env)
      : readFileSync(resolve(io.cwd, options.source), 'utf8');
    const {name, label} = dmgSizeFromRelease(raw);
    writeFileSync(htmlPath, syncHtmlDmgSize(html, label), 'utf8');
    io.stdout.write(`Synced site DMG size to ${label} (${name}).\n`);
    return 0;
  } catch (error) {
    io.stderr.write(`✗ ${error?.message ?? error}\n`);
    return error instanceof SiteReleaseSyncError ? 1 : 2;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exitCode = await main();
}
