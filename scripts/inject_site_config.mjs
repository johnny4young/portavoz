#!/usr/bin/env node
// Fill the deploy-time attributes of site/index.html from the Website workflow's variables.

import {readFileSync, writeFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';

import {isEntryPoint} from './entry_point.mjs';

const POLAR_ATTRIBUTE = 'href="__POLAR_CHECKOUT_PRO__"';
const TURNSTILE_ATTRIBUTE = 'data-turnstile-site-key="__TURNSTILE_SITE_KEY__"';

function escapeAttribute(text) {
  return text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#x27;');
}

// Only the exact attributes change, so the page script's sentinel check survives.
function replaceOnce(html, attribute, value) {
  const parts = html.split(attribute);
  if (parts.length !== 2) {
    throw new Error(`site/index.html must contain ${attribute} exactly once`);
  }
  const name = attribute.slice(0, attribute.indexOf('='));
  return parts.join(`${name}="${escapeAttribute(value)}"`);
}

export function injectSiteConfig(html, env) {
  const checkout = String(env.PUBLIC_POLAR_CHECKOUT_PRO || '').trim();
  if (!checkout.startsWith('https://')) {
    throw new Error('PUBLIC_POLAR_CHECKOUT_PRO must be a non-empty https:// URL');
  }
  const turnstileKey = String(env.PUBLIC_TURNSTILE_SITE_KEY || '').trim();
  return replaceOnce(replaceOnce(html, POLAR_ATTRIBUTE, checkout), TURNSTILE_ATTRIBUTE, turnstileKey);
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
