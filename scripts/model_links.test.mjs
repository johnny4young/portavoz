import assert from 'node:assert/strict';
import test from 'node:test';
import {catalogSource, checkLink, checkLinks, modelLinks} from './model_links.mjs';

const BASE = `https://huggingface.co/org/model/resolve/${'a'.repeat(40)}`;
const HASH = 'b'.repeat(64);
const model = artifacts => `resolveBase: URL(\n string:\n "${BASE}"\n)!,\nartifacts: [${artifacts}]`;

const answer = (status, url = BASE) => async () => ({status, ok: status === 200, url});
const check = fetch => checkLink(BASE, {fetch, wait: async () => {}});

test('reads both artifact shapes, constants, and skips commented entries', () => {
  assert.deepEqual(modelLinks(`static let folder = "vad.mlmodelc"\n${model(`
    ModelArtifact(path: "config.json", sha256: "${HASH}", sizeBytes: 1),
    // ModelArtifact(path: "old.json", sha256: "${HASH}", sizeBytes: 1),
    ModelArtifact(
      path: "\\(folder)/weight.bin",
      sha256: "${HASH}", sizeBytes: 1),
    artifact(
      "vocab.json",
      "${HASH}", 2)`)}`), [`${BASE}/config.json`, `${BASE}/vad.mlmodelc/weight.bin`, `${BASE}/vocab.json`]);
});

test('fails when it finds no links or cannot read an entry', () => {
  const entry = `ModelArtifact(path: "config.json", sha256: "${HASH}", sizeBytes: 1)`;
  assert.throws(() => modelLinks(''), /No pinned model links/);
  assert.throws(() => modelLinks(entry), /No pinned base/);
  assert.throws(() => modelLinks(model(`${entry}, ModelArtifact(path: name, sha256: "${HASH}")`)), /Unread catalog/);
  assert.throws(() => modelLinks(model(entry) + model('')), /Unread catalog/);
  assert.throws(() => modelLinks(`${model(entry)} resolveBase: URL(string: other)`), /Unread catalog/);
  assert.throws(() => modelLinks(model(`artifact("\\(gone)/a", "${HASH}")`)), /Unknown constant gone/);
});

test('reads the shipped catalog', () => {
  assert.ok(modelLinks(catalogSource()).every(link => /^https:\/\/huggingface\.co\/[^\\]+$/.test(link)));
});

test('tells a missing file from a rate limit, a server error and a network error', async () => {
  assert.equal((await check(answer(200))).state, 'ok');
  for (const status of [401, 403, 404, 410, 451]) assert.equal((await check(answer(status))).state, 'missing');
  assert.equal((await check(answer(200, 'https://huggingface.co/login?next=x'))).state, 'missing');
  for (const status of [408, 429, 503]) assert.equal((await check(answer(status))).state, 'unknown');
  const offline = async () => { throw new TypeError('fetch failed', {cause: {code: 'ENOTFOUND'}}); };
  assert.deepEqual(await check(offline), {url: BASE, state: 'unknown', reason: 'ENOTFOUND'});
});

test('sends HEAD only and recovers from a passing rate limit', async () => {
  const methods = [];
  const result = await check(async (url, {method}) => {
    methods.push(method);
    return answer(methods.length === 1 ? 429 : 200)();
  });
  assert.equal(result.state, 'ok');
  assert.deepEqual(methods, ['HEAD', 'HEAD']);
});

test('reports every failure and lets a missing file decide the exit code', async () => {
  const run = statuses => checkLinks(Object.keys(statuses), {
    fetch: async url => answer(statuses[url], 'https://cdn.example/x')(), wait: async () => {},
  });
  assert.equal((await run({a: 200, b: 200})).exitCode, 0);
  assert.equal((await run({a: 200, b: 429})).exitCode, 2);
  const mixed = await run({a: 404, b: 429, c: 200});
  assert.equal(mixed.exitCode, 1);
  assert.equal(mixed.report, '::error::Could not check (HTTP 429): b\n::error::Missing (HTTP 404): a\n'
    + '3 pinned model links: 1 ok, 1 missing, 1 not checked.');
});
