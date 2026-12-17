#!/usr/bin/env node
// Sync and validate the landing page's notarized DMG size against release metadata.

import {createHash} from 'node:crypto';
import {lstatSync, readFileSync, writeFileSync} from 'node:fs';
import {basename, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';
import {parseXml, SPARKLE_NAMESPACE} from './verify_release_appcast.mjs';

export const DEFAULT_REPOSITORY = 'johnny4young/portavoz';
export const DEFAULT_DOWNLOAD_URL = `https://github.com/${DEFAULT_REPOSITORY}/releases/latest`;
export const RELEASE_JSON_RELATIVE = 'site/release.json';
export const SITE_HTML_RELATIVE = 'site/index.html';

const DMG_SIZE_ELEMENT_RE = /(<([a-zA-Z0-9]+)\b[^>]*\bdata-release-dmg-size\b[^>]*>)([^<]*)(<\/\2>)/g;
const SEMVER_RE = /^\d+\.\d+\.\d+$/;
const SHA256_RE = /^[0-9a-f]{64}$/;

export class SiteReleaseSyncError extends Error {}

/** Formats a positive byte count using decimal megabytes (matching macOS Finder). */
export function formatDmgSize(bytes) {
  if (!Number.isSafeInteger(bytes) || bytes <= 0) {
    throw new SiteReleaseSyncError('DMG byte size must be a positive integer');
  }
  return `${(bytes / 1_000_000).toFixed(1)} MB`;
}

function readNonEmptyText(path, label) {
  let stat;
  try {
    stat = lstatSync(path);
  } catch (error) {
    if (error?.code === 'ENOENT') {
      throw new SiteReleaseSyncError(`${label} not found: ${path}`);
    }
    throw error;
  }
  if (!stat.isFile()) {
    throw new SiteReleaseSyncError(`${label} must be a regular file: ${path}`);
  }
  const text = readFileSync(path, 'utf8');
  if (!text.trim()) {
    throw new SiteReleaseSyncError(`${label} is empty: ${path}`);
  }
  return text;
}

/** Validates canonical `site/release.json` fields and returns a normalized copy. */
export function parseReleaseMetadata(rawJson) {
  if (typeof rawJson !== 'string' || !rawJson.trim()) {
    throw new SiteReleaseSyncError('release metadata is empty');
  }
  let data;
  try {
    data = JSON.parse(rawJson);
  } catch (error) {
    throw new SiteReleaseSyncError(`release metadata is not valid JSON: ${error.message}`);
  }
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    throw new SiteReleaseSyncError('release metadata must be a JSON object');
  }
  const version = typeof data.version === 'string' ? data.version.trim() : '';
  if (!SEMVER_RE.test(version)) {
    throw new SiteReleaseSyncError(`invalid release version: ${data.version}`);
  }
  const expectedDmgName = `Portavoz-${version}.dmg`;
  if (data.dmgName !== expectedDmgName) {
    throw new SiteReleaseSyncError(`dmgName must be ${expectedDmgName}, got ${data.dmgName}`);
  }
  const dmgBytes = data.dmgBytes;
  const expectedLabel = formatDmgSize(dmgBytes);
  if (data.dmgSizeLabel !== expectedLabel) {
    throw new SiteReleaseSyncError(
      `dmgSizeLabel (${data.dmgSizeLabel}) does not match dmgBytes (${expectedLabel})`,
    );
  }
  const rawSha = data.dmgSha256;
  let dmgSha256 = null;
  if (rawSha !== null && rawSha !== undefined && rawSha !== '') {
    const normalizedSha = typeof rawSha === 'string' ? rawSha.trim().toLowerCase() : '';
    if (!SHA256_RE.test(normalizedSha)) {
      throw new SiteReleaseSyncError('dmgSha256 must be a 64-character lowercase hex digest');
    }
    dmgSha256 = normalizedSha;
  }
  const downloadUrl = typeof data.downloadUrl === 'string' ? data.downloadUrl.trim() : '';
  if (!downloadUrl.startsWith('https://')) {
    throw new SiteReleaseSyncError('downloadUrl must start with https://');
  }
  return {
    version,
    dmgName: expectedDmgName,
    dmgBytes,
    dmgSizeLabel: expectedLabel,
    dmgSha256,
    downloadUrl,
  };
}

/** Extracts all rendered values tagged with `data-release-dmg-size`. */
export function extractHtmlDmgSizes(html) {
  if (typeof html !== 'string' || !html.trim()) {
    throw new SiteReleaseSyncError('site HTML is empty');
  }
  const values = [];
  for (const match of html.matchAll(DMG_SIZE_ELEMENT_RE)) {
    values.push(match[3].trim());
  }
  if (values.length === 0) {
    throw new SiteReleaseSyncError('site HTML contains no data-release-dmg-size elements');
  }
  return values;
}

/** Rewrites all `data-release-dmg-size` elements in HTML to `dmgSizeLabel`. */
export function syncHtmlDmgSize(html, dmgSizeLabel) {
  if (typeof html !== 'string' || !html.trim()) {
    throw new SiteReleaseSyncError('site HTML is empty');
  }
  if (typeof dmgSizeLabel !== 'string' || !dmgSizeLabel.trim()) {
    throw new SiteReleaseSyncError('dmgSizeLabel must be non-empty');
  }
  let count = 0;
  const updated = html.replace(DMG_SIZE_ELEMENT_RE, (_all, open, _tag, _value, close) => {
    count += 1;
    return `${open}${dmgSizeLabel}${close}`;
  });
  if (count === 0) {
    throw new SiteReleaseSyncError('site HTML contains no data-release-dmg-size elements');
  }
  return {html: updated, count};
}

/** Checks that `site/release.json` is valid and every HTML marker matches it. */
export function verifySiteReleaseSync(releaseJsonPath, htmlPath) {
  const metadata = parseReleaseMetadata(readNonEmptyText(releaseJsonPath, 'release metadata'));
  const html = readNonEmptyText(htmlPath, 'site HTML');
  const renderedSizes = extractHtmlDmgSizes(html);
  for (const rendered of renderedSizes) {
    if (rendered !== metadata.dmgSizeLabel) {
      throw new SiteReleaseSyncError(
        `site HTML DMG size "${rendered}" does not match ${metadata.dmgSizeLabel} (${metadata.dmgName})`,
      );
    }
  }
  return {metadata, count: renderedSizes.length};
}

function findDescendants(node, predicate, out = []) {
  for (const child of node.children ?? []) {
    if (predicate(child)) out.push(child);
    findDescendants(child, predicate, out);
  }
  return out;
}

function sha256File(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex');
}

/** Builds metadata from a built `appcast.xml` and notarized `.dmg` artifact. */
export function metadataFromAppcastAndDmg(appcastPath, dmgPath, downloadUrl = DEFAULT_DOWNLOAD_URL) {
  const xmlText = readNonEmptyText(appcastPath, 'release appcast');
  let dmgStat;
  try {
    dmgStat = lstatSync(dmgPath);
  } catch (error) {
    if (error?.code === 'ENOENT') {
      throw new SiteReleaseSyncError(`release DMG not found: ${dmgPath}`);
    }
    throw error;
  }
  if (!dmgStat.isFile() || dmgStat.size <= 0) {
    throw new SiteReleaseSyncError(`release DMG is missing or empty: ${dmgPath}`);
  }
  const root = parseXml(xmlText);
  const items = findDescendants(root, (node) => node.namespace === '' && node.localName === 'item');
  if (items.length !== 1) {
    throw new SiteReleaseSyncError('appcast must contain exactly one item');
  }
  const item = items[0];
  const shortVersionNodes = findDescendants(
    item,
    (node) => node.namespace === SPARKLE_NAMESPACE && node.localName === 'shortVersionString',
  );
  const version = shortVersionNodes[0]?.text?.trim() ?? '';
  if (!SEMVER_RE.test(version)) {
    throw new SiteReleaseSyncError(`invalid appcast shortVersionString: "${version}"`);
  }
  const enclosures = findDescendants(item, (node) => node.namespace === '' && node.localName === 'enclosure');
  if (enclosures.length !== 1) {
    throw new SiteReleaseSyncError('appcast item must contain exactly one enclosure');
  }
  const enclosureLength = Number(enclosures[0].attributes.get('length') ?? '');
  if (enclosureLength !== dmgStat.size) {
    throw new SiteReleaseSyncError(
      `DMG byte size (${dmgStat.size}) disagrees with appcast enclosure length (${enclosureLength})`,
    );
  }
  const expectedName = `Portavoz-${version}.dmg`;
  if (basename(dmgPath) !== expectedName) {
    throw new SiteReleaseSyncError(`DMG filename must be ${expectedName}, got ${basename(dmgPath)}`);
  }
  return parseReleaseMetadata(JSON.stringify({
    version,
    dmgName: expectedName,
    dmgBytes: dmgStat.size,
    dmgSizeLabel: formatDmgSize(dmgStat.size),
    dmgSha256: sha256File(dmgPath),
    downloadUrl,
  }));
}

/** Extracts site release metadata from a GitHub Releases API JSON payload. */
export function metadataFromGitHubRelease(rawJson, existingSha256 = null) {
  if (typeof rawJson !== 'string' || !rawJson.trim()) {
    throw new SiteReleaseSyncError('GitHub release payload is empty');
  }
  let release;
  try {
    release = JSON.parse(rawJson);
  } catch (error) {
    throw new SiteReleaseSyncError(`GitHub release payload is not valid JSON: ${error.message}`);
  }
  const tag = typeof release?.tag_name === 'string' ? release.tag_name.trim() : '';
  const version = tag.startsWith('v') ? tag.slice(1) : tag;
  if (!SEMVER_RE.test(version)) {
    throw new SiteReleaseSyncError(`invalid GitHub release tag_name: "${tag}"`);
  }
  const expectedName = `Portavoz-${version}.dmg`;
  const assets = Array.isArray(release?.assets) ? release.assets : [];
  const dmgAsset = assets.find((asset) => asset?.name === expectedName);
  if (!dmgAsset) {
    throw new SiteReleaseSyncError(`GitHub release ${tag} has no asset named ${expectedName}`);
  }
  const dmgBytes = dmgAsset.size;
  let dmgSha256 = null;
  if (typeof dmgAsset.digest === 'string' && dmgAsset.digest.startsWith('sha256:')) {
    dmgSha256 = dmgAsset.digest.slice('sha256:'.length).trim().toLowerCase();
  } else if (typeof existingSha256 === 'string' && SHA256_RE.test(existingSha256)) {
    dmgSha256 = existingSha256;
  }
  return parseReleaseMetadata(JSON.stringify({
    version,
    dmgName: expectedName,
    dmgBytes,
    dmgSizeLabel: formatDmgSize(dmgBytes),
    dmgSha256,
    downloadUrl: DEFAULT_DOWNLOAD_URL,
  }));
}

async function fetchGitHubReleaseJson(tag, repo, env = process.env) {
  const endpoint = tag === 'latest'
    ? `https://api.github.com/repos/${repo}/releases/latest`
    : `https://api.github.com/repos/${repo}/releases/tags/${encodeURIComponent(tag)}`;
  const headers = {
    Accept: 'application/vnd.github+json',
    'User-Agent': 'portavoz-sync-site-release',
  };
  const token = env.GH_TOKEN || env.GITHUB_TOKEN;
  if (token) {
    headers.Authorization = `Bearer ${token}`;
  }
  const response = await fetch(endpoint, {headers, signal: AbortSignal.timeout(15_000)});
  const body = await response.text();
  if (!response.ok) {
    throw new SiteReleaseSyncError(`GitHub release lookup failed (${response.status}) at ${endpoint}`);
  }
  if (!body.trim()) {
    throw new SiteReleaseSyncError(`GitHub release lookup returned empty body at ${endpoint}`);
  }
  return body;
}

function writeSyncedFiles(metadata, releaseJsonPath, htmlPath) {
  const html = readNonEmptyText(htmlPath, 'site HTML');
  const {html: updatedHtml, count} = syncHtmlDmgSize(html, metadata.dmgSizeLabel);
  writeFileSync(releaseJsonPath, `${JSON.stringify(metadata, null, 2)}\n`, 'utf8');
  writeFileSync(htmlPath, updatedHtml, 'utf8');
  return count;
}

function parseArgs(argv) {
  const options = {
    mode: '',
    releaseJson: '',
    html: '',
    appcast: '',
    dmg: '',
    githubTag: '',
    githubJson: '',
    repo: DEFAULT_REPOSITORY,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      if (i + 1 >= argv.length) throw new SiteReleaseSyncError(`Missing value for ${arg}`);
      i += 1;
      return argv[i];
    };
    if (arg === '--check') options.mode = 'check';
    else if (arg === '--sync') options.mode = 'sync';
    else if (arg === '--from-appcast') { options.mode = 'appcast'; options.appcast = next(); }
    else if (arg === '--dmg') options.dmg = next();
    else if (arg === '--from-github-release') { options.mode = 'github'; options.githubTag = next(); }
    else if (arg === '--from-github-json') { options.mode = 'github-json'; options.githubJson = next(); }
    else if (arg === '--repo') options.repo = next();
    else if (arg === '--release-json') options.releaseJson = next();
    else if (arg === '--html') options.html = next();
    else throw new SiteReleaseSyncError(`Unknown option: ${arg}`);
  }
  if (!options.mode) {
    throw new SiteReleaseSyncError(
      'Usage: sync_site_release.mjs (--check | --sync | --from-appcast <xml> --dmg <dmg> | --from-github-release <tag|latest> | --from-github-json <json>)',
    );
  }
  return options;
}

export async function main(argv = process.argv.slice(2), io = {stdout: process.stdout, stderr: process.stderr, cwd: process.cwd(), env: process.env}) {
  try {
    const opts = parseArgs(argv);
    const root = io.cwd ?? process.cwd();
    const releaseJsonPath = resolve(root, opts.releaseJson || RELEASE_JSON_RELATIVE);
    const htmlPath = resolve(root, opts.html || SITE_HTML_RELATIVE);

    if (opts.mode === 'check') {
      const {metadata, count} = verifySiteReleaseSync(releaseJsonPath, htmlPath);
      io.stdout.write(`✓ site release metadata OK (${metadata.dmgName}: ${metadata.dmgSizeLabel}, ${count} markers)\n`);
      return 0;
    }
    if (opts.mode === 'sync') {
      const metadata = parseReleaseMetadata(readNonEmptyText(releaseJsonPath, 'release metadata'));
      const count = writeSyncedFiles(metadata, releaseJsonPath, htmlPath);
      io.stdout.write(`Synced ${count} HTML markers to ${metadata.dmgSizeLabel} (${metadata.dmgName}).\n`);
      return 0;
    }
    if (opts.mode === 'appcast') {
      if (!opts.dmg) throw new SiteReleaseSyncError('--from-appcast requires --dmg <path>');
      const metadata = metadataFromAppcastAndDmg(resolve(root, opts.appcast), resolve(root, opts.dmg));
      const count = writeSyncedFiles(metadata, releaseJsonPath, htmlPath);
      io.stdout.write(`Synced ${metadata.dmgName} (${metadata.dmgSizeLabel}, ${count} markers).\n`);
      return 0;
    }
    if (opts.mode === 'github-json') {
      const raw = readNonEmptyText(resolve(root, opts.githubJson), 'GitHub release JSON');
      const metadata = metadataFromGitHubRelease(raw);
      const count = writeSyncedFiles(metadata, releaseJsonPath, htmlPath);
      io.stdout.write(`Synced ${metadata.dmgName} (${metadata.dmgSizeLabel}, ${count} markers).\n`);
      return 0;
    }
    if (opts.mode === 'github') {
      const raw = await fetchGitHubReleaseJson(opts.githubTag, opts.repo, io.env);
      const metadata = metadataFromGitHubRelease(raw);
      const count = writeSyncedFiles(metadata, releaseJsonPath, htmlPath);
      io.stdout.write(`Synced ${metadata.dmgName} (${metadata.dmgSizeLabel}, ${count} markers).\n`);
      return 0;
    }
    throw new SiteReleaseSyncError(`Unsupported mode: ${opts.mode}`);
  } catch (error) {
    io.stderr.write(`✗ ${error?.message ?? error}\n`);
    return error instanceof SiteReleaseSyncError ? 1 : 2;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exitCode = await main();
}
