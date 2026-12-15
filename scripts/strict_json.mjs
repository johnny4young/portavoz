// Strict RFC 8259 JSON parser that rejects duplicate object keys.

export class DuplicateJsonKeyError extends SyntaxError {
  constructor(key) {
    super(`duplicate key: ${key}`);
    this.key = key;
  }
}

// Plain assignment of "__proto__" would set the prototype instead of an own key.
function defineOwn(target, key, value) {
  Object.defineProperty(target, key, {value, writable: true, enumerable: true, configurable: true});
}

// integersOnly mirrors Python's int-only schemas: 1.0, 1e2 and unsafe integers are refused.
export function parseStrictJson(text, {integersOnly = false} = {}) {
  const src = String(text);
  const len = src.length;
  let pos = 0;

  function skipWs() {
    while (pos < len) {
      const code = src.charCodeAt(pos);
      if (code === 0x20 || code === 0x09 || code === 0x0a || code === 0x0d) {
        pos += 1;
      } else {
        break;
      }
    }
  }

  function parseString() {
    const start = pos;
    pos += 1; // opening '"'
    while (pos < len) {
      const code = src.charCodeAt(pos);
      if (code === 0x22) {
        pos += 1;
        return JSON.parse(src.slice(start, pos));
      }
      if (code === 0x5c) {
        pos += 2;
        continue;
      }
      if (code < 0x20) {
        throw new SyntaxError(`Unescaped control character at position ${pos}`);
      }
      pos += 1;
    }
    throw new SyntaxError('Unterminated JSON string');
  }

  function parseObject() {
    pos += 1; // '{'
    skipWs();
    const result = {};
    if (pos < len && src[pos] === '}') {
      pos += 1;
      return result;
    }
    while (true) {
      skipWs();
      if (src[pos] !== '"') {
        throw new SyntaxError(`Expected property name at position ${pos}`);
      }
      const key = parseString();
      skipWs();
      if (src[pos] !== ':') {
        throw new SyntaxError(`Expected ':' at position ${pos}`);
      }
      pos += 1;
      const value = parseValue();
      if (Object.prototype.hasOwnProperty.call(result, key)) {
        throw new DuplicateJsonKeyError(key);
      }
      defineOwn(result, key, value);
      skipWs();
      if (src[pos] === '}') {
        pos += 1;
        return result;
      }
      if (src[pos] !== ',') {
        throw new SyntaxError(`Expected ',' or '}' at position ${pos}`);
      }
      pos += 1;
    }
  }

  function parseArray() {
    pos += 1; // '['
    skipWs();
    const result = [];
    if (pos < len && src[pos] === ']') {
      pos += 1;
      return result;
    }
    while (true) {
      result.push(parseValue());
      skipWs();
      if (src[pos] === ']') {
        pos += 1;
        return result;
      }
      if (src[pos] !== ',') {
        throw new SyntaxError(`Expected ',' or ']' at position ${pos}`);
      }
      pos += 1;
    }
  }

  function parseLiteralOrNumber() {
    if (src.startsWith('true', pos)) {
      pos += 4;
      return true;
    }
    if (src.startsWith('false', pos)) {
      pos += 5;
      return false;
    }
    if (src.startsWith('null', pos)) {
      pos += 4;
      return null;
    }
    const match = /^-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/.exec(src.slice(pos));
    if (!match) {
      throw new SyntaxError(`Unexpected token at position ${pos}`);
    }
    pos += match[0].length;
    const value = Number(match[0]);
    if (!Number.isFinite(value)) {
      throw new SyntaxError(`Non-finite JSON number: ${match[0]}`);
    }
    if (integersOnly && (/[.eE]/.test(match[0]) || !Number.isSafeInteger(value))) {
      throw new SyntaxError(`Non-integer JSON number: ${match[0]}`);
    }
    return value;
  }

  function parseValue() {
    skipWs();
    if (pos >= len) {
      throw new SyntaxError('Unexpected end of JSON input');
    }
    const ch = src[pos];
    if (ch === '{') return parseObject();
    if (ch === '[') return parseArray();
    if (ch === '"') return parseString();
    return parseLiteralOrNumber();
  }

  let value;
  try {
    value = parseValue();
  } catch (error) {
    if (error instanceof RangeError) {
      throw new SyntaxError('JSON nesting is too deep');
    }
    throw error;
  }
  skipWs();
  if (pos !== len) {
    throw new SyntaxError(`Unexpected trailing content at position ${pos}`);
  }
  return value;
}

// Python's sorted(): by Unicode code point, not UTF-16 code unit.
export function compareCodePoints(a, b) {
  let index = 0;
  while (index < a.length && index < b.length) {
    const left = a.codePointAt(index);
    const right = b.codePointAt(index);
    if (left !== right) {
      return left < right ? -1 : 1;
    }
    index += left > 0xffff ? 2 : 1;
  }
  return a.length === b.length ? 0 : a.length < b.length ? -1 : 1;
}

// JSON.stringify with keys written in code-point order; object enumeration would put
// integer-like keys first.
export function canonicalJson(value, space = 0) {
  const indent = ' '.repeat(space);
  const write = (item, depth) => {
    if (item === null || typeof item !== 'object') {
      return JSON.stringify(item);
    }
    const inner = space ? `\n${indent.repeat(depth + 1)}` : '';
    const close = space ? `\n${indent.repeat(depth)}` : '';
    const separator = space ? ': ' : ':';
    const parts = Array.isArray(item)
      ? item.map(element => write(element, depth + 1))
      : Object.keys(item)
        .sort(compareCodePoints)
        .map(key => `${JSON.stringify(key)}${separator}${write(item[key], depth + 1)}`);
    const [open, end] = Array.isArray(item) ? ['[', ']'] : ['{', '}'];
    return parts.length === 0 ? open + end : `${open}${inner}${parts.join(`,${inner}`)}${close}${end}`;
  };
  return write(value, 0);
}
