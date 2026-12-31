#!/usr/bin/env node
// Validate the exact signed Sparkle feed produced for one Portavoz release.

import {createPublicKey, verify} from 'node:crypto';
import {lstatSync, readFileSync} from 'node:fs';
import {basename} from 'node:path';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

export const BUNDLE_IDENTIFIER = 'app.portavoz.mac';
export const SPARKLE_NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle";
export const MAXIMUM_APPCAST_BYTES = 1_048_576;
// Must match LSMinimumSystemVersion, so Sparkle never offers the update to an older Mac.
export const MINIMUM_SYSTEM_VERSION = "15.0";

const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');
const SIGNATURE_MARKER = '<!-- sparkle-signatures:';
// The exact block Sparkle's generate_appcast appends; anything else was edited by hand.
const SIGNATURE_BLOCK = /<!-- sparkle-signatures:\nedSignature: (\S+)\nlength: (\d+)\n-->[ \t\r\n]*$/;

export class AppcastValidationError extends Error {}

function decodeXmlEntities(text) {
  const stray = /&(?!(?:#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);)/.exec(text);
  if (stray) {
    throw new Error(`Bare '&' or undefined entity near: ${text.slice(stray.index, stray.index + 12)}`);
  }
  return text.replace(/&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);/g, (_m, entity) => {
    if (entity === 'amp') return '&';
    if (entity === 'lt') return '<';
    if (entity === 'gt') return '>';
    if (entity === 'quot') return '"';
    if (entity === 'apos') return "'";
    const codePoint = entity.startsWith('#x')
      ? Number.parseInt(entity.slice(2), 16)
      : Number.parseInt(entity.slice(1), 10);
    if (!isXmlChar(codePoint)) {
      throw new Error(`Invalid numeric entity: &${entity};`);
    }
    return String.fromCodePoint(codePoint);
  });
}

function isXmlChar(codePoint) {
  return Number.isInteger(codePoint) && (
    codePoint === 0x9 || codePoint === 0xa || codePoint === 0xd
    || (codePoint >= 0x20 && codePoint <= 0xd7ff)
    || (codePoint >= 0xe000 && codePoint <= 0xfffd)
    || (codePoint >= 0x10000 && codePoint <= 0x10ffff));
}

function splitQName(name) {
  const colon = name.indexOf(':');
  if (colon === -1) {
    return {prefix: '', localName: name};
  }
  if (colon === 0 || colon === name.length - 1 || name.indexOf(':', colon + 1) !== -1) {
    throw new Error(`Invalid qualified name: ${name}`);
  }
  return {prefix: name.slice(0, colon), localName: name.slice(colon + 1)};
}

function resolveQName(name, namespaces, isAttribute) {
  const {prefix, localName} = splitQName(name);
  if (!prefix) {
    return {namespace: isAttribute ? '' : (namespaces.get('') ?? ''), localName};
  }
  if (prefix === 'xml') {
    return {namespace: 'http://www.w3.org/XML/1998/namespace', localName};
  }
  if (!namespaces.has(prefix)) {
    throw new Error(`Undeclared namespace prefix: ${prefix}`);
  }
  return {namespace: namespaces.get(prefix), localName};
}

function parseAttributes(raw) {
  const attrs = [];
  const seen = new Set();
  let pos = 0;
  while (pos < raw.length) {
    while (pos < raw.length && /\s/.test(raw[pos])) pos += 1;
    if (pos >= raw.length) break;
    const nameMatch = /^[A-Za-z_][A-Za-z0-9._:-]*/.exec(raw.slice(pos));
    if (!nameMatch) {
      throw new Error(`Malformed attribute near: ${raw.slice(pos, pos + 20)}`);
    }
    const name = nameMatch[0];
    if (seen.has(name)) {
      throw new Error(`Duplicate attribute: ${name}`);
    }
    seen.add(name);
    pos += name.length;
    while (pos < raw.length && /\s/.test(raw[pos])) pos += 1;
    if (raw[pos] !== '=') {
      throw new Error(`Expected '=' after attribute ${name}`);
    }
    pos += 1;
    while (pos < raw.length && /\s/.test(raw[pos])) pos += 1;
    const quote = raw[pos];
    if (quote !== '"' && quote !== "'") {
      throw new Error(`Expected quoted value for attribute ${name}`);
    }
    pos += 1;
    const end = raw.indexOf(quote, pos);
    if (end === -1) {
      throw new Error(`Unterminated attribute value for ${name}`);
    }
    const rawValue = raw.slice(pos, end);
    if (rawValue.includes('<')) {
      throw new Error(`Unescaped '<' in attribute ${name}`);
    }
    const value = decodeXmlEntities(rawValue);
    attrs.push([name, value]);
    pos = end + 1;
    if (pos < raw.length && !/\s/.test(raw[pos])) {
      throw new Error(`Missing whitespace after attribute ${name}`);
    }
  }
  return attrs;
}

export function parseXml(xmlText) {
  const text = xmlText.startsWith('\uFEFF') ? xmlText.slice(1) : xmlText;
  const stack = [];
  let root = null;
  let pos = 0;

  while (pos < text.length) {
    const lt = text.indexOf('<', pos);
    if (lt === -1) {
      const trailing = text.slice(pos);
      if (trailing.trim() !== '') {
        if (stack.length === 0) {
          throw new Error('Unexpected text outside root element');
        }
        stack[stack.length - 1].text += decodeXmlEntities(trailing);
      }
      break;
    }

    if (lt > pos) {
      const chunk = text.slice(pos, lt);
      if (stack.length === 0) {
        if (chunk.trim() !== '') {
          throw new Error('Unexpected text before root element');
        }
      } else {
        stack[stack.length - 1].text += decodeXmlEntities(chunk);
      }
    }

    if (text.startsWith('<!--', lt)) {
      const end = text.indexOf('-->', lt + 4);
      if (end === -1) throw new Error('Unterminated XML comment');
      if (text.slice(lt + 4, end).includes('--') || (end > lt + 4 && text[end - 1] === '-')) {
        throw new Error("'--' is not allowed inside an XML comment");
      }
      pos = end + 3;
      continue;
    }

    if (text.startsWith('<![CDATA[', lt)) {
      if (stack.length === 0) throw new Error('CDATA outside root element');
      const end = text.indexOf(']]>', lt + 9);
      if (end === -1) throw new Error('Unterminated CDATA section');
      stack[stack.length - 1].text += text.slice(lt + 9, end);
      pos = end + 3;
      continue;
    }

    if (text.startsWith('<?', lt)) {
      const end = text.indexOf('?>', lt + 2);
      if (end === -1) throw new Error('Unterminated processing instruction');
      if (/^<\?xml(?:\s|\?>)/i.test(text.slice(lt, end + 2)) && lt !== 0) {
        throw new Error('XML declaration must start the document');
      }
      pos = end + 2;
      continue;
    }

    if (text.startsWith('<!DOCTYPE', lt)) {
      const end = text.indexOf('>', lt + 9);
      if (end === -1) throw new Error('Unterminated DOCTYPE');
      pos = end + 1;
      continue;
    }

    if (text.startsWith('</', lt)) {
      const gt = text.indexOf('>', lt + 2);
      if (gt === -1) throw new Error('Unterminated closing tag');
      const rawName = text.slice(lt + 2, gt).trim();
      if (stack.length === 0) {
        throw new Error(`Unexpected closing tag </${rawName}>`);
      }
      const current = stack.pop();
      if (current.rawName !== rawName) {
        throw new Error(`Mismatched closing tag </${rawName}> for <${current.rawName}>`);
      }
      pos = gt + 1;
      continue;
    }

    // Start or self-closing tag: scan past quoted attribute values to find '>'.
    let cursor = lt + 1;
    let quote = null;
    while (cursor < text.length) {
      const ch = text[cursor];
      if (quote) {
        if (ch === quote) quote = null;
      } else if (ch === '"' || ch === "'") {
        quote = ch;
      } else if (ch === '>') {
        break;
      }
      cursor += 1;
    }
    if (cursor >= text.length) {
      throw new Error('Unterminated start tag');
    }

    let inner = text.slice(lt + 1, cursor).trim();
    const selfClosing = inner.endsWith('/');
    if (selfClosing) {
      inner = inner.slice(0, -1).trimEnd();
    }
    const nameMatch = /^([A-Za-z_][A-Za-z0-9._:-]*)([\s\S]*)$/.exec(inner);
    if (!nameMatch) {
      throw new Error(`Invalid tag syntax near: <${inner.slice(0, 20)}>`);
    }
    const rawName = nameMatch[1];
    const rawAttrs = nameMatch[2];
    const parsedAttrs = parseAttributes(rawAttrs);

    const parent = stack.length > 0 ? stack[stack.length - 1] : null;
    const namespaces = new Map(parent ? parent.namespaces : []);
    for (const [attrName, attrValue] of parsedAttrs) {
      if (attrName === 'xmlns') {
        namespaces.set('', attrValue);
      } else if (attrName.startsWith('xmlns:')) {
        namespaces.set(attrName.slice(6), attrValue);
      }
    }

    const {namespace, localName} = resolveQName(rawName, namespaces, false);
    const attributes = new Map();
    for (const [attrName, attrValue] of parsedAttrs) {
      if (attrName === 'xmlns' || attrName.startsWith('xmlns:')) continue;
      const resolved = resolveQName(attrName, namespaces, true);
      const key = resolved.namespace
        ? `{${resolved.namespace}}${resolved.localName}`
        : resolved.localName;
      if (attributes.has(key)) {
        throw new Error(`Duplicate expanded attribute: ${key}`);
      }
      attributes.set(key, attrValue);
    }

    const element = {
      rawName,
      namespace,
      localName,
      attributes,
      children: [],
      text: '',
      namespaces,
    };

    if (parent) {
      parent.children.push(element);
    } else {
      if (root !== null) {
        throw new Error('Multiple root elements in XML');
      }
      root = element;
    }

    if (!selfClosing) {
      stack.push(element);
    }
    pos = cursor + 1;
  }

  if (stack.length > 0) {
    throw new Error(`Unclosed element <${stack[stack.length - 1].rawName}>`);
  }
  if (!root) {
    throw new Error('Empty XML document');
  }
  return root;
}

function childElements(node, localName, namespace = '') {
  return node.children.filter(
    child => child.localName === localName && child.namespace === namespace,
  );
}

function findChildText(node, localName, namespace = '') {
  const match = node.children.find(
    child => child.localName === localName && child.namespace === namespace,
  );
  return match ? match.text : null;
}

function decodeStrictBase64(value) {
  if (typeof value !== 'string' || value.length === 0 || value.length % 4 !== 0) {
    return null;
  }
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(value)) {
    return null;
  }
  const decoded = Buffer.from(value, 'base64');
  if (decoded.toString('base64') !== value) {
    return null;
  }
  return decoded;
}

export function requireRegularFile(filePath, label) {
  let stat;
  try {
    stat = lstatSync(filePath);
  } catch (error) {
    if (error && error.code === 'ENOENT') {
      throw new AppcastValidationError(`${label} not found: ${filePath}`);
    }
    throw new AppcastValidationError(`${label} cannot be inspected: ${filePath}`);
  }
  if (stat.isSymbolicLink()) {
    throw new AppcastValidationError(`${label} must not be a symbolic link`);
  }
  if (!stat.isFile()) {
    throw new AppcastValidationError(`${label} must be a regular file: ${filePath}`);
  }
  return stat;
}

function loadEd25519PublicKey(publicKeyPath) {
  requireRegularFile(publicKeyPath, 'Sparkle public key');
  const rawKey = decodeStrictBase64(readFileSync(publicKeyPath, 'latin1').trim());
  if (rawKey?.length !== 32) {
    throw new AppcastValidationError('Sparkle public key must be a 32-byte base64 EdDSA key');
  }
  return createPublicKey({key: Buffer.concat([ED25519_SPKI_PREFIX, rawKey]), format: 'der', type: 'spki'});
}

function verifiedFeedContent(rawBytes, publicKey) {
  // latin1 keeps one character per byte, so string offsets are byte offsets.
  const text = rawBytes.toString('latin1');
  const block = text.match(SIGNATURE_BLOCK);
  if (!block || text.indexOf(SIGNATURE_MARKER) !== block.index) {
    throw new AppcastValidationError('release appcast must end with exactly one sparkle-signatures block');
  }
  const [, edSignature, length] = block;
  if (Number(length) !== block.index) {
    throw new AppcastValidationError('release appcast sparkle-signatures length does not match signed byte count');
  }
  const signature = decodeStrictBase64(edSignature);
  if (signature?.length !== 64) {
    throw new AppcastValidationError('release appcast sparkle-signatures edSignature is malformed');
  }
  const content = rawBytes.subarray(0, block.index);
  if (!verify(null, content, publicKey, signature)) {
    throw new AppcastValidationError('release appcast EdDSA signature verification failed');
  }
  return content;
}

function validateSignedAppcast({
  appcastPath,
  version,
  build,
  dmgPath,
  notesPath,
  publicKeyPath,
  cask,
}) {
  if (
    cask
    && (
      typeof version !== 'string'
      || !/^(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)$/.test(version)
    )
  ) {
    throw new AppcastValidationError('release version must match <major>.<minor>.<patch>');
  }
  const appcastStat = requireRegularFile(appcastPath, 'release appcast');
  const dmgStat = requireRegularFile(dmgPath, 'release DMG');
  const publicKey = loadEd25519PublicKey(publicKeyPath);
  if (appcastStat.size <= 0 || appcastStat.size > MAXIMUM_APPCAST_BYTES) {
    throw new AppcastValidationError('release appcast has an invalid byte size');
  }
  if (dmgStat.size <= 0) {
    throw new AppcastValidationError('release DMG is empty');
  }

  const content = verifiedFeedContent(readFileSync(appcastPath), publicKey);

  let root;
  try {
    const rawXml = new TextDecoder('utf-8', {fatal: true}).decode(content);
    root = parseXml(rawXml);
  } catch {
    throw new AppcastValidationError('release appcast is not valid XML');
  }

  if (root.localName !== 'rss') {
    throw new AppcastValidationError('release appcast root element must be rss');
  }
  const channels = childElements(root, 'channel');
  if (channels.length !== 1) {
    throw new AppcastValidationError('release appcast must contain exactly one channel');
  }
  const channel = channels[0];
  const bundleIdentifiers = childElements(channel, 'bundleIdentifier', SPARKLE_NAMESPACE);
  if (bundleIdentifiers.length !== 1 || bundleIdentifiers[0].text.trim() !== BUNDLE_IDENTIFIER) {
    throw new AppcastValidationError(
      `release appcast must declare exactly one sparkle:bundleIdentifier equal to ${BUNDLE_IDENTIFIER}`,
    );
  }

  const items = childElements(channel, 'item');
  if (items.length !== 1) {
    throw new AppcastValidationError('release appcast must contain exactly one item');
  }

  const item = items[0];
  const actualVersion = findChildText(item, 'shortVersionString', SPARKLE_NAMESPACE);
  const actualBuild = findChildText(item, 'version', SPARKLE_NAMESPACE);
  if (actualVersion !== version || (!cask && actualBuild !== build)) {
    throw new AppcastValidationError(
      'release appcast version/build does not match the requested release',
    );
  }
  if (cask && !actualBuild?.trim()) {
    throw new AppcastValidationError('release appcast is missing sparkle:version');
  }
  const minimumSystem = findChildText(item, 'minimumSystemVersion', SPARKLE_NAMESPACE);
  if (minimumSystem !== MINIMUM_SYSTEM_VERSION) {
    throw new AppcastValidationError(
      `release appcast must require macOS ${MINIMUM_SYSTEM_VERSION} or newer`,
    );
  }

  if (!cask) {
    // Embedded, so an updater never has to fetch notes from a file the release does not attach.
    requireRegularFile(notesPath, 'release notes');
    let expectedNotes;
    try {
      expectedNotes = new TextDecoder('utf-8', {fatal: true})
        .decode(readFileSync(notesPath))
        .trim();
    } catch {
      throw new AppcastValidationError('release notes cannot be read');
    }
    const actualDescription = (findChildText(item, 'description') ?? '').trim();
    if (!expectedNotes || actualDescription !== expectedNotes) {
      throw new AppcastValidationError('release appcast does not embed the release notes');
    }
  }

  const enclosures = childElements(item, 'enclosure');
  if (enclosures.length !== 1) {
    throw new AppcastValidationError('release appcast item must contain exactly one enclosure');
  }
  const enclosure = enclosures[0];
  const expectedUrl =
    `https://github.com/johnny4young/portavoz/releases/latest/download/${basename(dmgPath)}`;
  if (enclosure.attributes.get('url') !== expectedUrl) {
    throw new AppcastValidationError(
      'release appcast enclosure URL does not match the requested DMG',
    );
  }
  if (enclosure.attributes.get('length') !== String(dmgStat.size)) {
    throw new AppcastValidationError(
      'release appcast enclosure length does not match the requested DMG',
    );
  }

  const signature = enclosure.attributes.get(`{${SPARKLE_NAMESPACE}}edSignature`);
  if (!signature) {
    throw new AppcastValidationError('release appcast enclosure is not signed');
  }
  const decodedSignature = decodeStrictBase64(signature);
  if (!decodedSignature || decodedSignature.length !== 64) {
    throw new AppcastValidationError(
      'release appcast enclosure has a malformed EdDSA signature',
    );
  }
  if (!verify(null, readFileSync(dmgPath), publicKey, decodedSignature)) {
    throw new AppcastValidationError('release appcast enclosure signature does not match the release DMG');
  }
}

export function validateAppcast(appcastPath, version, build, dmgPath, notesPath, publicKeyPath) {
  validateSignedAppcast({
    appcastPath,
    version,
    build,
    dmgPath,
    notesPath,
    publicKeyPath,
    cask: false,
  });
}

export function validateCaskAppcast(appcastPath, version, dmgPath, publicKeyPath) {
  validateSignedAppcast({
    appcastPath,
    version,
    dmgPath,
    publicKeyPath,
    cask: true,
  });
}

export function parseArgs(argv) {
  const options = Object.create(null);
  const flags = ['--appcast', '--version', '--build', '--dmg', '--notes', '--public-key'];
  const setOption = (key, value) => {
    if (Object.hasOwn(options, key)) {
      throw new AppcastValidationError(`duplicate option --${key}`);
    }
    options[key] = value;
  };
  for (let i = 0; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--cask') {
      setOption('cask', true);
      continue;
    }
    if (flags.includes(token)) {
      if (i + 1 >= argv.length) {
        throw new AppcastValidationError(`missing value for ${token}`);
      }
      setOption(token.slice(2), argv[i + 1]);
      i += 1;
      continue;
    }
    const matched = flags.find(flag => token.startsWith(`${flag}=`));
    if (matched) {
      setOption(matched.slice(2), token.slice(matched.length + 1));
      continue;
    }
    throw new AppcastValidationError(`unexpected argument: ${token}`);
  }
  if (options.cask && (options.build !== undefined || options.notes !== undefined)) {
    throw new AppcastValidationError('--build/--notes cannot be used with --cask');
  }
  const requiredFlags = options.cask
    ? ['appcast', 'version', 'dmg', 'public-key']
    : ['appcast', 'version', 'build', 'dmg', 'notes', 'public-key'];
  for (const required of requiredFlags) {
    if (!options[required]) {
      throw new AppcastValidationError(`missing required option --${required}`);
    }
  }
  return options;
}

export function main(argv = process.argv.slice(2)) {
  try {
    const options = parseArgs(argv);
    if (options.cask) {
      validateCaskAppcast(
        options.appcast,
        options.version,
        options.dmg,
        options['public-key'],
      );
      process.stdout.write(
        `Verified signed release DMG for ${options.version} against appcast.\n`,
      );
    } else {
      validateAppcast(
        options.appcast,
        options.version,
        options.build,
        options.dmg,
        options.notes,
        options['public-key'],
      );
      process.stdout.write(
        `Verified signed release appcast for ${options.version} (${options.build}).\n`,
      );
    }
    return 0;
  } catch (error) {
    process.stderr.write(`error: ${error instanceof Error ? error.message : String(error)}\n`);
    return 64;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exit(main());
}
