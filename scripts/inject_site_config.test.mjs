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
});

test('an unset site key leaves the form on its RSS fallback', () => {
  assert.match(injectSiteConfig(SITE, {...env, PUBLIC_TURNSTILE_SITE_KEY: undefined}), /data-turnstile-site-key=""/);
});

test('fails closed without an https checkout or either attribute', () => {
  for (const url of ['', 'http://buy.polar.sh/pro']) {
    assert.throws(() => injectSiteConfig(SITE, {...env, PUBLIC_POLAR_CHECKOUT_PRO: url}), /https:\/\//);
  }
  for (const attribute of ['href="__POLAR_CHECKOUT_PRO__"', 'data-turnstile-site-key="__TURNSTILE_SITE_KEY__"']) {
    assert.throws(() => injectSiteConfig(SITE.replace(attribute, ''), env), /exactly once/);
  }
});
