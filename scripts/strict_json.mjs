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

export function parseStrictJson(text) {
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

  const value = parseValue();
  skipWs();
  if (pos !== len) {
    throw new SyntaxError(`Unexpected trailing content at position ${pos}`);
  }
  return value;
}

export function sortedJson(value) {
  if (Array.isArray(value)) {
    return value.map(sortedJson);
  }
  if (value !== null && typeof value === 'object') {
    const out = {};
    for (const key of Object.keys(value).sort((a, b) => (a < b ? -1 : a > b ? 1 : 0))) {
      defineOwn(out, key, sortedJson(value[key]));
    }
    return out;
  }
  return value;
}
