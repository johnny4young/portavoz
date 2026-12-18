import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';

const makeApp = readFileSync(new URL('./make-app.sh', import.meta.url), 'utf8');
const end = makeApp.indexOf('# A release must ship the MLX metallib');
const pins = {
  PORTAVOZ_POLAR_ORGANIZATION_ID: '11111111-2222-4333-8444-555555555555',
  PORTAVOZ_POLAR_BENEFIT_ID: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
  PORTAVOZ_POLAR_CHECKOUT_URL: 'https://buy.polar.sh/test',
  PORTAVOZ_BUILD_RELEASE_DATE: '2026-12-14T00:00:00Z',
};

/** Runs make-app.sh only up to the point where it would start building. */
function preflight(env) {
  assert.ok(end > 0, 'make-app.sh no longer contains the MLX preflight marker');
  return spawnSync('/bin/bash', ['-c', `${makeApp.slice(0, end)}\necho ready`, 'scripts/make-app.sh', '--release'], {
    cwd: new URL('..', import.meta.url),
    encoding: 'utf8',
    env: {PATH: process.env.PATH, ...env},
  });
}

test('a local release build needs no Polar pins', () => {
  const result = preflight({});
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /ready/);
});

test('a public release rejects a missing or malformed Polar pin', () => {
  const required = {...pins, PORTAVOZ_REQUIRE_POLAR_PINS: '1'};
  assert.equal(preflight(required).status, 0);
  for (const [name, bad] of Object.entries({
    PORTAVOZ_POLAR_ORGANIZATION_ID: 'not-a-uuid',
    PORTAVOZ_POLAR_BENEFIT_ID: '',
    PORTAVOZ_POLAR_CHECKOUT_URL: 'http://buy.polar.sh/test',
    PORTAVOZ_BUILD_RELEASE_DATE: '',
  })) {
    const result = preflight({...required, [name]: bad});
    assert.equal(result.status, 64, name);
    assert.match(result.stderr, new RegExp(name));
  }
});

test('every build carries a well-formed release date', () => {
  assert.equal(preflight({PORTAVOZ_BUILD_RELEASE_DATE: '2026-12-14T00:00:00Z'}).status, 0);
  const malformed = preflight({PORTAVOZ_BUILD_RELEASE_DATE: '2026-12-14'});
  assert.equal(malformed.status, 64);
  assert.match(malformed.stderr, /PORTAVOZ_BUILD_RELEASE_DATE/);
});

test('the public release stamps the time it was built', () => {
  const release = readFileSync(new URL('./make-release.sh', import.meta.url), 'utf8');
  assert.match(release, /PORTAVOZ_BUILD_RELEASE_DATE="\$\{PORTAVOZ_BUILD_RELEASE_DATE:-\$\(date -u \+%Y-%m-%dT%H:%M:%SZ\)\}"/);
});
