#!/usr/bin/env node
// Fill the deploy-time attributes of site/index.html from the Website workflow's variables.

import {readFileSync, writeFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

const POLAR_ATTRIBUTE = 'href="__POLAR_CHECKOUT_PRO__"';
const BUNDLE_POLAR_ATTRIBUTE = 'href="__POLAR_CHECKOUT_MAC_BUNDLE__"';
const BUNDLE_CARD_HIDDEN = 'data-mac-bundle-card hidden';
const BUNDLE_CARD_VISIBLE = 'data-mac-bundle-card';
const TURNSTILE_ATTRIBUTE = 'data-turnstile-site-key="__TURNSTILE_SITE_KEY__"';

function escapeAttribute(text) {
  return text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#x27;');
}

function replaceTokenOnce(html, token, replacement) {
  const parts = html.split(token);
  if (parts.length !== 2) {
    throw new Error(`site/index.html must contain ${token} exactly once`);
  }
  return parts.join(replacement);
}

// Only the exact attributes change, so the page script's sentinel check survives.
function replaceOnce(html, attribute, value) {
  const name = attribute.slice(0, attribute.indexOf('='));
  return replaceTokenOnce(html, attribute, `${name}="${escapeAttribute(value)}"`);
}

function isValidPolarBundleUrl(value) {
  if (!value || /\s/.test(value)) return false;
  let parsed;
  try {
    parsed = new URL(value);
  } catch {
    return false;
  }
  return (
    parsed.protocol === 'https:' &&
    parsed.hostname === 'buy.polar.sh' &&
    !parsed.username &&
    !parsed.password &&
    parsed.pathname.length > 1
  );
}

export function injectSiteConfig(html, env) {
  const checkout = String(env.PUBLIC_POLAR_CHECKOUT_PRO || '').trim();
  if (!checkout.startsWith('https://')) {
    throw new Error('PUBLIC_POLAR_CHECKOUT_PRO must be a non-empty https:// URL');
  }
  const bundleCheckout = String(env.PUBLIC_POLAR_CHECKOUT_MAC_BUNDLE || '').trim();
  if (bundleCheckout && !isValidPolarBundleUrl(bundleCheckout)) {
    throw new Error('PUBLIC_POLAR_CHECKOUT_MAC_BUNDLE must be empty or a valid https://buy.polar.sh/... URL');
  }
  const turnstileKey = String(env.PUBLIC_TURNSTILE_SITE_KEY || '').trim();

  let updated = replaceOnce(html, POLAR_ATTRIBUTE, checkout);
  if (bundleCheckout) {
    updated = replaceTokenOnce(updated, BUNDLE_CARD_HIDDEN, BUNDLE_CARD_VISIBLE);
    updated = replaceOnce(updated, BUNDLE_POLAR_ATTRIBUTE, bundleCheckout);
  } else {
    updated = replaceTokenOnce(updated, BUNDLE_CARD_HIDDEN, BUNDLE_CARD_HIDDEN);
    updated = replaceOnce(updated, BUNDLE_POLAR_ATTRIBUTE, '#pricing');
  }
  return replaceOnce(updated, TURNSTILE_ATTRIBUTE, turnstileKey);
}

export function main(path = 'site/index.html', env = process.env) {
  try {
    writeFileSync(path, injectSiteConfig(readFileSync(path, 'utf8'), env), 'utf8');
    return 0;
  } catch (error) {
    process.stderr.write(`inject-site-config: ${error instanceof Error ? error.message : String(error)}\n`);
    return 1;
  }
}

if (isEntryPoint(process.argv[1], fileURLToPath(import.meta.url))) {
  process.exit(main(process.argv[2]));
}
