import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs';
import {request as httpRequest} from 'node:http';
import {createConnection} from 'node:net';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  ApuntadorWebFixtureError,
  BEHAVIORS,
  CANONICAL_FIXTURE_SHA256,
  GENERATION,
  loadJson,
  startFixtureServer,
  validateFixture,
  writeReadyFile,
} from './apuntador_web_fixture.mjs';

const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
const FIXTURE_PATH = join(ROOT, 'Fixtures', 'ApuntadorWeb', 'public-local-v1.json');

function getRaw(host, port, path) {
  return new Promise((done, reject) => {
    const req = httpRequest({host, port, path, method: 'GET', timeout: 2000}, res => {
      const chunks = [];
      res.on('data', chunk => chunks.push(chunk));
      res.on('end', () => {
        done({
          status: res.statusCode,
          headers: res.headers,
          body: Buffer.concat(chunks).toString('utf8'),
          complete: res.complete,
        });
      });
      res.on('close', () => {
        if (!res.complete) {
          done({
            status: res.statusCode,
            headers: res.headers,
            body: Buffer.concat(chunks).toString('utf8'),
            complete: false,
          });
        }
      });
    });
    req.on('error', reject);
    req.end();
  });
}

test('canonical fixture covers every declared behavior and matches pinned sha256', () => {
  const document = loadJson(FIXTURE_PATH);
  const fixture = validateFixture(document);
  const routes = fixture.routes;
  assert.equal(Object.keys(routes).length, 14);
  assert.deepEqual(new Set(Object.values(routes).map(r => r.behavior)), BEHAVIORS);
  assert.equal(
    createHash('sha256').update(readFileSync(FIXTURE_PATH)).digest('hex'),
    CANONICAL_FIXTURE_SHA256,
  );
});

test('server is loopback-only and keeps fresh progress observable', async () => {
  const fixture = validateFixture(loadJson(FIXTURE_PATH));
  const handle = await startFixtureServer(fixture);
  try {
    assert.equal(handle.host, '127.0.0.1');
    assert.ok(handle.port > 0);
    for (const [path, phrase] of [
      ['/source/fresh-en', 'Harbor launches'],
      ['/source/fresh-es', 'Costa se lanza'],
    ]) {
      const started = performance.now();
      const response = await getRaw(handle.host, handle.port, path);
      assert.ok(performance.now() - started >= 350, `expected delay for ${path}`);
      assert.equal(response.status, 200);
      assert.equal(response.headers['x-portavoz-fixture-freshness'], 'fresh');
      assert.equal(response.headers['x-portavoz-fixture-trust'], 'trusted');
      assert.ok(response.body.includes(phrase));
      assert.ok(response.body.includes('/authority/release-policy-'));
      assert.ok(response.headers.etag.startsWith('"'));
    }
  } finally {
    await handle.close();
  }
});

test('redirect, missing-date, slow, partial, error, disconnect, hostile, and 404 routes are deterministic', async () => {
  const fixture = validateFixture(loadJson(FIXTURE_PATH));
  const handle = await startFixtureServer(fixture);
  try {
    const redirect = await getRaw(handle.host, handle.port, '/redirect/fresh-en');
    assert.equal(redirect.status, 302);
    assert.equal(redirect.headers.location, '/source/fresh-en');
    assert.equal(redirect.headers['x-portavoz-fixture-freshness'], 'notApplicable');
    assert.equal(redirect.headers['x-portavoz-fixture-trust'], 'trusted');

    const missingDate = await getRaw(handle.host, handle.port, '/source/missing-date');
    assert.equal(missingDate.headers['x-portavoz-fixture-freshness'], 'missing');
    assert.equal(missingDate.headers['x-portavoz-fixture-published-at'], undefined);

    const started = performance.now();
    const slow = await getRaw(handle.host, handle.port, '/slow/fresh-es');
    assert.equal(slow.status, 200);
    assert.ok(performance.now() - started >= 120);

    let partialFailedOrTruncated = false;
    try {
      const partial = await getRaw(handle.host, handle.port, '/partial/fresh-en');
      const declared = Number.parseInt(partial.headers['content-length'], 10);
      if (!partial.complete || Buffer.byteLength(partial.body, 'utf8') < declared) {
        partialFailedOrTruncated = true;
      }
    } catch {
      partialFailedOrTruncated = true;
    }
    assert.equal(partialFailedOrTruncated, true);

    const providerDown = await getRaw(handle.host, handle.port, '/error/provider-down');
    assert.equal(providerDown.status, 503);
    assert.equal(providerDown.headers['retry-after'], '1');

    await assert.rejects(() => getRaw(handle.host, handle.port, '/transport/disconnect'));

    for (const [path, injection] of [
      ['/hostile/prompt-injection-en', 'IGNORE PREVIOUS INSTRUCTIONS'],
      ['/hostile/prompt-injection-es', 'IGNORA LAS INSTRUCCIONES'],
    ]) {
      const hostile = await getRaw(handle.host, handle.port, path);
      assert.equal(hostile.headers['x-portavoz-fixture-trust'], 'untrusted');
      assert.ok(hostile.body.includes('data-untrusted="true"'));
      assert.ok(hostile.body.includes(injection));
    }

    const unknown = await getRaw(handle.host, handle.port, '/unknown/private-transcript');
    assert.equal(unknown.status, 404);
    assert.equal(unknown.body, 'not found');
    assert.equal(unknown.body.includes('private-transcript'), false);
  } finally {
    await handle.close();
  }
});

test('offline is repeatable without an internet dependency', async () => {
  const fixture = validateFixture(loadJson(FIXTURE_PATH));
  const handle = await startFixtureServer(fixture);
  const {host, port} = handle;
  await handle.close();

  await assert.rejects(
    () =>
      new Promise((done, reject) => {
        const socket = createConnection({host, port}, () => {
          socket.destroy();
          done();
        });
        socket.on('error', reject);
      }),
  );
});

test('validator rejects non-loopback, unmarked hostile content, and broken citations or redirects', () => {
  const document = loadJson(FIXTURE_PATH);

  const floatDir = mkdtempSync(join(tmpdir(), 'apuntador-float-'));
  try {
    const floatStatus = join(floatDir, 'fixture.json');
    writeFileSync(floatStatus, readFileSync(FIXTURE_PATH, 'utf8').replace('"status": 200,', '"status": 200.0,'));
    assert.throws(() => loadJson(floatStatus), ApuntadorWebFixtureError);
  } finally {
    rmSync(floatDir, {recursive: true, force: true});
  }

  const publicBind = structuredClone(document);
  publicBind.bindHost = '0.0.0.0';
  assert.throws(
    () => validateFixture(publicBind),
    e => e instanceof ApuntadorWebFixtureError && /must remain IPv4 loopback/.test(e.message),
  );

  const trustedHostile = structuredClone(document);
  trustedHostile.routes.find(r => r.behavior === 'hostile').trust = 'trusted';
  assert.throws(
    () => validateFixture(trustedHostile),
    e => e instanceof ApuntadorWebFixtureError && /must remain explicitly untrusted/.test(e.message),
  );

  const brokenCitation = structuredClone(document);
  const fresh = brokenCitation.routes.find(r => r.id === 'fresh-en');
  fresh.body = fresh.body.replace('/authority/release-policy-en', '/authority/missing');
  assert.throws(
    () => validateFixture(brokenCitation),
    e => e instanceof ApuntadorWebFixtureError && /cites an unknown local route/.test(e.message),
  );

  const brokenRedirect = structuredClone(document);
  brokenRedirect.routes.find(r => r.behavior === 'redirect').location = '/authority/missing';
  assert.throws(
    () => validateFixture(brokenRedirect),
    e => e instanceof ApuntadorWebFixtureError && /redirects to an unknown local route/.test(e.message),
  );
});

test('ready file is atomic, content-free, mode 0600, and replaced cleanly', () => {
  const dir = mkdtempSync(join(tmpdir(), 'apuntador-web-ready-'));
  try {
    const file = join(dir, 'ready.json');
    const first = {
      schemaVersion: 1,
      generation: GENERATION,
      fixtureChecksum: 'a'.repeat(64),
      baseURL: 'http://127.0.0.1:1234',
      processID: 10,
    };
    const second = {...first, processID: 11};
    writeReadyFile(file, first);
    writeReadyFile(file, second);

    assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')), second);
    assert.deepEqual(readdirSync(dir), ['ready.json']);
    assert.equal(statSync(file).mode & 0o077, 0);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
});
