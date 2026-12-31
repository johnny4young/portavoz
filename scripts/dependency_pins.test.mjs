import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';

const repoRoot = new URL('..', import.meta.url);
const read = path => readFileSync(new URL(path, repoRoot), 'utf8');

function parseSemver(version) {
  assert.equal(typeof version, 'string', `Expected semver string, got ${typeof version}`);
  const match = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.exec(version);
  assert.ok(match, `Malformed semver version: ${JSON.stringify(version)}`);
  return [Number(match[1]), Number(match[2]), Number(match[3])];
}

function compareSemver(left, right) {
  for (let i = 0; i < 3; i += 1) {
    if (left[i] !== right[i]) return left[i] - right[i];
  }
  return 0;
}

function swiftEcosystemBlock(dependabot) {
  const match = /  - package-ecosystem: swift\n([\s\S]*?)(?=\n  - package-ecosystem:|\s*$)/.exec(dependabot);
  assert.ok(match, 'Missing swift ecosystem block in .github/dependabot.yml');
  return match[1];
}

function yamlListItems(section) {
  return [...section.matchAll(/^\s*-\s*(?:dependency-name:\s*)?["']?([^"'\n#]+?)["']?\s*$/gm)]
    .map(match => match[1].trim());
}

test('semver parser validates strict numeric tuples and orders numerically', () => {
  assert.deepEqual(parseSemver('1.0.4'), [1, 0, 4]);
  assert.ok(compareSemver(parseSemver('1.0.10'), parseSemver('1.0.4')) > 0);
  assert.ok(compareSemver(parseSemver('1.0.4'), parseSemver('1.0.4')) === 0);
  assert.ok(compareSemver(parseSemver('1.0.3'), parseSemver('1.0.4')) < 0);
  assert.ok(compareSemver(parseSemver('2.0.0'), parseSemver('2.0.0')) === 0);
  for (const invalid of [null, undefined, '', '1.0', '1.0.4-rc.1', 'v1.0.4', '01.0.4', '1.0.4+build']) {
    assert.throws(() => parseSemver(invalid), `Should reject ${JSON.stringify(invalid)}`);
  }
});

test('Package.resolved pins swift-huggingface >= 1.0.4 and < 2.0.0 without swift-xet', () => {
  const resolved = JSON.parse(read('Package.resolved'));
  assert.ok(Array.isArray(resolved.pins), 'Package.resolved must contain a pins array');

  const hfPins = resolved.pins.filter(pin => pin.identity === 'swift-huggingface');
  assert.equal(hfPins.length, 1, 'Expected exactly one swift-huggingface pin');
  const hf = hfPins[0];
  assert.equal(hf.kind, 'remoteSourceControl');
  assert.equal(hf.location, 'https://github.com/huggingface/swift-huggingface.git');
  assert.equal(hf.state?.branch ?? null, null, 'swift-huggingface must not track a branch');
  const hfVersion = parseSemver(hf.state?.version);
  assert.ok(
    compareSemver(hfVersion, [1, 0, 4]) >= 0 && compareSemver(hfVersion, [2, 0, 0]) < 0,
    `Expected swift-huggingface in [1.0.4, 2.0.0), got ${hf.state?.version}`,
  );

  const xetPins = resolved.pins.filter(
    pin => pin.identity === 'swift-xet' || (pin.location ?? '').includes('swift-xet'),
  );
  assert.deepEqual(xetPins, [], 'swift-xet must stay absent while the Xet trait is disabled');
});

test('Package.resolved holds swift-jinja below 3.0.0', () => {
  const resolved = JSON.parse(read('Package.resolved'));
  const jinjaPins = resolved.pins.filter(pin => pin.identity === 'swift-jinja');
  assert.equal(jinjaPins.length, 1, 'Expected exactly one swift-jinja pin');
  const jinja = jinjaPins[0];
  assert.equal(jinja.state?.branch ?? null, null, 'swift-jinja must not track a branch');
  const jinjaVersion = parseSemver(jinja.state?.version);
  assert.ok(
    compareSemver(jinjaVersion, [3, 0, 0]) < 0,
    `Expected swift-jinja < 3.0.0 until chat-template output is qualified, got ${jinja.state?.version}`,
  );
});

test('Package.swift keeps swift-transformers at upToNextMinor 1.4.0 without direct HF or Jinja pins', () => {
  const manifest = read('Package.swift');
  assert.match(
    manifest,
    /\.package\(\s*url:\s*"https:\/\/github\.com\/huggingface\/swift-transformers\.git",\s*\.upToNextMinor\(from:\s*"1\.4\.0"\)\s*\)/,
    'swift-transformers must remain declared at .upToNextMinor(from: "1.4.0")',
  );
  assert.doesNotMatch(
    manifest,
    /\.package\([^)]*huggingface\/swift-huggingface(?:\.git)?[^)]*\)/,
    'swift-huggingface should stay transitive rather than directly declared in Package.swift',
  );
  assert.doesNotMatch(
    manifest,
    /\.package\([^)]*huggingface\/swift-jinja(?:\.git)?[^)]*\)/,
    'swift-jinja should stay transitive rather than directly declared in Package.swift',
  );
});

test('Dependabot excludes and ignores swift-transformers and swift-jinja', () => {
  const swiftBlock = swiftEcosystemBlock(read('.github/dependabot.yml'));
  const excludeMatch = /      swift-dependencies:\n[\s\S]*?        exclude-patterns:\n([\s\S]*?)(?=\n    [a-z])/
    .exec(swiftBlock);
  assert.ok(excludeMatch, 'Missing groups.swift-dependencies.exclude-patterns in .github/dependabot.yml');
  const excludes = yamlListItems(excludeMatch[1]);
  assert.ok(excludes.includes('*swift-transformers*'), 'exclude-patterns must include *swift-transformers*');
  assert.ok(excludes.includes('*swift-jinja*'), 'exclude-patterns must include *swift-jinja*');

  const ignoreMatch = /    ignore:\n([\s\S]*?)(?=\n    [a-z])/.exec(swiftBlock);
  assert.ok(ignoreMatch, 'Missing ignore section under swift ecosystem in .github/dependabot.yml');
  const ignores = yamlListItems(ignoreMatch[1]);
  assert.ok(ignores.includes('*swift-transformers*'), 'ignore must include *swift-transformers*');
  assert.ok(ignores.includes('*swift-jinja*'), 'ignore must include *swift-jinja*');
});
