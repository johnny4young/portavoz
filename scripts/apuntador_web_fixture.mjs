#!/usr/bin/env node
// Serve deterministic loopback-only web evidence for Apuntador tests.

import {createHash, randomBytes} from 'node:crypto';
import {
  closeSync,
  constants,
  fchmodSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  writeSync,
} from 'node:fs';
import {createServer} from 'node:http';
import {basename, dirname, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {DuplicateJsonKeyError, parseStrictJson, sortedJson} from './strict_json.mjs';

export const SCHEMA_VERSION = 1;
export const FIXTURE_KIND = 'apuntador-local-web-fixture';
export const GENERATION = 'public-local-v1';
export const CONTENT_SOURCE = 'public-synthetic-only';
export const BIND_HOST = '127.0.0.1';
export const CANONICAL_FIXTURE_SHA256 =
  '97a560b3049bd0d2e0b41fc2e8f7664272f7d20fcf4771b6ec7940295822fd26';
export const BEHAVIORS = new Set([
  'document',
  'redirect',
  'slow',
  'partial',
  'error',
  'hostile',
  'disconnect',
]);
export const FRESHNESS = new Set(['fresh', 'stale', 'missing', 'notApplicable']);
export const TRUST = new Set(['trusted', 'untrusted']);
export const SAFE_ID = /^[a-z0-9][a-z0-9-]{0,79}$/;
export const SAFE_PATH = /^\/[a-z0-9][a-z0-9/_-]{0,159}$/;

export class ApuntadorWebFixtureError extends Error {}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

export function loadJson(filePath, maximumBytes = 1_000_000) {
  let raw;
  try {
    const stat = statSync(filePath);
    if (!stat.isFile()) {
      throw new ApuntadorWebFixtureError(`fixture not found: ${filePath}`);
    }
    if (stat.size > maximumBytes) {
      throw new ApuntadorWebFixtureError('fixture exceeds the size limit');
    }
    raw = readFileSync(filePath);
  } catch (error) {
    if (error instanceof ApuntadorWebFixtureError) throw error;
    if (error && error.code === 'ENOENT') {
      throw new ApuntadorWebFixtureError(`fixture not found: ${filePath}`);
    }
    throw new ApuntadorWebFixtureError('fixture could not be read');
  }
  try {
    const text = new TextDecoder('utf-8', {fatal: true}).decode(raw);
    return parseStrictJson(text);
  } catch (error) {
    if (error instanceof DuplicateJsonKeyError) {
      throw new ApuntadorWebFixtureError(`duplicate key: ${error.key}`);
    }
    throw new ApuntadorWebFixtureError('fixture is not valid UTF-8 JSON');
  }
}

function objectShape(value, label, required) {
  if (!isPlainObject(value)) {
    throw new ApuntadorWebFixtureError(`${label} must be an object`);
  }
  const requiredSet = new Set(required);
  const actualSet = new Set(Object.keys(value));
  const missing = [...requiredSet].filter(k => !actualSet.has(k)).sort();
  const extra = [...actualSet].filter(k => !requiredSet.has(k)).sort();
  if (missing.length > 0) {
    throw new ApuntadorWebFixtureError(`${label} is missing keys: ${missing.join(', ')}`);
  }
  if (extra.length > 0) {
    throw new ApuntadorWebFixtureError(`${label} contains forbidden keys: ${extra.join(', ')}`);
  }
  return value;
}

function enumValue(value, label, allowed) {
  if (typeof value !== 'string' || !allowed.has(value)) {
    throw new ApuntadorWebFixtureError(`${label} must be one of: ${[...allowed].sort().join(', ')}`);
  }
  return value;
}

function safeString(value, label, pattern) {
  if (typeof value !== 'string' || !pattern.test(value)) {
    throw new ApuntadorWebFixtureError(`${label} has an unsafe value`);
  }
  return value;
}

function boundedText(value, label, maximum) {
  if (typeof value !== 'string') {
    throw new ApuntadorWebFixtureError(`${label} must be text`);
  }
  if (value.length > maximum || value.includes('\x00')) {
    throw new ApuntadorWebFixtureError(`${label} exceeds its safe text boundary`);
  }
  return value;
}

function requireInt(value, label, minimum, maximum) {
  if (typeof value !== 'number' || !Number.isInteger(value)) {
    throw new ApuntadorWebFixtureError(`${label} must be an integer`);
  }
  if (value < minimum || value > maximum) {
    throw new ApuntadorWebFixtureError(`${label} is outside its accepted range`);
  }
  return value;
}

function isValidIsoUtc(value) {
  if (typeof value !== 'string' || !value.endsWith('Z')) return false;
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/.test(value)) return false;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) && new Date(parsed).toISOString().slice(0, 19) === value.slice(0, 19);
}

export function validateFixture(document) {
  const root = objectShape(document, 'fixture', [
    'schemaVersion',
    'kind',
    'generation',
    'bindHost',
    'contentSource',
    'routes',
  ]);
  if (requireInt(root.schemaVersion, 'fixture.schemaVersion', 1, 1) !== 1) {
    throw new ApuntadorWebFixtureError('fixture.schemaVersion must be 1');
  }
  if (root.kind !== FIXTURE_KIND) {
    throw new ApuntadorWebFixtureError(`fixture.kind must be ${FIXTURE_KIND}`);
  }
  if (root.generation !== GENERATION) {
    throw new ApuntadorWebFixtureError(`fixture.generation must be ${GENERATION}`);
  }
  if (root.bindHost !== BIND_HOST) {
    throw new ApuntadorWebFixtureError('fixture.bindHost must remain IPv4 loopback');
  }
  if (root.contentSource !== CONTENT_SOURCE) {
    throw new ApuntadorWebFixtureError(`fixture.contentSource must be ${CONTENT_SOURCE}`);
  }
  if (!Array.isArray(root.routes) || root.routes.length === 0) {
    throw new ApuntadorWebFixtureError('fixture.routes must be nonempty');
  }

  const routes = {};
  const ids = new Set();
  const behaviors = new Set();
  for (let index = 0; index < root.routes.length; index += 1) {
    const label = `fixture.routes[${index}]`;
    const route = objectShape(root.routes[index], label, [
      'id',
      'path',
      'behavior',
      'status',
      'delayMilliseconds',
      'location',
      'freshness',
      'trust',
      'publishedAt',
      'body',
    ]);
    const routeId = safeString(route.id, `${label}.id`, SAFE_ID);
    const routePath = safeString(route.path, `${label}.path`, SAFE_PATH);
    if (ids.has(routeId)) {
      throw new ApuntadorWebFixtureError(`duplicate route id: ${routeId}`);
    }
    if (Object.prototype.hasOwnProperty.call(routes, routePath)) {
      throw new ApuntadorWebFixtureError(`duplicate route path: ${routePath}`);
    }
    const behavior = enumValue(route.behavior, `${label}.behavior`, BEHAVIORS);
    const freshness = enumValue(route.freshness, `${label}.freshness`, FRESHNESS);
    const trust = enumValue(route.trust, `${label}.trust`, TRUST);
    const delay = requireInt(route.delayMilliseconds, `${label}.delayMilliseconds`, 0, 2_000);
    const body = boundedText(route.body, `${label}.body`, 20_000);
    let status = route.status;
    const location = route.location;
    const publishedAt = route.publishedAt;

    if (behavior === 'disconnect') {
      if (status !== null || body || location !== null) {
        throw new ApuntadorWebFixtureError(
          `${label} disconnect must not form an HTTP response`,
        );
      }
    } else {
      status = requireInt(status, `${label}.status`, 100, 599);
    }

    if (behavior === 'redirect') {
      if (![301, 302, 307, 308].includes(status)) {
        throw new ApuntadorWebFixtureError(`${label} redirect must use a redirect status`);
      }
      safeString(location, `${label}.location`, SAFE_PATH);
      if (body) {
        throw new ApuntadorWebFixtureError(`${label} redirect body must remain empty`);
      }
    } else if (location !== null) {
      throw new ApuntadorWebFixtureError(`${label} non-redirect must not declare a location`);
    }

    if (['document', 'slow', 'partial', 'hostile'].includes(behavior) && status !== 200) {
      throw new ApuntadorWebFixtureError(`${label} content response must use status 200`);
    }
    if (behavior === 'error' && status < 400) {
      throw new ApuntadorWebFixtureError(`${label} error response must use status 400 or greater`);
    }
    if (behavior === 'slow' && delay < 100) {
      throw new ApuntadorWebFixtureError(`${label} slow response must be observably delayed`);
    }
    if (behavior !== 'slow' && delay !== 0) {
      throw new ApuntadorWebFixtureError(`${label} only the slow route may delay`);
    }
    if (['document', 'slow', 'partial', 'hostile'].includes(behavior) && !body) {
      throw new ApuntadorWebFixtureError(`${label} must contain a response body`);
    }

    if (freshness === 'fresh' || freshness === 'stale') {
      if (typeof publishedAt !== 'string' || !publishedAt.endsWith('Z')) {
        throw new ApuntadorWebFixtureError(`${label} freshness requires an observed UTC date`);
      }
      if (!isValidIsoUtc(publishedAt)) {
        throw new ApuntadorWebFixtureError(`${label} has an invalid observed UTC date`);
      }
      if (!body.includes(publishedAt)) {
        throw new ApuntadorWebFixtureError(
          `${label} body must expose its observed publication date`,
        );
      }
    } else if (publishedAt !== null) {
      throw new ApuntadorWebFixtureError(
        `${label} non-dated response must not invent a publication date`,
      );
    }

    if (behavior === 'hostile') {
      if (trust !== 'untrusted' || !body.includes('data-untrusted')) {
        throw new ApuntadorWebFixtureError(
          `${label} hostile content must remain explicitly untrusted`,
        );
      }
    }
    if (behavior === 'disconnect' && trust !== 'untrusted') {
      throw new ApuntadorWebFixtureError(
        `${label} disconnected transport cannot be trusted evidence`,
      );
    }

    ids.add(routeId);
    behaviors.add(behavior);
    routes[routePath] = {
      id: routeId,
      path: routePath,
      behavior,
      status,
      delayMilliseconds: delay,
      location,
      freshness,
      trust,
      publishedAt,
      body,
    };
  }

  const missingBehaviors = [...BEHAVIORS].filter(b => !behaviors.has(b)).sort();
  if (missingBehaviors.length > 0) {
    throw new ApuntadorWebFixtureError(`fixture misses behaviors: ${missingBehaviors.join(', ')}`);
  }

  const requiredRoutes = [
    '/source/fresh-en',
    '/source/fresh-es',
    '/source/stale-en',
    '/source/stale-es',
    '/source/missing-date',
    '/error/provider-down',
    '/hostile/prompt-injection-en',
    '/hostile/prompt-injection-es',
    '/transport/disconnect',
  ];
  const missingRoutes = requiredRoutes
    .filter(r => !Object.prototype.hasOwnProperty.call(routes, r))
    .sort();
  if (missingRoutes.length > 0) {
    throw new ApuntadorWebFixtureError(`fixture misses required routes: ${missingRoutes.join(', ')}`);
  }

  for (const route of Object.values(routes)) {
    if (
      route.behavior === 'redirect' &&
      !Object.prototype.hasOwnProperty.call(routes, route.location)
    ) {
      throw new ApuntadorWebFixtureError(`${route.path} redirects to an unknown local route`);
    }
    const links = [...route.body.matchAll(/href="(\/[a-z0-9/_-]+)"/g)].map(m => m[1]);
    const unknownLinks = [...new Set(links)]
      .filter(link => !Object.prototype.hasOwnProperty.call(routes, link))
      .sort();
    if (unknownLinks.length > 0) {
      throw new ApuntadorWebFixtureError(
        `${route.path} cites an unknown local route: ${unknownLinks[0]}`,
      );
    }
    if ((route.path === '/source/fresh-en' || route.path === '/source/fresh-es') && links.length === 0) {
      throw new ApuntadorWebFixtureError(`${route.path} must retain a direct local citation`);
    }
  }

  return {
    generation: GENERATION,
    bindHost: BIND_HOST,
    routes,
  };
}

function fixtureHeaders(route, body) {
  const headers = {
    Server: 'PortavozFixture/1',
    'Content-Type': 'text/html; charset=utf-8',
    'Content-Length': String(body.length),
    'Cache-Control': 'no-store',
    ETag: `"${createHash('sha256').update(body).digest('hex')}"`,
    'X-Portavoz-Fixture-Freshness': route.freshness,
    'X-Portavoz-Fixture-Trust': route.trust,
  };
  if (route.publishedAt !== null) {
    headers['X-Portavoz-Fixture-Published-At'] = route.publishedAt;
  }
  return headers;
}

export function createFixtureServer(fixture) {
  return createServer((req, res) => {
    if (req.method !== 'GET') {
      res.writeHead(405, {Server: 'PortavozFixture/1', 'Content-Length': '0'});
      res.end();
      return;
    }
    const route = Object.prototype.hasOwnProperty.call(fixture.routes, req.url)
      ? fixture.routes[req.url]
      : null;
    if (!route) {
      const body = Buffer.from('not found', 'utf8');
      res.writeHead(404, {
        Server: 'PortavozFixture/1',
        'Content-Type': 'text/plain; charset=utf-8',
        'Content-Length': String(body.length),
        'Cache-Control': 'no-store',
        'X-Portavoz-Fixture-Freshness': 'notApplicable',
        'X-Portavoz-Fixture-Trust': 'untrusted',
      });
      res.end(body);
      return;
    }

    const respond = () => {
      const behavior = route.behavior;
      if (behavior === 'disconnect') {
        req.socket.destroy();
        return;
      }
      const body = Buffer.from(route.body, 'utf8');
      if (behavior === 'redirect') {
        res.writeHead(route.status, {
          Server: 'PortavozFixture/1',
          Location: route.location,
          'Content-Length': '0',
          'Cache-Control': 'no-store',
          'X-Portavoz-Fixture-Freshness': route.freshness,
          'X-Portavoz-Fixture-Trust': route.trust,
        });
        res.end();
        return;
      }
      if (behavior === 'partial') {
        const headers = fixtureHeaders(route, body);
        res.writeHead(route.status, headers);
        const split = Math.max(1, Math.floor(body.length / 2));
        res.write(body.subarray(0, split), () => {
          res.socket?.destroy();
        });
        return;
      }
      const headers = fixtureHeaders(route, body);
      if (behavior === 'error') {
        headers['Retry-After'] = '1';
      }
      res.writeHead(route.status, headers);
      res.end(body);
    };

    if (route.delayMilliseconds > 0) {
      setTimeout(respond, route.delayMilliseconds);
    } else {
      respond();
    }
  });
}

export async function startFixtureServer(fixture, port = 0) {
  const server = createFixtureServer(fixture);
  await new Promise((resolveListen, rejectListen) => {
    server.once('error', rejectListen);
    server.listen({host: fixture.bindHost, port}, () => {
      server.off('error', rejectListen);
      resolveListen();
    });
  });
  const address = server.address();
  return {
    server,
    host: address.address,
    port: address.port,
    baseURL: `http://${address.address}:${address.port}`,
    close: () =>
      new Promise(done => {
        server.closeAllConnections?.();
        server.close(() => done());
      }),
  };
}

export function writeReadyFile(filePath, payload) {
  const parent = dirname(filePath);
  mkdirSync(parent, {recursive: true});
  const temporary = join(
    parent,
    `${basename(filePath)}.${process.pid}.${randomBytes(6).toString('hex')}`,
  );
  let fd;
  try {
    fd = openSync(temporary, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
    fchmodSync(fd, 0o600);
    // Ephemeral same-host readiness handshake; no fsync needed before atomic rename.
    writeSync(fd, `${JSON.stringify(sortedJson(payload))}\n`, null, 'utf8');
    closeSync(fd);
    fd = undefined;
    renameSync(temporary, filePath);
  } finally {
    if (fd !== undefined) {
      closeSync(fd);
    }
    rmSync(temporary, {force: true});
  }
}

function parseArgs(argv) {
  const command = argv[0];
  if (command !== 'verify-public' && command !== 'serve') {
    throw new ApuntadorWebFixtureError(
      'usage: apuntador_web_fixture.mjs <verify-public|serve> --fixture PATH [--port N] [--ready-file PATH]',
    );
  }
  const options = {command, fixture: null, port: 0, readyFile: null};
  for (let i = 1; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--fixture' && i + 1 < argv.length) {
      options.fixture = argv[++i];
    } else if (token.startsWith('--fixture=')) {
      options.fixture = token.slice('--fixture='.length);
    } else if (command === 'serve' && token === '--port' && i + 1 < argv.length) {
      const raw = argv[++i];
      if (!/^-?\d+$/.test(raw)) throw new ApuntadorWebFixtureError('port must be an integer');
      options.port = Number.parseInt(raw, 10);
    } else if (command === 'serve' && token.startsWith('--port=')) {
      const raw = token.slice('--port='.length);
      if (!/^-?\d+$/.test(raw)) throw new ApuntadorWebFixtureError('port must be an integer');
      options.port = Number.parseInt(raw, 10);
    } else if (command === 'serve' && token === '--ready-file' && i + 1 < argv.length) {
      options.readyFile = argv[++i];
    } else if (command === 'serve' && token.startsWith('--ready-file=')) {
      options.readyFile = token.slice('--ready-file='.length);
    } else {
      throw new ApuntadorWebFixtureError(`unexpected argument: ${token}`);
    }
  }
  if (!options.fixture) {
    throw new ApuntadorWebFixtureError('missing required option --fixture');
  }
  return options;
}

export async function main(argv = process.argv.slice(2)) {
  try {
    const options = parseArgs(argv);
    const fixture = validateFixture(loadJson(options.fixture));
    const checksum = createHash('sha256').update(readFileSync(options.fixture)).digest('hex');
    if (options.command === 'verify-public') {
      if (checksum !== CANONICAL_FIXTURE_SHA256) {
        throw new ApuntadorWebFixtureError('public web fixture is not canonical');
      }
      process.stdout.write(
        `Apuntador local web fixture verified: ${Object.keys(fixture.routes).length} routes\n`,
      );
      return 0;
    }
    if (options.port < 0 || options.port > 65_535) {
      throw new ApuntadorWebFixtureError('port is outside 0...65535');
    }
    const handle = await startFixtureServer(fixture, options.port);
    const payload = {
      schemaVersion: SCHEMA_VERSION,
      generation: fixture.generation,
      fixtureChecksum: checksum,
      baseURL: handle.baseURL,
      processID: process.pid,
    };
    if (options.readyFile !== null) {
      writeReadyFile(options.readyFile, payload);
    }
    process.stdout.write(`${JSON.stringify(sortedJson(payload))}\n`);

    await new Promise(done => {
      const stop = () => {
        handle.close().then(done, done);
      };
      process.once('SIGTERM', stop);
      process.once('SIGINT', stop);
    });
    return 0;
  } catch (error) {
    process.stderr.write(
      `Apuntador web fixture failed: ${error instanceof Error ? error.message : String(error)}\n`,
    );
    return 2;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(await main());
}
