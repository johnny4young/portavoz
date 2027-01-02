#!/usr/bin/env node
// Checks that every pinned model file in Sources/ModelStoreKit still downloads. HEAD requests only.
// Exit 1: a file is gone, or the catalog could not be read. Exit 2: Hugging Face could not answer for some.
import {readdirSync, readFileSync} from 'node:fs';

const CATALOG = new URL('../Sources/ModelStoreKit/', import.meta.url);
const ATTEMPTS = 3;
const CONCURRENCY = 12;

export function catalogSource(directory = CATALOG) {
  return readdirSync(directory).filter(name => name.endsWith('.swift')).sort()
    .map(name => readFileSync(new URL(name, directory), 'utf8')).join('\n');
}

/** Every artifact is a path literal followed by its SHA-256, after the `resolve/<commit>` base of its model. */
export function modelLinks(swift) {
  const source = swift.replace(/^\s*\/\/.*$/gm, '');
  const constants = new Map([...source.matchAll(/\blet (\w+)(?:: String)? =\s*"([^"\\]*)"/g)].map(m => [m[1], m[2]]));
  const links = [];
  const unused = new Set();
  let base = null;
  for (const [, nextBase, path] of source.matchAll(
    /"(https:\/\/[^"\s]+\/resolve\/[0-9a-f]{40}[^"\s]*)"|"([^"\n]+)",\s*(?:sha256:\s*)?"[0-9a-f]{64}"/g)) {
    if (nextBase) {
      base = nextBase;
      unused.add(base);
      continue;
    }
    if (!base) throw new Error(`No pinned base before ${path}`);
    unused.delete(base);
    links.push(`${base}/${path.replace(/\\\((\w+)\)/g, (_, name) => {
      if (!constants.has(name)) throw new Error(`Unknown constant ${name} in ${path}`);
      return constants.get(name);
    })}`);
  }
  // A shape this pattern misses must fail here instead of leaving a file unchecked.
  const models = source.match(/\bresolveBase: URL\(/g)?.length ?? 0;
  const bases = source.match(/"https:\/\/[^"\s]+\/resolve\/[0-9a-f]{40}[^"\s]*"/g)?.length ?? 0;
  const hashes = source.match(/"[0-9a-f]{64}"/g)?.length ?? 0;
  if (links.length === 0) throw new Error('No pinned model links found');
  if (models !== bases || hashes !== links.length || unused.size > 0) {
    throw new Error(`Unread catalog entries: ${models} models, ${bases} pinned bases, ${hashes} hashes, ${links.length} links`);
  }
  return links;
}

/** `missing` is an answer about the file; `unknown` is a rate limit, a server error or no answer. */
export async function checkLink(url, {fetch = globalThis.fetch, wait = ms => new Promise(done => setTimeout(done, ms))} = {}) {
  let reason;
  for (let attempt = 1; attempt <= ATTEMPTS; attempt += 1) {
    if (attempt > 1) await wait(2000 * (attempt - 1));
    try {
      const response = await fetch(url, {method: 'HEAD', signal: AbortSignal.timeout(10_000)});
      reason = `HTTP ${response.status}`;
      if (response.ok) {
        const login = /^\/login\b/.test(new URL(response.url).pathname);
        return login ? {url, state: 'missing', reason: 'redirects to login'} : {url, state: 'ok', reason};
      }
      if (![408, 429].includes(response.status) && response.status < 500) return {url, state: 'missing', reason};
    } catch (error) {
      reason = error.cause?.code ?? error.name;
    }
  }
  return {url, state: 'unknown', reason};
}

export async function checkLinks(urls, options) {
  const queue = [...urls];
  const results = [];
  await Promise.all(Array.from({length: CONCURRENCY}, async () => {
    while (queue.length > 0) results.push(await checkLink(queue.shift(), options));
  }));
  const failures = results.filter(({state}) => state !== 'ok')
    .map(({url, state, reason}) => `::error::${state === 'missing' ? 'Missing' : 'Could not check'} (${reason}): ${url}`).sort();
  const count = state => results.filter(result => result.state === state).length;
  return {
    exitCode: count('missing') > 0 ? 1 : count('unknown') > 0 ? 2 : 0,
    report: [...failures, `${results.length} pinned model links: ${count('ok')} ok, ${count('missing')} missing, ${count('unknown')} not checked.`].join('\n'),
  };
}

if (import.meta.main) {
  const {exitCode, report} = await checkLinks(modelLinks(catalogSource()));
  console.log(report);
  process.exitCode = exitCode;
}
