// Pure-JS synthetic Ed25519 X.509 v3 certificate and provisioning-profile helpers for tests.

import {X509Certificate, generateKeyPairSync, sign} from 'node:crypto';

const OID_BYTES = {
  CN: Buffer.from([0x06, 0x03, 0x55, 0x04, 0x03]),
  C: Buffer.from([0x06, 0x03, 0x55, 0x04, 0x06]),
  L: Buffer.from([0x06, 0x03, 0x55, 0x04, 0x07]),
  ST: Buffer.from([0x06, 0x03, 0x55, 0x04, 0x08]),
  O: Buffer.from([0x06, 0x03, 0x55, 0x04, 0x0a]),
  OU: Buffer.from([0x06, 0x03, 0x55, 0x04, 0x0b]),
  UID: Buffer.from([0x06, 0x0a, 0x09, 0x92, 0x26, 0x89, 0x93, 0xf2, 0x2c, 0x64, 0x01, 0x01]),
};

// Ed25519 signature AlgorithmIdentifier: SEQUENCE { OID 1.3.101.112 } (no parameters).
const ED25519_ALG_ID = Buffer.from([0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70]);

function derLength(length) {
  if (length < 0x80) return Buffer.from([length]);
  const bytes = [];
  let remaining = length;
  while (remaining > 0) {
    bytes.unshift(remaining & 0xff);
    remaining >>= 8;
  }
  return Buffer.from([0x80 | bytes.length, ...bytes]);
}

function derTag(tag, content) {
  const buf = Buffer.isBuffer(content) ? content : Buffer.concat(content);
  return Buffer.concat([Buffer.from([tag]), derLength(buf.length), buf]);
}

function derInteger(value) {
  let hex = BigInt(value).toString(16);
  if (hex.length % 2 === 1) hex = `0${hex}`;
  let bytes = Buffer.from(hex, 'hex');
  if (bytes[0] & 0x80) {
    bytes = Buffer.concat([Buffer.from([0x00]), bytes]);
  }
  return derTag(0x02, bytes);
}

function derTime(dateInput) {
  const date = dateInput instanceof Date ? dateInput : new Date(dateInput);
  if (!Number.isFinite(date.getTime())) {
    throw new Error(`Invalid certificate date: ${dateInput}`);
  }
  const pad = n => String(n).padStart(2, '0');
  const year = date.getUTCFullYear();
  const body =
    `${pad(date.getUTCMonth() + 1)}${pad(date.getUTCDate())}`
    + `${pad(date.getUTCHours())}${pad(date.getUTCMinutes())}${pad(date.getUTCSeconds())}Z`;
  if (year >= 1950 && year <= 2049) {
    return derTag(0x17, Buffer.from(`${pad(year % 100)}${body}`, 'ascii'));
  }
  return derTag(0x18, Buffer.from(`${String(year).padStart(4, '0')}${body}`, 'ascii'));
}

function derName(rdns) {
  const sets = rdns.map(([key, value]) => {
    const oid = OID_BYTES[key];
    if (!oid) throw new Error(`Unsupported RDN key in test fixture: ${key}`);
    const strTag = key === 'C' ? 0x13 : 0x0c;
    const atv = derTag(0x30, [oid, derTag(strTag, Buffer.from(value, 'utf8'))]);
    return derTag(0x31, atv);
  });
  return derTag(0x30, sets);
}

let nextSerial = 1000n;

export const G2_ISSUER_RDNS = [
  ['CN', 'Developer ID Certification Authority'],
  ['OU', 'G2'],
  ['O', 'Apple Inc.'],
  ['C', 'US'],
];

export const LEGACY_ISSUER_RDNS = [
  ['CN', 'Developer ID Certification Authority'],
  ['OU', 'Apple Certification Authority'],
  ['O', 'Apple Inc.'],
  ['C', 'US'],
];

export const WWDR_ISSUER_RDNS = [
  ['CN', 'Apple Worldwide Developer Relations Certification Authority'],
  ['OU', 'G3'],
  ['O', 'Apple Inc.'],
  ['C', 'US'],
];

export function makeSyntheticCertificate({
  subject = [
    ['UID', 'TEAMID1234'],
    ['CN', 'Developer ID Application: Fixture (TEAMID1234)'],
    ['OU', 'TEAMID1234'],
    ['O', 'Fixture'],
    ['C', 'US'],
  ],
  issuer = G2_ISSUER_RDNS,
  notBefore = '2026-01-01T00:00:00Z',
  notAfter = '2031-01-01T00:00:00Z',
  serialNumber = null,
} = {}) {
  const {publicKey, privateKey} = generateKeyPairSync('ed25519');
  const spkiDer = publicKey.export({type: 'spki', format: 'der'});
  const serial = serialNumber === null ? (nextSerial += 1n) : BigInt(serialNumber);

  const tbs = derTag(0x30, [
    derTag(0xa0, derInteger(2)),
    derInteger(serial),
    ED25519_ALG_ID,
    derName(issuer),
    derTag(0x30, [derTime(notBefore), derTime(notAfter)]),
    derName(subject),
    spkiDer,
  ]);
  const signature = sign(null, tbs, privateKey);
  const certDer = derTag(0x30, [
    tbs,
    ED25519_ALG_ID,
    derTag(0x03, Buffer.concat([Buffer.from([0x00]), signature])),
  ]);
  const pemLines = certDer.toString('base64').match(/.{1,64}/g) ?? [];
  const pem = `-----BEGIN CERTIFICATE-----\n${pemLines.join('\n')}\n-----END CERTIFICATE-----\n`;
  const cert = new X509Certificate(certDer);
  const sha1 = cert.fingerprint.replace(/:/g, '').toUpperCase();
  const cnEntry = subject.find(([key]) => key === 'CN');
  const name = cnEntry ? cnEntry[1] : '';
  return {der: certDer, pem, cert, sha1, name};
}

export function makeProvisioningProfilePlist({
  developerCertificates = [],
  expirationDate = '2031-01-01T00:00:00Z',
  teamIdentifier = 'TEAMID1234',
  appId = 'TEAMID1234.app.portavoz.mac',
} = {}) {
  const certDataTags = developerCertificates
    .map(cert => `\t\t<data>${(Buffer.isBuffer(cert) ? cert : cert.der).toString('base64')}</data>`)
    .join('\n');
  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
    '<plist version="1.0">',
    '<dict>',
    '\t<key>DeveloperCertificates</key>',
    developerCertificates.length > 0 ? `\t<array>\n${certDataTags}\n\t</array>` : '\t<array/>',
    '\t<key>Entitlements</key>',
    '\t<dict>',
    `\t\t<key>com.apple.application-identifier</key><string>${appId}</string>`,
    `\t\t<key>com.apple.developer.team-identifier</key><string>${teamIdentifier}</string>`,
    '\t</dict>',
    `\t<key>ExpirationDate</key><date>${expirationDate}</date>`,
    '</dict>',
    '</plist>',
    '',
  ].join('\n');
}

export function formatFindIdentityOutput(entries) {
  const matchingLines = entries.map((entry, index) => {
    const suffix = entry.status ? ` (${entry.status})` : '';
    return `  ${index + 1}) ${entry.sha1} "${entry.name}"${suffix}`;
  });
  const validEntries = entries.filter(entry => entry.valid !== false && !entry.status);
  const validLines = validEntries.map((entry, index) => `  ${index + 1}) ${entry.sha1} "${entry.name}"`);
  return [
    '',
    'Policy: Code Signing',
    '  Matching identities',
    ...matchingLines,
    `     ${entries.length} identities found`,
    '',
    '  Valid identities only',
    ...validLines,
    `     ${validEntries.length} valid identities found`,
    '',
  ].join('\n');
}
