import test from 'node:test';
import assert from 'node:assert/strict';
import {
  DuplicateJsonKeyError,
  canonicalJson,
  compareCodePoints,
  parseStrictJson,
} from './strict_json.mjs';

test('rejects what a strict RFC 8259 parser would', () => {
  assert.throws(() => parseStrictJson('{"a":1,"a":2}'), DuplicateJsonKeyError);
  for (const text of ['{"a":1} x', '"a\u0001"', '1e400', 'NaN', '{"a":1,}', '[1,]', '']) {
    assert.throws(() => parseStrictJson(text), SyntaxError, text);
  }
});

test('deep nesting fails as a syntax error', () => {
  assert.throws(() => parseStrictJson('['.repeat(200_000)), SyntaxError);
});

test('a __proto__ key stays data', () => {
  const parsed = parseStrictJson('{"b":1,"__proto__":{"a":2}}');
  assert.deepEqual(Object.keys(parsed), ['b', '__proto__']);
  assert.equal(Object.getPrototypeOf(parsed), Object.prototype);
  assert.equal(canonicalJson(parsed), '{"__proto__":{"a":2},"b":1}');
});

test('integersOnly refuses float literals and unsafe integers', () => {
  for (const text of ['1.0', '1e2', '2E0', '9007199254740993']) {
    assert.throws(() => parseStrictJson(text, {integersOnly: true}), /Non-integer/, text);
    assert.doesNotThrow(() => parseStrictJson(text));
  }
  assert.equal(parseStrictJson('-9007199254740991', {integersOnly: true}), -9007199254740991);
});

test('canonical order is by code point like Python sort_keys', () => {
  assert.deepEqual(['\u{1F600}', '！'].sort(compareCodePoints), ['！', '\u{1F600}']);
  assert.equal(canonicalJson({10: 1, 9: 2, a: 3}), '{"10":1,"9":2,"a":3}');
  assert.equal(canonicalJson({'\u{1F600}': 1, '\uFF01': 2}), '{"\uFF01":2,"\u{1F600}":1}');
  assert.equal(canonicalJson({b: [1, {}], a: []}, 2), '{\n  "a": [],\n  "b": [\n    1,\n    {}\n  ]\n}');
});
