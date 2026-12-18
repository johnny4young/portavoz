#!/usr/bin/env node
// Generate site/rss.xml (RSS 2.0) from CHANGELOG.md release sections.
// Zero dependencies. Fails non-zero without writing if 0 releases are found.

import {readFileSync, writeFileSync} from 'node:fs';
import {dirname, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = resolve(SCRIPT_DIR, '..');
const DEFAULT_CHANGELOG = resolve(REPO_ROOT, 'CHANGELOG.md');
const DEFAULT_OUTPUT = resolve(REPO_ROOT, 'site', 'rss.xml');

const SITE_URL = 'https://portavoz.app/';
const FEED_URL = 'https://portavoz.app/rss.xml';
const RELEASES_BASE_URL = 'https://github.com/johnny4young/portavoz/releases/tag/v';

const RELEASE_HEADING_RE = /^## (\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)\s+[—–-]\s+(.+?)\s*$/;
const MONTH_NAMES = new Map([
  ['january', 0],
  ['february', 1],
  ['march', 2],
  ['april', 3],
  ['may', 4],
  ['june', 5],
  ['july', 6],
  ['august', 7],
  ['september', 8],
  ['october', 9],
  ['november', 10],
  ['december', 11],
]);

export function escapeXml(text) {
  return String(text)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
}

function escapeHtml(text) {
  return String(text)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
}

function renderInlineHtml(text) {
  let escaped = escapeHtml(text);
  escaped = escaped.replace(/\*\*([^\n]+?)\*\*/g, '<strong>$1</strong>');
  escaped = escaped.replace(/`([^\n]+?)`/g, '<code>$1</code>');
  return escaped;
}

export function parseReleaseDateToRfc822(rawDate) {
  const trimmed = String(rawDate).trim();
  let year;
  let monthIndex;
  let day;

  const namedMatch = /^([A-Za-z]+)\s+(\d{1,2}),\s*(\d{4})$/.exec(trimmed);
  if (namedMatch) {
    const month = MONTH_NAMES.get(namedMatch[1].toLowerCase());
    if (month === undefined) {
      throw new Error(`Unrecognized month in release date: "${trimmed}"`);
    }
    monthIndex = month;
    day = Number(namedMatch[2]);
    year = Number(namedMatch[3]);
  } else {
    const isoMatch = /^(\d{4})-(\d{2})-(\d{2})$/.exec(trimmed);
    if (!isoMatch) {
      throw new Error(`Unsupported release date format: "${trimmed}"`);
    }
    year = Number(isoMatch[1]);
    monthIndex = Number(isoMatch[2]) - 1;
    day = Number(isoMatch[3]);
  }

  const date = new Date(Date.UTC(year, monthIndex, day, 0, 0, 0));
  if (
    Number.isNaN(date.getTime()) ||
    date.getUTCFullYear() !== year ||
    date.getUTCMonth() !== monthIndex ||
    date.getUTCDate() !== day
  ) {
    throw new Error(`Invalid calendar date: "${trimmed}"`);
  }

  return date.toUTCString();
}

function renderBodyHtml(lines) {
  const blocks = [];
  let inList = false;

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (line.startsWith('- ')) {
      if (!inList) {
        blocks.push('<ul>');
        inList = true;
      }
      blocks.push(`<li>${renderInlineHtml(line.slice(2))}</li>`);
      continue;
    }
    if (inList) {
      blocks.push('</ul>');
      inList = false;
    }
    if (line) {
      blocks.push(`<p>${renderInlineHtml(line)}</p>`);
    }
  }

  if (inList) {
    blocks.push('</ul>');
  }

  return blocks.join('\n');
}

function extractSubtitle(lines) {
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;
    const boldLine = /^\*\*([^*]+)\*\*$/.exec(line);
    return boldLine ? boldLine[1].trim() : null;
  }
  return null;
}

export function parseReleases(changelogText) {
  const lines = changelogText.replace(/\r\n/g, '\n').split('\n');
  const releases = [];

  for (let i = 0; i < lines.length; i += 1) {
    const match = RELEASE_HEADING_RE.exec(lines[i]);
    if (!match) continue;

    const version = match[1];
    const pubDate = parseReleaseDateToRfc822(match[2]);
    const bodyLines = [];
    for (let j = i + 1; j < lines.length; j += 1) {
      if (lines[j].startsWith('## ')) break;
      bodyLines.push(lines[j]);
    }

    const descriptionHtml = renderBodyHtml(bodyLines);
    if (!descriptionHtml) {
      throw new Error(`Release ${version} has an empty changelog section`);
    }

    const subtitle = extractSubtitle(bodyLines);
    const title = subtitle ? `Portavoz ${version} — ${subtitle}` : `Portavoz ${version}`;
    const link = `${RELEASES_BASE_URL}${version}`;

    releases.push({version, title, link, pubDate, descriptionHtml});
  }

  if (releases.length === 0) {
    throw new Error('No release entries found in changelog');
  }

  return releases;
}

export function buildRss(changelogText) {
  const releases = parseReleases(changelogText);
  const lastBuildDate = releases[0].pubDate;

  const itemsXml = releases
    .map(
      release => `    <item>
      <title>${escapeXml(release.title)}</title>
      <link>${escapeXml(release.link)}</link>
      <guid isPermaLink="true">${escapeXml(release.link)}</guid>
      <pubDate>${escapeXml(release.pubDate)}</pubDate>
      <description>${escapeXml(release.descriptionHtml)}</description>
    </item>`,
    )
    .join('\n');

  return `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">
  <channel>
    <title>Portavoz Releases</title>
    <link>${SITE_URL}</link>
    <description>Release notes for Portavoz, the local-first meeting assistant for Mac.</description>
    <language>en</language>
    <lastBuildDate>${escapeXml(lastBuildDate)}</lastBuildDate>
    <atom:link href="${FEED_URL}" rel="self" type="application/rss+xml"/>
${itemsXml}
  </channel>
</rss>
`;
}

function parseArgs(argv) {
  let changelogPath = DEFAULT_CHANGELOG;
  let outputPath = DEFAULT_OUTPUT;
  const positional = [];

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--changelog' || arg === '--input') {
      if (i + 1 >= argv.length) throw new Error(`Missing value for ${arg}`);
      changelogPath = resolve(argv[++i]);
    } else if (arg.startsWith('--changelog=')) {
      changelogPath = resolve(arg.slice('--changelog='.length));
    } else if (arg.startsWith('--input=')) {
      changelogPath = resolve(arg.slice('--input='.length));
    } else if (arg === '--output') {
      if (i + 1 >= argv.length) throw new Error(`Missing value for ${arg}`);
      outputPath = resolve(argv[++i]);
    } else if (arg.startsWith('--output=')) {
      outputPath = resolve(arg.slice('--output='.length));
    } else if (arg.startsWith('-')) {
      throw new Error(`Unknown option: ${arg}`);
    } else {
      positional.push(arg);
    }
  }

  if (positional.length > 2) {
    throw new Error(`Unexpected arguments: ${positional.slice(2).join(' ')}`);
  }
  if (positional[0]) changelogPath = resolve(positional[0]);
  if (positional[1]) outputPath = resolve(positional[1]);

  return {changelogPath, outputPath};
}

export function main(argv = process.argv.slice(2)) {
  try {
    const {changelogPath, outputPath} = parseArgs(argv);
    const changelogText = readFileSync(changelogPath, 'utf8');
    const xml = buildRss(changelogText);
    writeFileSync(outputPath, xml, 'utf8');
    return 0;
  } catch (error) {
    process.stderr.write(`generate-rss: ${error instanceof Error ? error.message : String(error)}\n`);
    return 1;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exit(main());
}
