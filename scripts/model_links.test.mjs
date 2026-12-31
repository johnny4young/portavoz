import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  buildGhIssueArgs,
  checkCatalog,
  checkUrl,
  escapeWorkflowCommand,
  exitCodeFor,
  issueAction,
  issueBody,
  ISSUE_TITLE,
  MAX_ISSUE_BODY_BYTES,
  modelLinksArguments,
  parseCatalog,
  ROOT,
  sanitizeMarkdown,
} from './model_links.mjs';

const SHA_A = 'a'.repeat(40);
const SHA_B = 'b'.repeat(40);

function withTempCatalog(files, fn) {
  const dir = mkdtempSync(join(tmpdir(), 'model-links-'));
  try {
    const modelDir = join(dir, 'Sources', 'ModelStoreKit');
    mkdirSync(modelDir, {recursive: true});
    for (const [name, content] of Object.entries(files)) {
      writeFileSync(join(modelDir, name), content, 'utf8');
    }
    return fn(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function response(status, {headers = {}, url = ''} = {}) {
  let cancelled = false;
  const headerMap = new Map(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), v]));
  return {
    status,
    url,
    ok: status >= 200 && status < 300,
    headers: {
      get: name => headerMap.get(name.toLowerCase()) ?? null,
    },
    body: {
      cancel: async () => { cancelled = true; },
    },
    get cancelled() { return cancelled; },
  };
}

function modelCatalogAllProperties(root) {
  const registry = readFileSync(join(root, 'Sources', 'ModelStoreKit', 'ModelRegistry.swift'), 'utf8');
  const match = registry.match(/public static var all:\s*\[ModelDescriptor\]\s*\{\s*\[([\s\S]*?)\]\s*\}/);
  assert.ok(match, 'ModelCatalog.all declaration not found');
  return match[1].split(',').map(part => part.trim()).filter(Boolean).sort();
}

test('parseCatalog handles ModelArtifact shapes, helper calls, typed constants, interpolation, and comments', () => {
  const sample = `
    // Comment mentioning https://huggingface.co/ignored/repo/resolve/${SHA_B}
    /* Block comment with ModelDescriptor(id: "fake") and "https://huggingface.co/x/y/resolve/${SHA_B}" */
    public extension ModelCatalog {
      public static let bundleDir: String = "bundle-v1.mlmodelc"
      static let alphaBase = "https://huggingface.co/org/alpha/resolve/${SHA_A}"

      public static let alpha: ModelDescriptor = ModelDescriptor(
        id: "alpha-model",
        tasks: [.voiceActivity],
        displayName: "Alpha",
        folderName: "alpha",
        resolveBase: URL(
          string: "\\(alphaBase)"
        )!,
        revision: "${SHA_A}",
        artifacts: [
          ModelArtifact(path: "config.json", sha256: "00", sizeBytes: 1),
          ModelArtifact(
            path: "\\(bundleDir)/weights/weight.bin",
            sha256: "11",
            sizeBytes: 2),
          artifact("tokenizer.json", "22", 3),
        ],
        minimumRAMGB: 2,
        license: "MIT"
      )
    }
  `;
  withTempCatalog({'Sample.swift': sample}, dir => {
    const models = parseCatalog(dir);
    assert.equal(models.length, 1);
    assert.equal(models[0].property, 'alpha');
    assert.equal(models[0].id, 'alpha-model');
    assert.equal(models[0].revision, SHA_A);
    assert.deepEqual(models[0].urls, [
      `https://huggingface.co/org/alpha/resolve/${SHA_A}/config.json`,
      `https://huggingface.co/org/alpha/resolve/${SHA_A}/bundle-v1.mlmodelc/weights/weight.bin`,
      `https://huggingface.co/org/alpha/resolve/${SHA_A}/tokenizer.json`,
    ]);
  });
});

test('parseCatalog fails closed on invalid or incomplete catalogs', () => {
  const baseDescriptor = (extra = {}) => `
    public static let m = ModelDescriptor(
      id: "${extra.id ?? 'm1'}",
      resolveBase: URL(string: "${extra.resolveBase ?? `https://huggingface.co/org/m/resolve/${SHA_A}`}")!,
      revision: "${extra.revision ?? SHA_A}",
      artifacts: [${extra.artifacts ?? 'ModelArtifact(path: "a.bin", sha256: "0", sizeBytes: 1)'}],
      minimumRAMGB: 1,
      license: "MIT"
    )
  `;

  assert.throws(() => withTempCatalog({'Empty.swift': 'enum Empty {}'}, dir => parseCatalog(dir)), /no models/i);
  assert.throws(() => withTempCatalog({'Zero.swift': baseDescriptor({artifacts: ''})}, dir => parseCatalog(dir)), /artifact/i);
  assert.throws(() => withTempCatalog({'Dup.swift': baseDescriptor({id: 'dup'}) + '\n' + baseDescriptor({id: 'dup'}).replace('let m =', 'let m2 =')}, dir => parseCatalog(dir)), /duplicate/i);
  assert.throws(() => withTempCatalog({'Http.swift': baseDescriptor({resolveBase: `http://huggingface.co/org/m/resolve/${SHA_A}`})}, dir => parseCatalog(dir)), /https/i);
  assert.throws(() => withTempCatalog({'Rev.swift': baseDescriptor({resolveBase: `https://huggingface.co/org/m/resolve/${SHA_B}`})}, dir => parseCatalog(dir)), /revision/i);
  assert.throws(() => withTempCatalog({'Interp.swift': baseDescriptor({artifacts: 'ModelArtifact(path: "\\(missing)/a.bin", sha256: "0", sizeBytes: 1)'})}, dir => parseCatalog(dir)), /interpolat/i);
  assert.throws(() => withTempCatalog({'Unrec.swift': baseDescriptor({artifacts: 'mysteryHelper("a.bin")'})}, dir => parseCatalog(dir)), /unrecognized|parse/i);
  assert.throws(() => withTempCatalog({'StrayDesc.swift': baseDescriptor() + '\nlet stray = ModelDescriptor('}, dir => parseCatalog(dir)), /ModelDescriptor/i);
  assert.throws(() => withTempCatalog({'StrayUrl.swift': baseDescriptor() + `\nlet extra = "https://huggingface.co/org/stray/resolve/${SHA_B}"`}, dir => parseCatalog(dir)), /unaccounted|resolve/i);
});

test('parseCatalog parses the real checkout and matches ModelCatalog.all', () => {
  const models = parseCatalog(ROOT);
  assert.ok(models.length > 0);
  const expectedProps = modelCatalogAllProperties(ROOT);
  assert.deepEqual(models.map(m => m.property).sort(), expectedProps);
  const ids = new Set();
  for (const model of models) {
    assert.equal(ids.has(model.id), false, `duplicate id ${model.id}`);
    ids.add(model.id);
    assert.ok(model.urls.length >= 1, `${model.id} has no artifacts`);
    for (const url of model.urls) {
      assert.ok(url.startsWith('https://'), url);
      assert.equal(url.includes('\\('), false, url);
    }
  }
});

test('checkUrl returns ok on 200 HEAD and cancels response body', async () => {
  const res = response(200);
  const result = await checkUrl('https://huggingface.co/org/m/resolve/abc/file.bin', {
    fetchImpl: async (url, init) => {
      assert.equal(init.method, 'HEAD');
      assert.equal(init.redirect, 'manual');
      return res;
    },
  });
  assert.equal(result.status, 'ok');
  assert.equal(res.cancelled, true);
});

test('checkUrl follows 302 absolute and 307 relative redirects preserving query strings', async () => {
  const seen = [];
  const responses = [
    response(302, {headers: {location: 'https://cdn.example.com/blob?sig=1'}}),
    response(200),
  ];
  const r1 = await checkUrl('https://huggingface.co/org/m/resolve/a/model.bin', {
    fetchImpl: async (url, init) => { seen.push([init.method, url]); return responses.shift(); },
  });
  assert.equal(r1.status, 'ok');
  assert.deepEqual(seen, [
    ['HEAD', 'https://huggingface.co/org/m/resolve/a/model.bin'],
    ['HEAD', 'https://cdn.example.com/blob?sig=1'],
  ]);

  const seenRel = [];
  const relResponses = [
    response(307, {headers: {location: '/api/resolve-cache/models/org/m/a/config.json?etag=%22x%22&next=/login'}}),
    response(200),
  ];
  const r2 = await checkUrl('https://huggingface.co/org/m/resolve/a/config.json', {
    fetchImpl: async (url, init) => { seenRel.push([init.method, url]); return relResponses.shift(); },
  });
  assert.equal(r2.status, 'ok');
  assert.deepEqual(seenRel, [
    ['HEAD', 'https://huggingface.co/org/m/resolve/a/config.json'],
    ['HEAD', 'https://huggingface.co/api/resolve-cache/models/org/m/a/config.json?etag=%22x%22&next=/login'],
  ]);
  assert.equal(relResponses.length, 0);
});

test('checkUrl rejects login/auth redirects, non-HTTPS redirects, missing Location, and redirect loops', async () => {
  for (const path of ['/login', '/signin', '/oauth/authorize', '/auth/callback']) {
    const r = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
      fetchImpl: async () => response(302, {headers: {location: `https://huggingface.co${path}`}}),
    });
    assert.equal(r.status, 'broken', path);
    assert.match(r.reason, /login|gated|auth/i);
  }

  let calls = 0;
  const nonHttps = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async () => { calls++; return response(302, {headers: {location: 'http://cdn.example.com/f.bin'}}); },
  });
  assert.equal(nonHttps.status, 'broken');
  assert.equal(calls, 1);

  const missingLoc = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async () => response(302),
  });
  assert.equal(missingLoc.status, 'broken');

  const loop = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async () => response(302, {headers: {location: 'https://huggingface.co/loop'}}),
  });
  assert.equal(loop.status, 'broken');
  assert.match(loop.reason, /redirect/i);
});

test('checkUrl fails definitive first-hop 4xx immediately without retrying', async () => {
  for (const code of [403, 404, 410, 451]) {
    let calls = 0;
    const res = response(code);
    const result = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
      fetchImpl: async () => { calls++; return res; },
    });
    assert.equal(result.status, 'broken', String(code));
    assert.equal(calls, 1, `should not retry ${code}`);
    assert.equal(res.cancelled, true);
  }
});

test('checkUrl restarts with GET Range on post-redirect cross-host 403 and on 405', async () => {
  const calls = [];
  const allResponses = [];
  const script = [
    response(302, {headers: {location: 'https://cdn.hf.co/signed'}}),
    response(403),
    response(302, {headers: {location: 'https://cdn.hf.co/signed-get'}}),
    response(206),
  ];
  const rCross = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async (url, init) => {
      calls.push({method: init.method, url, range: init.headers?.Range ?? init.headers?.range});
      const r = script.shift();
      allResponses.push(r);
      return r;
    },
  });
  assert.equal(rCross.status, 'ok');
  assert.deepEqual(calls, [
    {method: 'HEAD', url: 'https://huggingface.co/org/m/resolve/a/f.bin', range: undefined},
    {method: 'HEAD', url: 'https://cdn.hf.co/signed', range: undefined},
    {method: 'GET', url: 'https://huggingface.co/org/m/resolve/a/f.bin', range: 'bytes=0-0'},
    {method: 'GET', url: 'https://cdn.hf.co/signed-get', range: 'bytes=0-0'},
  ]);
  for (const r of allResponses) assert.equal(r.cancelled, true);

  const crossFail = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async (url, init) => {
      if (init.method === 'HEAD' && url.includes('huggingface.co')) {
        return response(302, {headers: {location: 'https://cdn.hf.co/signed'}});
      }
      return response(403);
    },
  });
  assert.equal(crossFail.status, 'broken');

  const direct405Calls = [];
  const r405 = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async (url, init) => {
      direct405Calls.push([init.method, init.headers?.Range ?? init.headers?.range]);
      return init.method === 'HEAD' ? response(405) : response(200);
    },
  });
  assert.equal(r405.status, 'ok');
  assert.deepEqual(direct405Calls, [['HEAD', undefined], ['GET', 'bytes=0-0']]);

  const postRedirect405 = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async (url, init) => {
      if (url.includes('huggingface.co') && init.method === 'HEAD') {
        return response(302, {headers: {location: 'https://cdn.hf.co/x'}});
      }
      if (url.includes('cdn.hf.co') && init.method === 'HEAD') return response(405);
      if (url.includes('huggingface.co') && init.method === 'GET') {
        return response(302, {headers: {location: 'https://cdn.hf.co/x'}});
      }
      return response(206);
    },
  });
  assert.equal(postRedirect405.status, 'ok');
});

test('checkUrl retries 429, 5xx, and network errors up to maxRetries then marks inconclusive', async () => {
  const sleeps = [];
  const seq = [response(429, {headers: {'retry-after': '1'}}), response(503), response(200)];
  const recovered = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async () => seq.shift(),
    sleep: async ms => { sleeps.push(ms); },
  });
  assert.equal(recovered.status, 'ok');
  assert.equal(sleeps.length, 2);

  let netCalls = 0;
  const exhausted = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async () => { netCalls++; throw new TypeError('fetch failed'); },
    sleep: async () => {},
  });
  assert.equal(exhausted.status, 'inconclusive');
  assert.equal(netCalls, 3);
});

test('checkCatalog enforces overall deadline on in-flight and queued URLs and rejects empty lists', async () => {
  await assert.rejects(() => checkCatalog([]), /no url/i);

  let preExpiredCalls = 0;
  const preExpired = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    deadlineMs: 100,
    now: () => 100,
    fetchImpl: async () => { preExpiredCalls++; return response(200); },
  });
  assert.equal(preExpired.status, 'inconclusive');
  assert.equal(preExpiredCalls, 0);

  const models = [{
    id: 'slow',
    urls: ['https://huggingface.co/a', 'https://huggingface.co/b', 'https://huggingface.co/c'],
  }];
  const summary = await checkCatalog(models, {
    concurrency: 1,
    timeoutMs: 200,
    overallTimeoutMs: 25,
    sleep: async () => {},
    fetchImpl: async (url, init) => new Promise((_resolve, reject) => {
      init.signal.addEventListener('abort', () => reject(init.signal.reason ?? new Error('aborted')), {once: true});
    }),
  });
  assert.equal(summary.total, 3);
  assert.equal(summary.ok.length, 0);
  assert.equal(summary.broken.length, 0);
  assert.equal(summary.inconclusive.length, 3);
});

test('modelLinksArguments validates flags, dry-run env, repository, and run URL', () => {
  assert.deepEqual(
    modelLinksArguments(['--dry-run'], {}),
    {dryRun: true, repository: '', runUrl: '', root: ROOT},
  );
  assert.deepEqual(
    modelLinksArguments(['--repository', 'owner/repo', '--run-url', 'https://github.com/owner/repo/actions/runs/1'], {}),
    {dryRun: false, repository: 'owner/repo', runUrl: 'https://github.com/owner/repo/actions/runs/1', root: ROOT},
  );
  assert.equal(modelLinksArguments([], {MODEL_LINKS_DRY_RUN: 'true'}).dryRun, true);
  assert.throws(() => modelLinksArguments([], {MODEL_LINKS_DRY_RUN: 'yes'}));
  assert.throws(() => modelLinksArguments([], {}));
  assert.throws(() => modelLinksArguments(['--repository', '../bad', '--run-url', 'https://example.com/1'], {}));
  assert.throws(() => modelLinksArguments(['--repository', 'owner/repo', '--run-url', 'http://example.com/1'], {}));
  assert.throws(() => modelLinksArguments(['--unknown'], {}));
  assert.throws(() => modelLinksArguments(['--root', '/tmp/x', '--bogus', '1'], {MODEL_LINKS_DRY_RUN: 'true'}));
});

test('issueAction, exitCodeFor, and issueBody follow the fail-closed issue contract', () => {
  const okSummary = {total: 2, ok: [{}, {}], broken: [], inconclusive: []};
  const brokenSummary = {
    total: 2,
    ok: [],
    broken: [{modelId: 'm1', statusCode: 404, reason: 'HTTP 404', url: 'https://huggingface.co/m1/a'}],
    inconclusive: [{modelId: 'm2', statusCode: 503, reason: 'HTTP 503', url: 'https://huggingface.co/m2/b'}],
  };
  const incSummary = {
    total: 2,
    ok: [{}],
    broken: [],
    inconclusive: [{modelId: 'm2', statusCode: 429, reason: 'HTTP 429', url: 'https://huggingface.co/m2/b'}],
  };

  assert.deepEqual(issueAction(okSummary, null), {kind: 'none'});
  assert.deepEqual(issueAction(okSummary, 42), {kind: 'close', number: 42});
  assert.deepEqual(issueAction(brokenSummary, null), {kind: 'create'});
  assert.deepEqual(issueAction(brokenSummary, 42), {kind: 'edit', number: 42});
  assert.deepEqual(issueAction(incSummary, null), {kind: 'none'});
  assert.deepEqual(issueAction(incSummary, 42), {kind: 'none'});

  assert.equal(exitCodeFor(okSummary), 0);
  assert.equal(exitCodeFor(brokenSummary), 1);
  assert.equal(exitCodeFor(incSummary), 1);

  assert.equal(ISSUE_TITLE, 'Pinned ML model links are unreachable');
  const body = issueBody(brokenSummary, {runUrl: 'https://github.com/owner/repo/actions/runs/99'});
  assert.match(body, /Broken/);
  assert.match(body, /m1/);
  assert.match(body, /HTTP 404/);
  assert.match(body, /https:\/\/huggingface\.co\/m1\/a/);
  assert.match(body, /Inconclusive/);
  assert.match(body, /m2/);
  assert.match(body, /https:\/\/huggingface\.co\/m2\/b/);
  assert.match(body, /https:\/\/github\.com\/owner\/repo\/actions\/runs\/99/);
});

test('model-links workflow follows least-privilege Linux-only SHA-pinned contract', () => {
  const workflowPath = resolve(fileURLToPath(new URL('..', import.meta.url)), '.github/workflows/model-links.yml');
  const yml = readFileSync(workflowPath, 'utf8');
  assert.doesNotMatch(yml, /\bpull_request\b/);
  assert.doesNotMatch(yml, /^\s+ref:/m);
  assert.doesNotMatch(yml, /download-artifact|upload-artifact/);
  assert.match(yml, /^permissions:\n  contents: read\n/m);
  assert.match(yml, /permissions:\n      contents: read\n      issues: write/);
  assert.match(yml, /persist-credentials: false/);
  assert.match(yml, /timeout-minutes: 10/);
  assert.match(yml, /runs-on: ubuntu-latest/);
  assert.match(yml, /uses: actions\/checkout@[0-9a-f]{40}\b/);
  assert.match(yml, /uses: actions\/setup-node@[0-9a-f]{40}\b/);
  assert.match(yml, /^\s+schedule:/m);
  assert.match(yml, /^\s+-\s+cron:/m);
  assert.match(yml, /^\s+workflow_dispatch:/m);
  assert.match(yml, /^\s+dry_run:/m);
  assert.match(yml, /type:\s*boolean/);
  for (const line of yml.split('\n')) {
    if (/^\s*run:/.test(line)) {
      assert.doesNotMatch(line, /\$\{\{/);
    }
  }
});

test('sanitizeMarkdown, escapeWorkflowCommand, and issueBody cap prevent injection and oversized issues', () => {
  const dirty = 'bad\nreason \\[click\\](https://evil.test) `@admin` <script> %0A\r\n' + 'x'.repeat(300);
  const clean = sanitizeMarkdown(dirty);
  assert.doesNotMatch(clean, /[\r\n]/);
  assert.doesNotMatch(clean, /(?:^|[^\\])(?:\\\\)*[\[\]()<>`]/);
  assert.doesNotMatch(clean, /@admin\b/);
  assert.ok(clean.length <= 450);

  assert.equal(escapeWorkflowCommand('50% done\r\nnext'), '50%25 done%0D%0Anext');

  const injected = {
    total: 1,
    ok: [],
    broken: [{modelId: 'm1`evil', statusCode: 302, reason: 'gated/login redirect \\(/login)[x](https://e) @owner <img src=x>', url: 'https://huggingface.co/m1/a'}],
    inconclusive: [],
  };
  const body = issueBody(injected, {runUrl: 'https://github.com/owner/repo/actions/runs/1'});
  assert.match(body, /- `m1'evil` /);
  assert.doesNotMatch(body, /@owner\b/);
  assert.doesNotMatch(body, /<img/);

  const huge = {
    total: 1200,
    ok: [],
    broken: Array.from({length: 700}, (_, i) => ({
      modelId: `model-${i}`,
      statusCode: 404,
      reason: 'HTTP 404 ' + 'r'.repeat(80),
      url: `https://huggingface.co/org/repo-${i}/resolve/${SHA_A}/file-${i}.bin`,
    })),
    inconclusive: Array.from({length: 500}, (_, i) => ({
      modelId: `inc-${i}`,
      statusCode: 503,
      reason: 'HTTP 503 ' + 'q'.repeat(80),
      url: `https://huggingface.co/org/inc-${i}/resolve/${SHA_A}/file-${i}.bin`,
    })),
  };
  const capped = issueBody(huge, {runUrl: 'https://github.com/owner/repo/actions/runs/999'});
  assert.ok(Buffer.byteLength(capped, 'utf8') <= MAX_ISSUE_BODY_BYTES);
  assert.match(capped, /### Broken\n[\s\S]*\.\.\. and \d+ more/);
  assert.match(capped, /### Inconclusive\n[\s\S]*\.\.\. and \d+ more/);
  assert.match(capped, /https:\/\/github\.com\/owner\/repo\/actions\/runs\/999$/);
});

test('checkUrl treats HTTP 408 as transient and retries before inconclusive', async () => {
  const sleeps = [];
  const seq = [response(408), response(200)];
  const recovered = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async () => seq.shift(),
    sleep: async ms => { sleeps.push(ms); },
  });
  assert.equal(recovered.status, 'ok');
  assert.equal(sleeps.length, 1);

  let calls = 0;
  const exhausted = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async () => { calls++; return response(408); },
    sleep: async () => {},
  });
  assert.equal(exhausted.status, 'inconclusive');
  assert.equal(calls, 3);
});

test('parseCatalog and checkUrl reject credentials and internal/loopback/metadata redirect hosts', async () => {
  const withCreds = `
    public static let m = ModelDescriptor(
      id: "creds",
      resolveBase: URL(string: "https://user:pass@huggingface.co/org/m/resolve/${SHA_A}")!,
      revision: "${SHA_A}",
      artifacts: [ModelArtifact(path: "a.bin", sha256: "0", sizeBytes: 1)],
      minimumRAMGB: 1,
      license: "MIT"
    )
  `;
  assert.throws(() => withTempCatalog({'Creds.swift': withCreds}, dir => parseCatalog(dir)), /credential/i);

  const blocked = [
    'https://user:pass@cdn.example.com/file.bin',
    'https://localhost/secret',
    'https://sub.localhost/secret',
    'https://127.0.0.1/secret',
    'https://10.0.0.1/secret',
    'https://172.16.0.1/secret',
    'https://172.31.255.254/secret',
    'https://192.168.1.1/secret',
    'https://169.254.169.254/latest/meta-data/',
    'https://[::1]/secret',
    'https://[fc00::1]/secret',
    'https://[fd12::1]/secret',
    'https://[fe80::1]/secret',
    'https://[::ffff:127.0.0.1]/secret',
    'https://[::ffff:169.254.169.254]/secret',
    'https://[::ffff:10.0.0.5]/secret',
    'https://[::ffff:192.168.0.1]/secret',
  ];
  for (const location of blocked) {
    let calls = 0;
    const r = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
      fetchImpl: async () => { calls++; return response(302, {headers: {location}}); },
    });
    assert.equal(r.status, 'broken', `expected broken for ${location}`);
    assert.equal(calls, 1, `should not follow ${location}`);
  }
});

test('checkUrl trims Location header before validation and resolution', async () => {
  const seen = [];
  const seq = [
    response(302, {headers: {location: '  https://cdn.example.com/blob  '}}),
    response(200),
  ];
  const ok = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async url => { seen.push(url); return seq.shift(); },
  });
  assert.equal(ok.status, 'ok');
  assert.deepEqual(seen, ['https://huggingface.co/org/m/resolve/a/f.bin', 'https://cdn.example.com/blob']);

  const blank = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async () => response(302, {headers: {location: '   '}}),
  });
  assert.equal(blank.status, 'broken');
  assert.match(blank.reason, /missing Location/i);
});

test('checkUrl matches login/auth host prefixes and full path segments without false positives', async () => {
  for (const location of [
    'https://login.huggingface.co/',
    'https://auth.example.com/step',
    'https://signin.example.com/',
    'https://oauth.example.com/token',
    'https://huggingface.co/login',
    'https://huggingface.co/oauth/authorize',
  ]) {
    const r = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
      fetchImpl: async () => response(302, {headers: {location}}),
    });
    assert.equal(r.status, 'broken', location);
    assert.match(r.reason, /gated|login|auth/i);
  }

  const seq = [
    response(302, {headers: {location: 'https://huggingface.co/org/auth-v2/model.bin'}}),
    response(200),
  ];
  const benign = await checkUrl('https://huggingface.co/org/m/resolve/a/f.bin', {
    fetchImpl: async () => seq.shift(),
  });
  assert.equal(benign.status, 'ok');
});

test('buildGhIssueArgs always passes --repo explicitly', () => {
  const repo = 'owner/portavoz';
  const listArgs = buildGhIssueArgs({kind: 'list'}, {repository: repo});
  const createArgs = buildGhIssueArgs({kind: 'create'}, {repository: repo, body: 'b'});
  const editArgs = buildGhIssueArgs({kind: 'edit', number: 12}, {repository: repo, body: 'b'});
  const closeArgs = buildGhIssueArgs({kind: 'close', number: 12}, {repository: repo, total: 5, runUrl: 'https://github.com/owner/portavoz/actions/runs/1'});
  for (const args of [listArgs, createArgs, editArgs, closeArgs]) {
    const idx = args.indexOf('--repo');
    assert.ok(idx >= 0, `missing --repo in ${args.join(' ')}`);
    assert.equal(args[idx + 1], repo);
  }
});

test('checkUrl accepts 416 with Content-Range bytes */0 on ranged GET fallback only', async () => {
  const okEmpty = await checkUrl('https://huggingface.co/org/m/resolve/a/empty.bin', {
    fetchImpl: async (_url, init) => {
      if (init.method === 'HEAD') return response(405);
      return response(416, {headers: {'content-range': 'bytes */0'}});
    },
  });
  assert.equal(okEmpty.status, 'ok');

  const badRange = await checkUrl('https://huggingface.co/org/m/resolve/a/file.bin', {
    fetchImpl: async (_url, init) => {
      if (init.method === 'HEAD') return response(405);
      return response(416, {headers: {'content-range': 'bytes */42'}});
    },
  });
  assert.equal(badRange.status, 'broken');

  const head416 = await checkUrl('https://huggingface.co/org/m/resolve/a/empty.bin', {
    fetchImpl: async () => response(416, {headers: {'content-range': 'bytes */0'}}),
  });
  assert.equal(head416.status, 'broken');
});
