#!/usr/bin/env node
// The XCUITest host built from SwiftPM: its Info.plist, its place in the xctestrun and the lane's capture format.

import {execFileSync} from 'node:child_process';
import {mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {isDeepStrictEqual} from 'node:util';

export const ROOT = resolve(fileURLToPath(new URL('..', import.meta.url)));
export const RUNNER_TARGET = 'PortavozUITests';
export const HOST_IDENTIFIER_KEY = 'PRODUCT_BUNDLE_IDENTIFIER';
export const RUNNER_TARGETS = new Set([RUNNER_TARGET]);
export const RUNNER_TARGET_KEYS = Object.freeze(['sources', 'type', 'platform', 'deploymentTarget', 'settings']);
export const FORBIDDEN_HOST_KEYS = Object.freeze([
  'CFBundleDocumentTypes',
  'SUFeedURL',
  'SUEnableAutomaticChecks',
  'SUPublicEDKey',
  'SUAllowsPackageUpdates',
  'SUVerifyUpdateBeforeExtraction',
  'SURequireSignedFeed',
  'SURequireFeedBundleIdentifier',
]);
export const HOST_IN_TEST_ROOT = '__TESTROOT__/Debug/Portavoz.app';
// xcodebuild maps __TESTROOT__ here inside an xctestproducts bundle.
export const HOST_IN_PRODUCTS = 'Binaries/0/Debug/Portavoz.app';

// --- Pure-JS Apple XML1 plist parser & serializer (macOS + Linux safe) ---

function decodeXmlEntities(text) {
  if (/&(?!(?:#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);)/.test(text)) {
    throw new Error('Bare \'&\' or undefined entity in plist');
  }
  return text.replace(/&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);/g, (_m, entity) => {
    if (entity === 'amp') return '&';
    if (entity === 'lt') return '<';
    if (entity === 'gt') return '>';
    if (entity === 'quot') return '"';
    if (entity === 'apos') return "'";
    if (entity.startsWith('#x')) return String.fromCodePoint(Number.parseInt(entity.slice(2), 16));
    return String.fromCodePoint(Number.parseInt(entity.slice(1), 10));
  });
}

function encodeXmlText(text) {
  return String(text)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
}

export function parsePlistXml(xmlText) {
  const cleaned = xmlText
    .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, (_m, raw) => encodeXmlText(raw))
    .replace(/<\?[\s\S]*?\?>/g, '')
    .replace(/<!DOCTYPE[\s\S]*?>/g, '')
    .replace(/<!--[\s\S]*?-->/g, '');
  const tokenPattern = /<(\/?)([A-Za-z0-9_:-]+)(?:\s+[^>]*)?(\/?)>|([^<]+)/g;
  const tokens = [];
  let covered = 0;
  for (const match of cleaned.matchAll(tokenPattern)) {
    if (match.index !== covered) {
      throw new Error(`Unsupported plist markup near: ${cleaned.slice(covered, covered + 20)}`);
    }
    covered += match[0].length;
    if (match[4] !== undefined) {
      tokens.push({kind: 'text', value: match[4]});
    } else if (match[3] === '/') {
      tokens.push({kind: 'self', name: match[2]});
    } else if (match[1] === '/') {
      tokens.push({kind: 'close', name: match[2]});
    } else {
      tokens.push({kind: 'open', name: match[2]});
    }
  }
  if (covered !== cleaned.length) {
    throw new Error(`Unsupported plist markup near: ${cleaned.slice(covered, covered + 20)}`);
  }

  let index = 0;
  function skipWhitespace() {
    while (index < tokens.length && tokens[index].kind === 'text' && tokens[index].value.trim() === '') {
      index += 1;
    }
  }

  function readTextUntil(tagName) {
    let text = '';
    while (index < tokens.length) {
      const token = tokens[index];
      if (token.kind === 'close' && token.name === tagName) {
        index += 1;
        return decodeXmlEntities(text);
      }
      if (token.kind === 'text') {
        text += token.value;
        index += 1;
        continue;
      }
      throw new Error(`Unexpected token inside <${tagName}>`);
    }
    throw new Error(`Unclosed <${tagName}> in plist`);
  }

  function parseValue() {
    skipWhitespace();
    if (index >= tokens.length) {
      throw new Error('Unexpected end of plist');
    }
    const token = tokens[index++];
    if (token.kind === 'self') {
      if (token.name === 'true') return true;
      if (token.name === 'false') return false;
      if (token.name === 'dict') return {};
      if (token.name === 'array') return [];
      if (token.name === 'string') return '';
      if (token.name === 'data') return Buffer.alloc(0);
      throw new Error(`Unsupported self-closing plist tag <${token.name}/>`);
    }
    if (token.kind !== 'open') {
      throw new Error(`Unexpected plist token ${JSON.stringify(token)}`);
    }
    if (token.name === 'plist') {
      const inner = parseValue();
      skipWhitespace();
      const end = tokens[index++];
      if (!end || end.kind !== 'close' || end.name !== 'plist') {
        throw new Error('Expected </plist>');
      }
      return inner;
    }
    if (token.name === 'dict') {
      const obj = {};
      while (true) {
        skipWhitespace();
        if (index >= tokens.length) throw new Error('Unclosed <dict>');
        if (tokens[index].kind === 'close' && tokens[index].name === 'dict') {
          index += 1;
          return obj;
        }
        const keyToken = tokens[index++];
        let key;
        if (keyToken.kind === 'self' && keyToken.name === 'key') {
          key = '';
        } else if (keyToken.kind === 'open' && keyToken.name === 'key') {
          key = readTextUntil('key');
        } else {
          throw new Error(`Expected <key> in <dict>, got ${JSON.stringify(keyToken)}`);
        }
        // defineProperty keeps a `__proto__` key as data instead of a prototype swap.
        Object.defineProperty(obj, key, {value: parseValue(), enumerable: true, writable: true, configurable: true});
      }
    }
    if (token.name === 'array') {
      const arr = [];
      while (true) {
        skipWhitespace();
        if (index >= tokens.length) throw new Error('Unclosed <array>');
        if (tokens[index].kind === 'close' && tokens[index].name === 'array') {
          index += 1;
          return arr;
        }
        arr.push(parseValue());
      }
    }
    if (token.name === 'string') return readTextUntil('string');
    if (token.name === 'integer') {
      const raw = readTextUntil('integer').trim();
      const value = Number(raw);
      if (!/^[+-]?\d+$/.test(raw) || !Number.isSafeInteger(value)) {
        throw new Error(`Unsupported plist integer: ${raw}`);
      }
      return value;
    }
    if (token.name === 'real') return Number.parseFloat(readTextUntil('real').trim());
    if (token.name === 'date') return new Date(readTextUntil('date').trim());
    if (token.name === 'data') return Buffer.from(readTextUntil('data').replace(/\s+/g, ''), 'base64');
    throw new Error(`Unsupported plist tag <${token.name}>`);
  }

  const value = parseValue();
  skipWhitespace();
  if (index !== tokens.length) {
    throw new Error('Unexpected content after the plist root');
  }
  return value;
}

export function loadPlist(buffer) {
  if (Buffer.isBuffer(buffer) && buffer.subarray(0, 6).toString('ascii') === 'bplist') {
    const xml = execFileSync('plutil', ['-convert', 'xml1', '-o', '-', '-'], {
      input: buffer,
      encoding: 'utf8',
      timeout: 30_000,
    });
    return parsePlistXml(xml);
  }
  return parsePlistXml(Buffer.isBuffer(buffer) ? buffer.toString('utf8') : String(buffer));
}

function serializePlistValue(value, indent) {
  const pad = '\t'.repeat(indent);
  if (typeof value === 'boolean') {
    return `${pad}<${value ? 'true' : 'false'}/>\n`;
  }
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) {
      throw new Error(`Cannot serialize non-finite number in plist: ${value}`);
    }
    return Number.isInteger(value)
      ? `${pad}<integer>${value}</integer>\n`
      : `${pad}<real>${value}</real>\n`;
  }
  if (typeof value === 'string') {
    return `${pad}<string>${encodeXmlText(value)}</string>\n`;
  }
  if (Buffer.isBuffer(value)) {
    return `${pad}<data>${value.toString('base64')}</data>\n`;
  }
  if (value instanceof Date) {
    return `${pad}<date>${value.toISOString().replace(/\.\d{3}Z$/, 'Z')}</date>\n`;
  }
  if (Array.isArray(value)) {
    if (value.length === 0) return `${pad}<array/>\n`;
    const body = value.map(item => serializePlistValue(item, indent + 1)).join('');
    return `${pad}<array>\n${body}${pad}</array>\n`;
  }
  if (value !== null && typeof value === 'object') {
    const keys = Object.keys(value).sort();
    if (keys.length === 0) return `${pad}<dict/>\n`;
    const body = keys
      .map(key => `${pad}\t<key>${encodeXmlText(key)}</key>\n${serializePlistValue(value[key], indent + 1)}`)
      .join('');
    return `${pad}<dict>\n${body}${pad}</dict>\n`;
  }
  throw new Error(`Unsupported plist value type: ${typeof value}`);
}

export function dumpPlistXml(value) {
  return '<?xml version="1.0" encoding="UTF-8"?>\n'
    + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    + '<plist version="1.0">\n'
    + serializePlistValue(value, 0)
    + '</plist>\n';
}

// --- UI host contract and xctestrun injection ---

export function parsedSpec(specPath) {
  const directory = mkdtempSync(join(tmpdir(), 'ui-host-spec-'));
  try {
    const output = join(directory, 'project.json');
    execFileSync(
      'xcodegen',
      ['dump', '--spec', String(specPath), '--type', 'json', '--no-env', '--quiet', '--file', output],
      {encoding: 'utf8', timeout: 30_000, stdio: ['ignore', 'pipe', 'pipe']},
    );
    return JSON.parse(readFileSync(output, 'utf8'));
  } finally {
    rmSync(directory, {recursive: true, force: true});
  }
}

export function projectSpec(root = ROOT) {
  return parsedSpec(join(root, 'project.yml'));
}

export function runnerSpec(root = ROOT) {
  return parsedSpec(join(root, 'project-ui-runner.yml'));
}

export function infoPlist(project) {
  const target = project.targets.Portavoz;
  const settings = project.settings.base;
  return {
    ...target.info.properties,
    CFBundleExecutable: 'Portavoz',
    CFBundleIdentifier: target.settings.base[HOST_IDENTIFIER_KEY],
    CFBundleInfoDictionaryVersion: '6.0',
    CFBundleName: 'Portavoz',
    CFBundlePackageType: 'APPL',
    CFBundleShortVersionString: settings.MARKETING_VERSION,
    CFBundleVersion: settings.CURRENT_PROJECT_VERSION,
    LSMinimumSystemVersion: target.deploymentTarget,
  };
}

export function contractProblems(project, runner) {
  const problems = [];
  const extra = Object.keys(runner.targets).filter(name => !RUNNER_TARGETS.has(name)).sort();
  if (extra.length > 0) {
    problems.push(`the runner must have no app target: ${extra.join(', ')}`);
  }
  if (runner.packages && Object.keys(runner.packages).length > 0) {
    problems.push('the runner must link no package');
  }
  if (!isDeepStrictEqual(runner.settings, project.settings)) {
    problems.push('the shared settings differ');
  }
  for (const name of [...RUNNER_TARGETS].sort()) {
    for (const key of RUNNER_TARGET_KEYS) {
      if (!isDeepStrictEqual(runner.targets[name][key], project.targets[name][key])) {
        problems.push(`${name} differs in ${key}`);
      }
    }
  }
  const plist = infoPlist(project);
  for (const key of FORBIDDEN_HOST_KEYS) {
    if (Object.hasOwn(plist, key)) {
      problems.push(`the host must not declare ${key}`);
    }
  }
  return problems;
}

export function injectHost(run, identifier, {keepVideo = false} = {}) {
  const target = run[RUNNER_TARGET];
  delete target.UseUITargetAppProvidedByTests;
  target.UITargetAppPath = HOST_IN_TEST_ROOT;
  if (!keepVideo) {
    target.PreferredScreenCaptureFormat = 'screenshots';
  }
  if (!Array.isArray(target.DependentProductPaths)) {
    target.DependentProductPaths = [];
  }
  target.DependentProductPaths.unshift(HOST_IN_TEST_ROOT);
  if (!Array.isArray(target.BundleIdentifiersForCrashReportEmphasis)) {
    target.BundleIdentifiersForCrashReportEmphasis = [];
  }
  target.BundleIdentifiersForCrashReportEmphasis.push(identifier);
  return run;
}

function findXctestruns(dir, found = []) {
  for (const entry of readdirSync(dir, {withFileTypes: true})) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) {
      findXctestruns(full, found);
    } else if (entry.isFile() && entry.name.endsWith('.xctestrun')) {
      found.push(full);
    }
  }
  return found;
}

function isFile(filePath) {
  try {
    return statSync(filePath).isFile();
  } catch {
    return false;
  }
}

export function injectProducts(products, identifier, {keepVideo = false} = {}) {
  const runs = findXctestruns(products);
  if (runs.length !== 1) {
    throw new Error(`Expected exactly one xctestrun in ${products}, found ${runs.length}`);
  }
  const hostBinary = join(products, HOST_IN_PRODUCTS, 'Contents/MacOS/Portavoz');
  if (!isFile(hostBinary)) {
    throw new Error(`The host is not where ${HOST_IN_TEST_ROOT} resolves: ${join(products, HOST_IN_PRODUCTS)}`);
  }
  const parsed = loadPlist(readFileSync(runs[0]));
  writeFileSync(runs[0], dumpPlistXml(injectHost(parsed, identifier, {keepVideo})), 'utf8');
  return runs[0];
}

export function main(argv = process.argv.slice(2), {root = ROOT, stdout = process.stdout, stderr = process.stderr} = {}) {
  const [command, arg] = argv;
  if (command === 'host-path') {
    if (!arg || argv.length !== 2) {
      stderr.write('usage: ui_host.mjs host-path <products>\n');
      return 64;
    }
    stdout.write(`${join(arg, HOST_IN_PRODUCTS)}\n`);
    return 0;
  }
  try {
    if (command === 'verify') {
      if (argv.length !== 1) {
        stderr.write('usage: ui_host.mjs verify\n');
        return 64;
      }
      const project = projectSpec(root);
      const problems = contractProblems(project, runnerSpec(root));
      for (const problem of problems) {
        stderr.write(`UI host contract: ${problem}\n`);
      }
      return problems.length > 0 ? 1 : 0;
    }
    if (command === 'info-plist') {
      if (!arg || argv.length !== 2) {
        stderr.write('usage: ui_host.mjs info-plist <output>\n');
        return 64;
      }
      writeFileSync(arg, dumpPlistXml(infoPlist(projectSpec(root))), 'utf8');
      return 0;
    }
    if (command === 'inject') {
      let keepVideo = false;
      let productsArg = arg;
      if (arg === '--keep-video') {
        if (argv.length !== 3 || !argv[2]) {
          stderr.write('usage: ui_host.mjs inject [--keep-video] <products>\n');
          return 64;
        }
        keepVideo = true;
        productsArg = argv[2];
      } else if (!arg || argv.length !== 2) {
        stderr.write('usage: ui_host.mjs inject [--keep-video] <products>\n');
        return 64;
      }
      const project = projectSpec(root);
      const identifier = project.targets.Portavoz.settings.base[HOST_IDENTIFIER_KEY];
      const injected = injectProducts(productsArg, identifier, {keepVideo});
      stdout.write(`Injected the host into ${injected}\n`);
      return 0;
    }
    stderr.write('usage: ui_host.mjs <info-plist|host-path|inject|verify> [arg]\n');
    return 64;
  } catch (error) {
    stderr.write(`${error?.message ?? error}\n`);
    return 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
