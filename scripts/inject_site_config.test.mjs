import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

import {injectSiteConfig} from './inject_site_config.mjs';

const SITE = readFileSync(new URL('../site/index.html', import.meta.url), 'utf8');
const env = {PUBLIC_POLAR_CHECKOUT_PRO: 'https://buy.polar.sh/pro?a=1&b=2', PUBLIC_TURNSTILE_SITE_KEY: '0x4AAAAAAATEST'};

test('fills only the checkout link and the form site key, escaped', () => {
  const html = injectSiteConfig(SITE, env);
  assert.match(html, /href="https:\/\/buy\.polar\.sh\/pro\?a=1&amp;b=2"/);
  assert.match(html, /data-turnstile-site-key="0x4AAAAAAATEST"/);
  assert.match(html, /rawKey !== "__TURNSTILE_SITE_KEY__"/, 'the page script sentinel must survive');
  assert.match(injectSiteConfig(SITE, {...env, PUBLIC_TURNSTILE_SITE_KEY: '"><x'}), /data-turnstile-site-key="&quot;&gt;&lt;x"/);
  assert.match(html, /data-mac-bundle-card hidden/);
  assert.match(html, /class="pricing-cta pricing-bundle-cta" href="#pricing"/);
  assert.doesNotMatch(html, /__POLAR_CHECKOUT_MAC_BUNDLE__/);
});

test('reveals and escapes the Mac bundle card when PUBLIC_POLAR_CHECKOUT_MAC_BUNDLE is valid', () => {
  const html = injectSiteConfig(SITE, {
    ...env,
    PUBLIC_POLAR_CHECKOUT_MAC_BUNDLE: 'https://buy.polar.sh/polar_cl_bundle?a=1&b="2"',
  });
  assert.doesNotMatch(html, /data-mac-bundle-card hidden/);
  assert.match(html, /class="pricing-bundle" data-mac-bundle-card>/);
  assert.match(html, /href="https:\/\/buy\.polar\.sh\/polar_cl_bundle\?a=1&amp;b=&quot;2&quot;"/);
  assert.doesNotMatch(html, /__POLAR_CHECKOUT_MAC_BUNDLE__/);
});

test('keeps the Mac bundle card hidden and safe when PUBLIC_POLAR_CHECKOUT_MAC_BUNDLE is empty', () => {
  for (const bundle of [undefined, '', '   ']) {
    const html = injectSiteConfig(SITE, {...env, PUBLIC_POLAR_CHECKOUT_MAC_BUNDLE: bundle});
    assert.match(html, /data-mac-bundle-card hidden/);
    assert.match(html, /class="pricing-cta pricing-bundle-cta" href="#pricing"/);
    assert.doesNotMatch(html, /__POLAR_CHECKOUT_MAC_BUNDLE__/);
  }
});

test('an unset site key leaves the form on its RSS fallback', () => {
  assert.match(injectSiteConfig(SITE, {...env, PUBLIC_TURNSTILE_SITE_KEY: undefined}), /data-turnstile-site-key=""/);
});

test('fails closed without an https checkout, invalid bundle URL, or required markup', () => {
  for (const url of ['', 'http://buy.polar.sh/pro']) {
    assert.throws(() => injectSiteConfig(SITE, {...env, PUBLIC_POLAR_CHECKOUT_PRO: url}), /https:\/\//);
  }
  for (const bundle of [
    'http://buy.polar.sh/polar_cl_bundle',
    'https://evil.example/polar_cl_bundle',
    'https://buy.polar.sh/',
    'https://buy.polar.sh',
    'https://user:pass@buy.polar.sh/polar_cl_bundle',
    'https://buy.polar.sh/polar cl',
    'not-a-url',
  ]) {
    assert.throws(
      () => injectSiteConfig(SITE, {...env, PUBLIC_POLAR_CHECKOUT_MAC_BUNDLE: bundle}),
      /buy\.polar\.sh/,
    );
  }
  for (const token of [
    'href="__POLAR_CHECKOUT_PRO__"',
    'href="__POLAR_CHECKOUT_MAC_BUNDLE__"',
    'data-mac-bundle-card hidden',
    'data-turnstile-site-key="__TURNSTILE_SITE_KEY__"',
  ]) {
    assert.throws(() => injectSiteConfig(SITE.replace(token, ''), env), /exactly once/);
  }
});
