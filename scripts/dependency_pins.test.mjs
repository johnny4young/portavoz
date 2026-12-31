import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';

const repoRoot = new URL('..', import.meta.url);
const read = path => readFileSync(new URL(path, repoRoot), 'utf8');

const VULNERABLE_HF_101_SHA = '84ced3d4fa31b1bc8c74f420d346f690cb6b0f35';
const EXPECTED_IGNORE_UPDATE_TYPES = [
  'version-update:semver-major',
  'version-update:semver-minor',
  'version-update:semver-patch',
];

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

function assertValidRevision(revision, label) {
  assert.equal(typeof revision, 'string', `${label} revision must be a string`);
  assert.match(revision, /^[0-9a-f]{40}$/, `${label} revision must be 40 lowercase hex chars, got ${revision}`);
}

function assertPinnedPackage(pins, {identity, location, minVersion, maxExclusiveVersion, forbiddenRevisions = []}) {
  const matches = pins.filter(pin => (pin.identity ?? '').toLowerCase() === identity.toLowerCase());
  assert.equal(matches.length, 1, `Expected exactly one ${identity} pin, found ${matches.length}`);
  const pin = matches[0];
  assert.equal(pin.kind, 'remoteSourceControl', `${identity} kind must be remoteSourceControl`);
  assert.equal(
    (pin.location ?? '').toLowerCase(),
    location.toLowerCase(),
    `${identity} location must be ${location}, got ${pin.location}`,
  );
  assert.equal(pin.state?.branch ?? null, null, `${identity} must not track a branch`);
  assertValidRevision(pin.state?.revision, identity);
  for (const forbidden of forbiddenRevisions) {
    assert.notEqual(pin.state.revision, forbidden, `${identity} must not use vulnerable revision ${forbidden}`);
  }
  const version = parseSemver(pin.state?.version);
  if (minVersion) {
    assert.ok(
      compareSemver(version, minVersion) >= 0,
      `Expected ${identity} >= ${minVersion.join('.')}, got ${pin.state?.version}`,
    );
  }
  if (maxExclusiveVersion) {
    assert.ok(
      compareSemver(version, maxExclusiveVersion) < 0,
      `Expected ${identity} < ${maxExclusiveVersion.join('.')}, got ${pin.state?.version}`,
    );
  }
}

function validateResolvedPins(resolved) {
  assert.ok(Array.isArray(resolved.pins), 'Package.resolved must contain a pins array');

  assertPinnedPackage(resolved.pins, {
    identity: 'swift-huggingface',
    location: 'https://github.com/huggingface/swift-huggingface.git',
    minVersion: [1, 0, 4],
    maxExclusiveVersion: [2, 0, 0],
    forbiddenRevisions: [VULNERABLE_HF_101_SHA],
  });

  assertPinnedPackage(resolved.pins, {
    identity: 'swift-jinja',
    location: 'https://github.com/huggingface/swift-jinja.git',
    maxExclusiveVersion: [3, 0, 0],
  });

  assertPinnedPackage(resolved.pins, {
    identity: 'swift-transformers',
    location: 'https://github.com/huggingface/swift-transformers.git',
    minVersion: [1, 4, 0],
    maxExclusiveVersion: [1, 5, 0],
  });

  const xetPins = resolved.pins.filter(
    pin =>
      (pin.identity ?? '').toLowerCase() === 'swift-xet' ||
      (pin.location ?? '').toLowerCase().includes('swift-xet'),
  );
  assert.deepEqual(xetPins, [], 'swift-xet must stay absent while the Xet trait is disabled');
}

function stripSwiftComments(source) {
  let out = '';
  let i = 0;
  let blockDepth = 0;
  while (i < source.length) {
    if (blockDepth > 0) {
      if (source[i] === '/' && source[i + 1] === '*') {
        blockDepth += 1;
        i += 2;
      } else if (source[i] === '*' && source[i + 1] === '/') {
        blockDepth -= 1;
        i += 2;
      } else {
        if (source[i] === '\n') out += '\n';
        i += 1;
      }
      continue;
    }

    if (source[i] === '/' && source[i + 1] === '/') {
      while (i < source.length && source[i] !== '\n') i += 1;
      continue;
    }
    if (source[i] === '/' && source[i + 1] === '*') {
      blockDepth = 1;
      i += 2;
      continue;
    }

    // Preserve string literals so URLs like "https://..." are never truncated at //.
    if (source.startsWith('"""', i)) {
      const start = i;
      i += 3;
      while (i < source.length) {
        if (source[i] === '\\') {
          i += 2;
        } else if (source.startsWith('"""', i)) {
          i += 3;
          break;
        } else {
          i += 1;
        }
      }
      out += source.slice(start, i);
      continue;
    }
    if (source[i] === '"') {
      const start = i;
      i += 1;
      while (i < source.length) {
        if (source[i] === '\\') {
          i += 2;
        } else if (source[i] === '"') {
          i += 1;
          break;
        } else {
          i += 1;
        }
      }
      out += source.slice(start, i);
      continue;
    }

    out += source[i];
    i += 1;
  }
  return out;
}

function extractCalls(source, callee) {
  const calls = [];
  const pattern = new RegExp(`\\.${callee}\\s*\\(`, 'g');
  let match;
  while ((match = pattern.exec(source)) !== null) {
    const start = match.index;
    let i = match.index + match[0].length;
    let depth = 1;
    while (i < source.length && depth > 0) {
      if (source.startsWith('"""', i)) {
        i += 3;
        while (i < source.length) {
          if (source[i] === '\\') i += 2;
          else if (source.startsWith('"""', i)) {
            i += 3;
            break;
          } else i += 1;
        }
        continue;
      }
      if (source[i] === '"') {
        i += 1;
        while (i < source.length) {
          if (source[i] === '\\') i += 2;
          else if (source[i] === '"') {
            i += 1;
            break;
          } else i += 1;
        }
        continue;
      }
      if (source[i] === '(') depth += 1;
      else if (source[i] === ')') depth -= 1;
      i += 1;
    }
    assert.equal(depth, 0, `Unbalanced parentheses in .${callee}(...) call`);
    calls.push(source.slice(start, i));
  }
  return calls;
}

function validatePackageManifest(manifest) {
  const code = stripSwiftComments(manifest);
  const packageCalls = extractCalls(code, 'package');

  const transformersCalls = packageCalls.filter(call =>
    /github\.com\/huggingface\/swift-transformers(?:\.git)?(?=["'])/i.test(call),
  );
  assert.equal(
    transformersCalls.length,
    1,
    `Expected exactly one swift-transformers .package(...) declaration, found ${transformersCalls.length}`,
  );
  assert.match(
    transformersCalls[0],
    /\.package\(\s*url:\s*"https:\/\/github\.com\/huggingface\/swift-transformers\.git",\s*\.upToNextMinor\(from:\s*"1\.4\.0"\)\s*\)/i,
    'swift-transformers must remain declared at .upToNextMinor(from: "1.4.0")',
  );

  const directHfCalls = packageCalls.filter(call =>
    /github\.com\/huggingface\/swift-huggingface(?:\.git)?(?=["'])/i.test(call),
  );
  assert.deepEqual(
    directHfCalls,
    [],
    'swift-huggingface should stay transitive rather than directly declared in Package.swift',
  );

  const directJinjaCalls = packageCalls.filter(call =>
    /github\.com\/huggingface\/swift-jinja(?:\.git)?(?=["'])/i.test(call),
  );
  assert.deepEqual(
    directJinjaCalls,
    [],
    'swift-jinja should stay transitive rather than directly declared in Package.swift',
  );

  const forbiddenProducts = extractCalls(code, 'product').filter(call =>
    /\bname:\s*"(?:Hub|HuggingFace|HuggingFaceOAuth)"/.test(call),
  );
  assert.deepEqual(
    forbiddenProducts,
    [],
    'Package.swift must not directly depend on Hub, HuggingFace, or HuggingFaceOAuth products',
  );
}

function stripYamlComment(line) {
  let quote = null;
  for (let i = 0; i < line.length; i += 1) {
    const ch = line[i];
    if (quote) {
      if (ch === '\\' && quote === '"') {
        i += 1;
      } else if (ch === quote) {
        quote = null;
      }
    } else if (ch === '"' || ch === "'") {
      quote = ch;
    } else if (ch === '#') {
      return line.slice(0, i);
    }
  }
  return line;
}

function unquoteYamlScalar(raw) {
  const trimmed = raw.trim();
  if (
    (trimmed.startsWith('"') && trimmed.endsWith('"')) ||
    (trimmed.startsWith("'") && trimmed.endsWith("'"))
  ) {
    return trimmed.slice(1, -1);
  }
  return trimmed;
}

function indentOf(line) {
  return line.match(/^ */)[0].length;
}

function parseIndentedBlock(lines, startIndex, parentIndent) {
  const block = [];
  for (let i = startIndex; i < lines.length; i += 1) {
    const cleaned = stripYamlComment(lines[i]);
    if (cleaned.trim() === '') continue;
    if (indentOf(cleaned) <= parentIndent) break;
    block.push(cleaned);
  }
  return block;
}

function parseStringList(lines, startIndex, parentIndent, inlineValue) {
  if (inlineValue.trim() !== '') {
    const match = /^\[(.*)\]$/.exec(inlineValue.trim());
    assert.ok(match, `Expected inline YAML list, got ${inlineValue}`);
    return match[1]
      .split(',')
      .map(item => unquoteYamlScalar(item))
      .filter(Boolean);
  }
  const block = parseIndentedBlock(lines, startIndex, parentIndent);
  return block.map(line => {
    const itemMatch = /^\s*-\s*(.+)$/.exec(line);
    assert.ok(itemMatch, `Expected YAML list item, got ${line}`);
    return unquoteYamlScalar(itemMatch[1]);
  });
}

function extractSwiftEcosystemBlocks(dependabot) {
  const lines = dependabot.split(/\r?\n/);
  const blocks = [];
  for (let i = 0; i < lines.length; i += 1) {
    const cleaned = stripYamlComment(lines[i]);
    const match = /^(\s*)-\s*package-ecosystem:\s*(.+)$/.exec(cleaned);
    if (!match) continue;
    const itemIndent = match[1].length;
    const ecosystem = unquoteYamlScalar(match[2]);
    const blockLines = parseIndentedBlock(lines, i + 1, itemIndent);
    if (ecosystem === 'swift') {
      blocks.push(blockLines);
    }
  }
  return blocks;
}

function parseDependabotExcludePatterns(swiftLines, groupName) {
  for (let i = 0; i < swiftLines.length; i += 1) {
    const groupsMatch = /^(\s*)groups:\s*$/.exec(swiftLines[i]);
    if (!groupsMatch) continue;
    const groupsIndent = groupsMatch[1].length;
    const groupsLines = parseIndentedBlock(swiftLines, i + 1, groupsIndent);
    for (let j = 0; j < groupsLines.length; j += 1) {
      const groupMatch = new RegExp(`^(\\s*)${groupName}:\\s*$`).exec(groupsLines[j]);
      if (!groupMatch) continue;
      const groupIndent = groupMatch[1].length;
      const groupLines = parseIndentedBlock(groupsLines, j + 1, groupIndent);
      for (let k = 0; k < groupLines.length; k += 1) {
        const excludeMatch = /^(\s*)exclude-patterns:\s*(.*)$/.exec(groupLines[k]);
        if (!excludeMatch) continue;
        return parseStringList(groupLines, k + 1, excludeMatch[1].length, excludeMatch[2]);
      }
    }
  }
  return null;
}

function parseDependabotIgnoreEntries(swiftLines) {
  for (let i = 0; i < swiftLines.length; i += 1) {
    const ignoreMatch = /^(\s*)ignore:\s*$/.exec(swiftLines[i]);
    if (!ignoreMatch) continue;
    const ignoreIndent = ignoreMatch[1].length;
    const ignoreLines = parseIndentedBlock(swiftLines, i + 1, ignoreIndent);
    const entries = [];
    for (let j = 0; j < ignoreLines.length; ) {
      const itemMatch = /^(\s*)-\s*dependency-name:\s*(.+)$/.exec(ignoreLines[j]);
      assert.ok(itemMatch, `Expected ignore entry starting with dependency-name, got ${ignoreLines[j]}`);
      const itemIndent = itemMatch[1].length;
      const entry = {
        dependencyName: unquoteYamlScalar(itemMatch[2]),
        updateTypes: null,
        hasVersions: false,
        extraKeys: [],
      };
      const detailLines = parseIndentedBlock(ignoreLines, j + 1, itemIndent);
      for (let k = 0; k < detailLines.length; ) {
        const keyMatch = /^(\s*)([a-z-]+):\s*(.*)$/.exec(detailLines[k]);
        assert.ok(keyMatch, `Unexpected line inside ignore entry: ${detailLines[k]}`);
        const keyIndent = keyMatch[1].length;
        const key = keyMatch[2];
        const value = keyMatch[3];
        if (key === 'update-types') {
          entry.updateTypes = parseStringList(detailLines, k + 1, keyIndent, value);
          k += 1;
          while (k < detailLines.length && indentOf(detailLines[k]) > keyIndent) k += 1;
        } else if (key === 'versions') {
          entry.hasVersions = true;
          k += 1;
          while (k < detailLines.length && indentOf(detailLines[k]) > keyIndent) k += 1;
        } else {
          entry.extraKeys.push(key);
          k += 1;
          while (k < detailLines.length && indentOf(detailLines[k]) > keyIndent) k += 1;
        }
      }
      entries.push(entry);
      j += 1 + detailLines.length;
    }
    return entries;
  }
  return null;
}

function validateDependabot(dependabot) {
  const swiftBlocks = extractSwiftEcosystemBlocks(dependabot);
  assert.equal(swiftBlocks.length, 1, `Expected exactly one swift ecosystem block, found ${swiftBlocks.length}`);
  const swiftLines = swiftBlocks[0];

  const excludes = parseDependabotExcludePatterns(swiftLines, 'swift-dependencies');
  assert.ok(excludes, 'Missing groups.swift-dependencies.exclude-patterns in .github/dependabot.yml');
  assert.ok(excludes.includes('*swift-transformers*'), 'exclude-patterns must include *swift-transformers*');
  assert.ok(excludes.includes('*swift-jinja*'), 'exclude-patterns must include *swift-jinja*');

  const ignoreEntries = parseDependabotIgnoreEntries(swiftLines);
  assert.ok(ignoreEntries, 'Missing ignore section under swift ecosystem in .github/dependabot.yml');
  for (const name of ['*swift-transformers*', '*swift-jinja*']) {
    const matches = ignoreEntries.filter(entry => entry.dependencyName === name);
    assert.equal(matches.length, 1, `ignore must contain exactly one entry for ${name}`);
    const entry = matches[0];
    assert.equal(entry.hasVersions, false, `ignore entry for ${name} must not set versions:`);
    assert.deepEqual(entry.extraKeys, [], `ignore entry for ${name} has unexpected keys: ${entry.extraKeys.join(', ')}`);
    assert.ok(Array.isArray(entry.updateTypes), `ignore entry for ${name} must specify update-types so security updates remain enabled`);
    assert.deepEqual(
      [...entry.updateTypes].sort(),
      [...EXPECTED_IGNORE_UPDATE_TYPES].sort(),
      `ignore entry for ${name} must suppress only semver version updates`,
    );
  }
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

test('Package.resolved satisfies swift-huggingface, swift-jinja, swift-transformers, and swift-xet guards', () => {
  const resolved = JSON.parse(read('Package.resolved'));
  validateResolvedPins(resolved);
});

test('Package.resolved validator rejects vulnerable revision, malformed SHAs, wrong locations, and case variants', () => {
  const base = JSON.parse(read('Package.resolved'));
  const clone = () => structuredClone(base);

  const vuln = clone();
  vuln.pins.find(p => p.identity === 'swift-huggingface').state.revision = VULNERABLE_HF_101_SHA;
  assert.throws(() => validateResolvedPins(vuln), /vulnerable revision/);

  const badSha = clone();
  badSha.pins.find(p => p.identity === 'swift-jinja').state.revision = 'NOT-A-SHA';
  assert.throws(() => validateResolvedPins(badSha), /40 lowercase hex/);

  const badTfVer = clone();
  badTfVer.pins.find(p => p.identity === 'swift-transformers').state.version = '1.5.0';
  assert.throws(() => validateResolvedPins(badTfVer), /swift-transformers < 1\.5\.0/);

  const badTfKind = clone();
  badTfKind.pins.find(p => p.identity === 'swift-transformers').kind = 'localSourceControl';
  assert.throws(() => validateResolvedPins(badTfKind), /remoteSourceControl/);

  const badJinjaLoc = clone();
  badJinjaLoc.pins.find(p => p.identity === 'swift-jinja').location = 'https://evil.example/swift-jinja.git';
  assert.throws(() => validateResolvedPins(badJinjaLoc), /swift-jinja location/);

  const upperXet = clone();
  upperXet.pins.push({
    identity: 'SWIFT-XET',
    kind: 'remoteSourceControl',
    location: 'https://github.com/HUGGINGFACE/SWIFT-XET.git',
    state: {revision: 'a'.repeat(40), version: '1.1.3'},
  });
  assert.throws(() => validateResolvedPins(upperXet), /swift-xet/);
});

test('Package.swift keeps swift-transformers at upToNextMinor 1.4.0 without direct HF, Jinja, or Hub products', () => {
  validatePackageManifest(read('Package.swift'));
});

test('Package.swift validator strips comments, matches case-insensitively, handles nested parens, and blocks direct products', () => {
  const valid = `
    // .package(url: "https://github.com/huggingface/swift-huggingface.git", from: "1.0.4")
    /* .package(url: "https://github.com/huggingface/swift-jinja.git", from: "2.5.2") */
    let package = Package(
      dependencies: [
        .package(url: "https://github.com/huggingface/swift-transformers.git", .upToNextMinor(from: "1.4.0")),
      ]
    )
  `;
  validatePackageManifest(valid);

  assert.throws(() => validatePackageManifest(valid.replace(
    'dependencies: [',
    'dependencies: [.package(url: "https://GITHUB.COM/HUGGINGFACE/SWIFT-HUGGINGFACE.GIT", .upToNextMinor(from: "1.0.4")),',
  )), /swift-huggingface/);

  assert.throws(() => validatePackageManifest(valid.replace(
    'dependencies: [',
    'dependencies: [.package(url: "https://github.com/huggingface/swift-transformers.git", .upToNextMinor(from: "1.4.0")),',
  )), /exactly one swift-transformers/);

  assert.throws(() => validatePackageManifest(
    valid + '\n.product(name: "Hub", package: "swift-transformers")',
  ), /Hub, HuggingFace, or HuggingFaceOAuth/);

  assert.throws(() => validatePackageManifest(
    valid + '\n.product(name: "HuggingFaceOAuth", package: "swift-huggingface")',
  ), /Hub, HuggingFace, or HuggingFaceOAuth/);
});

test('Dependabot excludes and ignores only version updates for swift-transformers and swift-jinja', () => {
  validateDependabot(read('.github/dependabot.yml'));
});

test('Dependabot validator enforces single swift block, scoped groups, end-of-block ignore, and exact update-types', () => {
  const goodEndOfBlock = `version: 2
updates:
  - package-ecosystem: swift
    directory: /
    groups:
      swift-dependencies:
        exclude-patterns:
          - "*swift-jinja*"
          - "*swift-transformers*"
      other-group:
        exclude-patterns:
          - "*unrelated*"
    ignore:
      - dependency-name: "*swift-jinja*"
        update-types: ["version-update:semver-major", "version-update:semver-minor", "version-update:semver-patch"]
      - dependency-name: "*swift-transformers*"
        update-types:
          - "version-update:semver-major"
          - "version-update:semver-minor"
          - "version-update:semver-patch"
`;
  validateDependabot(goodEndOfBlock);

  assert.throws(() => validateDependabot(
    goodEndOfBlock + '  - package-ecosystem: swift\n    directory: /sub\n',
  ), /exactly one swift ecosystem block/);

  assert.throws(() => validateDependabot(`version: 2
updates:
  - package-ecosystem: swift
    directory: /
    groups:
      swift-dependencies:
        patterns: ["*"]
      other-group:
        exclude-patterns:
          - "*swift-jinja*"
          - "*swift-transformers*"
    ignore:
      - dependency-name: "*swift-jinja*"
        update-types: ["version-update:semver-major", "version-update:semver-minor", "version-update:semver-patch"]
      - dependency-name: "*swift-transformers*"
        update-types: ["version-update:semver-major", "version-update:semver-minor", "version-update:semver-patch"]
`), /exclude-patterns/);

  assert.throws(() => validateDependabot(
    goodEndOfBlock.replace(
      '        update-types: ["version-update:semver-major", "version-update:semver-minor", "version-update:semver-patch"]\n',
      '',
    ),
  ), /must specify update-types/);

  assert.throws(() => validateDependabot(
    goodEndOfBlock.replace(
      '        update-types: ["version-update:semver-major", "version-update:semver-minor", "version-update:semver-patch"]\n',
      '        update-types: ["version-update:semver-major"]\n        versions: [">= 3.0.0"]\n',
    ),
  ), /must not set versions/);
});
