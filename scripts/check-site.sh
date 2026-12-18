#!/usr/bin/env bash
# Lightweight structural check for the static landing (pattern shared with
# Gancho). Run by the Website workflow before deploying to Cloudflare Pages.
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$repo_root"

fail() {
	printf '✗ %s\n' "$1" >&2
	exit 1
}

[ -f site/index.html ] || fail "site/index.html is missing"
[ -f site/styles.css ] || fail "site/styles.css is missing"
[ -f site/rss.xml ] || fail "site/rss.xml is missing (run node scripts/generate-rss.mjs --published-tags <file>)"
[ -f site/assets/portavoz-icon.svg ] || fail "site/assets/portavoz-icon.svg is missing"
[ -f site/assets/og.png ] || fail "site/assets/og.png is missing (social/OG card)"
for screenshot in today meeting-detail recording-live-translation insights; do
	[ -f "site/assets/screenshots/$screenshot.png" ] \
		|| fail "site screenshot is missing: $screenshot.png"
	[ -f "site/assets/screenshots/$screenshot.webp" ] \
		|| fail "site screenshot WebP is missing: $screenshot.webp"
	[ -f "site/assets/screenshots/$screenshot-640.webp" ] \
		|| fail "site screenshot mobile WebP is missing: $screenshot-640.webp"
done

# The site is bilingual (ES default + EN toggle); it declares a lang and the
# data-lang marker that drives the in-page switcher.
grep -qE '<html lang="(es|en)"' site/index.html || fail "site/index.html must declare a lang"
grep -q 'data-lang=' site/index.html || fail "site/index.html must carry the bilingual data-lang marker"
grep -qi '<title>portavoz' site/index.html || fail "site/index.html must set a Portavoz title"
grep -qi 'brew install --cask johnny4young/tap/portavoz' site/index.html \
	|| fail "site/index.html must carry the fully qualified install command"
grep -q 'CHANGELOG.md' site/index.html || fail "site/index.html must link release notes/changelog"
grep -q 'id="pricing"' site/index.html || fail "site/index.html must contain the pricing section"
grep -q 'href="__POLAR_CHECKOUT_PRO__"' site/index.html \
	|| fail "site/index.html must link the Pro CTA to the __POLAR_CHECKOUT_PRO__ placeholder"
grep -q 'data-mac-bundle-card hidden' site/index.html \
	|| fail "site/index.html must keep the Mac bundle card hidden until configured (data-mac-bundle-card hidden)"
grep -q 'href="__POLAR_CHECKOUT_MAC_BUNDLE__"' site/index.html \
	|| fail "site/index.html must link the Mac bundle CTA to the __POLAR_CHECKOUT_MAC_BUNDLE__ placeholder"
grep -q '\.pricing-bundle\[hidden\]' site/styles.css \
	|| fail "site/styles.css must honor hidden on .pricing-bundle"
if grep -qE 'href=(""|"#")' site/index.html; then
	fail "site/index.html must not contain empty or bare # links"
fi
if grep -qE '@polar-sh/checkout|embed\.global\.js|data-polar-checkout' site/index.html; then
	fail "site/index.html must link directly to Polar checkout (no embedded @polar-sh/checkout script)"
fi
grep -q 'data-release-dmg-size' site/index.html || fail "site/index.html must display the notarized DMG size"
grep -qi 'BYOK' site/index.html || fail "site/index.html must describe optional BYOK"
node scripts/sync_site_release.mjs --check >/dev/null || fail "site/index.html DMG size labels must agree"
grep -qE '<link rel="alternate" type="application/rss\+xml"[^>]*href="/rss\.xml"' site/index.html \
	|| fail "site/index.html must advertise /rss.xml as an alternate RSS link"
grep -q 'href="/rss.xml">RSS</a>' site/index.html \
	|| fail "site/index.html must include an RSS link in the footer"
grep -q 'id="updatesForm"' site/index.html \
	|| fail "site/index.html must contain the release-updates form"
grep -q 'data-turnstile-site-key="__TURNSTILE_SITE_KEY__"' site/index.html \
	|| fail "site/index.html must carry the __TURNSTILE_SITE_KEY__ placeholder on the updates form"
grep -q 'https://updates.johnny4young.dev/api/subscribe' site/index.html \
	|| fail "site/index.html must point the updates form to updates.johnny4young.dev/api/subscribe"
grep -q 'id="updatesStatus"[^>]*aria-live="polite"' site/index.html \
	|| fail "site/index.html must expose an aria-live=\"polite\" updates status region"
if grep -qE '<script[^>]+challenges\.cloudflare\.com/turnstile' site/index.html; then
	fail "site/index.html must lazy-load Turnstile on interaction (no static script tag)"
fi

# The site wears the design system's Night values; its :root must not drift.
ds_dark="$(sed -n '/^\[data-theme="dark"\]/,/^}/p' docs/design/ds/tokens/colors.css)"
site_root="$(sed -n '/^:root {/,/^}/p' site/styles.css)"
token_value() { printf '%s\n' "$1" | sed -n "s/^ *--$2: *\(#[0-9a-fA-F]\{6\}\);.*/\1/p" | head -n 1; }
for pair in paper:paper card:card ink:ink ink-3:ink-3 cobalt:voice-1 madder:voice-2; do
	site_name="${pair%%:*}" ds_name="${pair##*:}"
	site_value="$(token_value "$site_root" "$site_name")"
	ds_value="$(token_value "$ds_dark" "$ds_name")"
	[ -n "$site_value" ] && [ "$site_value" = "$ds_value" ] \
		|| fail "site --$site_name ($site_value) must equal the DS dark --$ds_name ($ds_value)"
done
site_amber="$(token_value "$site_root" amber)"
ds_amber="$(token_value "$(sed -n '/^:root {/,/^}/p' docs/design/ds/tokens/colors.css)" you)"
[ -n "$site_amber" ] && [ "$site_amber" = "$ds_amber" ] \
	|| fail "site --amber ($site_amber) must equal the DS --you ($ds_amber)"

# No insecure URLs. SVG namespaces are not fetches, and the generated feed
# quotes release-note text; its own links are fixed https constants.
if grep -RIn --exclude='*.svg' --exclude='rss.xml' 'http://' site >/dev/null 2>&1; then
	fail "site/ must not use insecure http:// URLs"
fi

printf '✓ site structure OK\n'
