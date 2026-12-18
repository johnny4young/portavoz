// No browser package or network: execute the actual shipped inline script.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '..', '..', 'site', 'index.html'), 'utf8');
const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)];
assert.equal(scripts.length, 1, 'expected exactly one inline site script');
const script = scripts[0][1];
// A test left awaiting a promise that never settles drains the event loop and
// would otherwise exit 0; only a completed run with no failures clears this.
process.exitCode = 1;
let completed = false;
process.on('exit', () => { if (!completed) console.error('FAIL site interaction tests did not complete'); });
function setup({readFails = false, writeFails = false, storageDenied = false, saved = null, clipboard, turnstileSiteKey = null, fetchImpl = null} = {}) {
  function element(attributes = {}) {
    const events = {}, classes = new Set();
    return {events, hidden: true, innerHTML: '', value: '', checked: false, disabled: false, style: {},
      focus() { document.activeElement = this; },
      addEventListener: (event, callback) => { events[event] = callback; },
      getAttribute: key => attributes[key],
      setAttribute: (key, value) => { attributes[key] = value; },
      removeAttribute: key => { delete attributes[key]; },
      classList: {add: key => classes.add(key), remove: key => classes.delete(key), contains: key => classes.has(key)}};
  }
  const root = element({'data-lang': 'es', lang: 'es'}), en = element({'data-lang-val': 'en'});
  const hint = element(), brew = element(), lb = element(), image = element(), close = element();
  const thumb = element({'data-full': 'fixture.png'}), thumb2 = element({'data-full': 'second.png'});
  const updatesForm = turnstileSiteKey !== null ? element({'data-turnstile-site-key': turnstileSiteKey}) : null;
  const updatesEmail = updatesForm ? element({'data-placeholder-es': 'tu@correo.com', 'data-placeholder-en': 'you@example.com'}) : null;
  const updatesCrossPromo = updatesForm ? element() : null;
  const updatesSubmit = updatesForm ? element() : null;
  const updatesTurnstile = updatesForm ? element() : null;
  const updatesStatus = updatesForm ? element() : null;
  const appendedScripts = [];
  brew.querySelector = () => hint;
  thumb.querySelector = () => element({alt: 'Fixture image'});
  thumb2.querySelector = () => element({alt: 'Second image'});
  // The browser owns modal focus, inertness and Escape; the double models only
  // what the script relies on: autofocus on open and one queued close event.
  Object.assign(lb, {open: false,
    showModal() { this.open = true; close.focus(); },
    close() { if (!this.open) return; this.open = false; return Promise.resolve().then(() => this.events.close()); }});
  const ids = {brew, lightbox: lb, lbImg: image,
    updatesForm, updatesEmail, updatesCrossPromo, updatesSubmit, updatesTurnstile, updatesStatus};
  const document = Object.assign(element(), {documentElement: root, body: {style: {}},
    head: {appendChild: node => { appendedScripts.push(node); return node; }},
    createElement: tag => ({tagName: tag.toUpperCase()}),
    getElementById: key => ids[key], querySelectorAll: selector => selector === '.thumb' ? [thumb, thumb2] : [en]});
  const timers = new Map(), delays = new Map(); let timerID = 0;
  const storage = {
    getItem: () => { if (readFails) throw Error('blocked read'); return saved; },
    setItem: () => { if (writeFails) throw Error('blocked write'); }};
  const context = {document, navigator: {clipboard}, fetch: fetchImpl || undefined,
    setTimeout: (callback, delay) => { timers.set(++timerID, callback); delays.set(timerID, delay); return timerID; },
    clearTimeout: id => timers.delete(id)};
  // Some browsers throw SecurityError from the localStorage accessor itself.
  Object.defineProperty(context, 'localStorage', {get: () => { if (storageDenied) throw Error('SecurityError'); return storage; }});
  vm.runInNewContext(script, context);
  return {root, en, hint, brew, lb, image, close, thumb, thumb2, document, timers, delays, context,
    updatesForm, updatesEmail, updatesCrossPromo, updatesSubmit, updatesTurnstile, updatesStatus, appendedScripts};
}
async function tests() {
  const failures = [];
  async function test(name, work) {
    try { await work(); console.log('PASS ' + name); }
    catch (error) { failures.push(name); console.error('FAIL ' + name + ': ' + error.message); }
  }
  await test('denied storage read does not disable controls', () => {
    const s = setup({readFails: true}); s.en.events.click();
    assert.equal(s.root.getAttribute('lang'), 'en'); s.thumb.events.click(); assert.equal(s.lb.open, true);
  });
  await test('denied storage write preserves current language and controls', () => {
    const s = setup({writeFails: true}); s.en.events.click();
    assert.equal(s.root.getAttribute('lang'), 'en'); s.thumb.events.click(); assert.equal(s.lb.open, true);
  });
  await test('throwing storage accessor does not disable controls', () => {
    const s = setup({storageDenied: true});
    assert.equal(s.root.getAttribute('lang'), 'es'); s.en.events.click();
    assert.equal(s.root.getAttribute('lang'), 'en'); s.thumb.events.click(); assert.equal(s.lb.open, true);
  });
  await test('valid saved language is restored; invalid language ignored', () => {
    assert.equal(setup({saved: 'en'}).root.getAttribute('lang'), 'en');
    assert.equal(setup({saved: 'xx'}).root.getAttribute('lang'), 'es');
  });
  await test('copy stays pending and coalesces repeats until fulfillment', async () => {
    let finish, calls = 0;
    const s = setup({clipboard: {writeText: text => { calls++; assert.equal(text, 'brew install --cask johnny4young/tap/portavoz'); return new Promise(resolve => { finish = resolve; }); }}});
    const pending = s.brew.events.click();
    assert.equal(s.brew.classList.contains('copied'), false);
    assert.equal(s.brew.disabled, false, 'disabling the focused button would drop keyboard focus');
    assert.equal(s.brew.getAttribute('aria-busy'), 'true');
    await s.brew.events.click(); assert.equal(calls, 1);
    finish(); await pending;
    assert.equal(s.brew.classList.contains('copied'), true); assert.equal(s.brew.getAttribute('aria-busy'), 'false');
    assert.match(s.hint.innerHTML, /copiado/); assert.match(s.hint.innerHTML, /copied/);
    for (const callback of s.timers.values()) callback();
    assert.equal(s.brew.classList.contains('copied'), false);
  });
  await test('rejected clipboard reports failure and allows retry', async () => {
    let fails = true;
    const s = setup({clipboard: {writeText: () => fails ? Promise.reject(Error('permission denied')) : Promise.resolve()}});
    await s.brew.events.click(); assert.equal(s.brew.classList.contains('copied'), false);
    assert.match(s.hint.innerHTML, /manually/); assert.match(s.hint.innerHTML, /manualmente/);
    assert.equal(s.brew.getAttribute('aria-busy'), 'false'); fails = false; await s.brew.events.click();
    assert.equal(s.brew.classList.contains('copied'), true);
  });
  await test('unavailable clipboard never announces success', async () => {
    const s = setup(); await s.brew.events.click();
    assert.equal(s.brew.classList.contains('copied'), false); assert.match(s.hint.innerHTML, /manually/);
  });
  await test('synchronous clipboard failure is recoverable', async () => {
    const s = setup({clipboard: {writeText: () => { throw Error('blocked'); }}});
    await s.brew.events.click(); assert.equal(s.brew.getAttribute('aria-busy'), 'false'); assert.match(s.hint.innerHTML, /manually/);
  });
  await test('lightbox is a native modal dialog that autofocuses its close control', () => {
    assert.match(html, /<dialog\b[^>]*\bid="lightbox"/);
    assert.match(html, /<button\b[^>]*\bclass="lb-close"[^>]*\bautofocus\b/);
    const s = setup(); s.thumb.focus(); s.thumb.events.click();
    assert.equal(s.lb.open, true); assert.equal(s.image.getAttribute('src'), 'fixture.png');
    assert.equal(s.image.getAttribute('alt'), 'Fixture image');
    assert.equal(s.document.activeElement, s.close);
  });
  await test('lightbox image stays open; every close route restores the launcher', async () => {
    const s = setup();
    // Escape reaches the script only as the dialog's close event.
    for (const close of [() => s.lb.events.click({target: s.lb}), () => s.lb.events.click({target: s.close}), () => s.lb.close()]) {
      s.en.focus(); s.thumb.events.click();
      s.lb.events.click({target: s.image});
      assert.equal(s.lb.open, true); assert.equal(s.document.activeElement, s.close);
      close(); await new Promise(setImmediate);
      assert.equal(s.lb.open, false); assert.equal(s.image.getAttribute('src'), '');
      assert.equal(s.document.activeElement, s.thumb, 'restore the launcher even if a pointer click did not focus it');
    }
  });
  await test('lightbox reopen restores the latest exact launcher', async () => {
    const s = setup(); s.thumb.events.click(); await s.lb.close();
    s.thumb2.events.click();
    assert.equal(s.document.activeElement, s.close); assert.equal(s.image.getAttribute('src'), 'second.png');
    await s.lb.close(); assert.equal(s.document.activeElement, s.thumb2);
  });
  await test('updates form markup never submits natively and names its recipient', async () => {
    const form = /<form\b[^>]*id="updatesForm"[^>]*>/.exec(html)[0];
    assert.match(form, /\bmethod="dialog"/);
    assert.doesNotMatch(form, /\baction=/);
    const disclosure = /<p\b[^>]*id="updatesDisclosure"[^>]*>([\s\S]*?)<\/p>/.exec(html);
    assert.ok(disclosure, 'missing updates disclosure');
    for (const lang of ['es', 'en']) {
      const line = new RegExp(`<span class="${lang}">([\\s\\S]*?)</span>\\s*(?=<span|$)`).exec(disclosure[1].trim());
      assert.ok(line, lang);
      assert.match(line[1], /updates\.johnny4young\.dev/, lang);
      assert.match(line[1], /href="#updates-privacy"/, lang);
    }
    const section = /<section id="privacy">([\s\S]*?)<\/section>/.exec(html)[1];
    const notice = /<p\b[^>]*id="updates-privacy"[^>]*>([\s\S]*?)<\/p>/.exec(section);
    assert.ok(notice, 'the privacy section must describe the updates list');
    for (const lang of ['es', 'en']) {
      const text = new RegExp(`<span class="${lang}">([\\s\\S]*?)</span>`).exec(notice[1])[1];
      for (const fact of [/updates\.johnny4young\.dev/, /Cloudflare Turnstile/]) assert.match(text, fact, lang);
      for (const fact of [/48/, /Cloudflare D1/, /Resend/, /updates@johnny4young\.dev/]) assert.match(text, fact, lang);
      assert.match(text, /confirm/i, lang);
      assert.match(text, lang === 'es' ? /cancelar la suscripci[oó]n/i : /unsubscribe/i, lang);
    }
    assert.ok(html.indexOf('id="updatesDisclosure"') > html.indexOf('id="updatesEmail"'), 'disclosure sits under the field');
  });
  await test('updates form loads no third-party script on initial load and falls back to rss when key unset', async () => {
    for (const key of ['', '__TURNSTILE_SITE_KEY__']) {
      let fetchCalled = false;
      const s = setup({turnstileSiteKey: key, fetchImpl: () => { fetchCalled = true; }});
      assert.equal(s.appendedScripts.length, 0);
      s.updatesEmail.value = 'reader@example.com';
      await s.updatesForm.events.submit({preventDefault() {}});
      assert.equal(fetchCalled, false);
      assert.equal(s.updatesStatus.hidden, false);
      assert.match(s.updatesStatus.innerHTML, /\/rss\.xml/);
    }
  });
  await test('updates form loads Turnstile only on submit and submits expected payload', async () => {
    const requests = [];
    let resets = 0;
    let statusToReturn = 200;
    const s = setup({
      turnstileSiteKey: '0x4AAAAAA_test_key',
      fetchImpl: async (url, init) => {
        requests.push({url, body: JSON.parse(init.body)});
        if (statusToReturn === 'network') throw new Error('offline');
        return {status: statusToReturn, ok: statusToReturn === 200};
      },
    });
    assert.equal(s.appendedScripts.length, 0, 'zero third-party scripts on initial load');
    s.en.events.click();
    assert.equal(s.updatesEmail.getAttribute('placeholder'), 'you@example.com');
    assert.equal(s.updatesForm.events.focusin, undefined, 'focus must not preload Turnstile');
    assert.equal(s.updatesForm.events.pointerdown, undefined, 'pointer must not preload Turnstile');
    s.updatesEmail.value = 'reader@example.com';
    s.updatesCrossPromo.checked = true;
    const firstSubmit = s.updatesForm.events.submit({preventDefault() {}});
    await new Promise(setImmediate);
    assert.equal(s.appendedScripts.length, 1);
    assert.equal(s.appendedScripts[0].src, 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit');
    let renderCb;
    s.context.turnstile = {
      render: (el, opts) => {
        assert.equal(opts.sitekey, '0x4AAAAAA_test_key');
        renderCb = opts.callback;
        renderCb('tok-1');
        return 'wid-1';
      },
      reset: () => { resets++; },
    };
    s.appendedScripts[0].onload();
    await firstSubmit;
    assert.equal(s.updatesTurnstile.hidden, false);
    assert.equal(requests.length, 1);
    assert.equal(requests[0].url, 'https://updates.johnny4young.dev/api/subscribe');
    assert.deepEqual(requests[0].body, {
      email: 'reader@example.com',
      product: 'portavoz',
      lang: 'en',
      crossPromo: true,
      source: 'site',
      turnstileToken: 'tok-1',
    });
    assert.equal(s.updatesStatus.getAttribute('data-state'), 'success');
    assert.equal(s.updatesEmail.value, '');
    assert.equal(resets, 1);

    for (const [code, expectedPattern] of [
      [429, /Too many attempts/],
      [400, /validate/],
      [500, /\/rss\.xml/],
      ['network', /Network error/],
    ]) {
      statusToReturn = code;
      renderCb('tok-next');
      s.updatesEmail.value = 'reader@example.com';
      await s.updatesForm.events.submit({preventDefault() {}});
      assert.equal(s.updatesStatus.getAttribute('data-state'), 'error', String(code));
      assert.match(s.updatesStatus.innerHTML, expectedPattern, String(code));
    }
  });
  await test('updates submit waits for a slow Turnstile challenge instead of failing early', async () => {
    const tokens = [];
    const s = setup({turnstileSiteKey: 'k', fetchImpl: async (url, init) => { tokens.push(JSON.parse(init.body).turnstileToken); return {status: 200, ok: true}; }});
    let widget;
    s.context.turnstile = {render: (el, opts) => { widget = opts; return 'w'; }, reset() {}};
    s.updatesEmail.value = 'reader@example.com';
    const pending = s.updatesForm.events.submit({preventDefault() {}});
    await new Promise(setImmediate);
    const waits = [...s.delays].filter(([id]) => s.timers.has(id)).map(([, delay]) => delay);
    assert.ok(waits.length > 0 && Math.min(...waits) >= 60000, `token wait too short: ${waits}`);
    assert.equal(s.updatesStatus.getAttribute('data-state'), 'pending');
    assert.equal(typeof widget['timeout-callback'], 'function');
    widget.callback('tok-late');
    await pending;
    assert.deepEqual(tokens, ['tok-late']);
    assert.equal(s.updatesStatus.getAttribute('data-state'), 'success');
  });
  await test('updates submit retries Turnstile when api.js loads without its API', async () => {
    const s = setup({turnstileSiteKey: 'k', fetchImpl: async () => ({status: 200, ok: true})});
    s.updatesEmail.value = 'reader@example.com';
    let pending = s.updatesForm.events.submit({preventDefault() {}});
    await new Promise(setImmediate);
    s.appendedScripts[0].onload();
    await pending;
    assert.equal(s.updatesStatus.getAttribute('data-state'), 'error');
    s.updatesEmail.value = 'reader@example.com';
    pending = s.updatesForm.events.submit({preventDefault() {}});
    await new Promise(setImmediate);
    assert.equal(s.appendedScripts.length, 2, 'a failed load must not be cached');
    s.appendedScripts[1].onload();
    await pending;
  });
  completed = true;
  process.exitCode = failures.length ? 1 : 0;
}
tests();
