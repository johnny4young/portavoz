#!/usr/bin/env node
// Recompute the hosted p90 of each UI case from nightly job logs, for the runtime budget.
// Refreshed by hand with: gh run view <run> --log > night.log, one file per night.

import {readFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export const CASE_PATTERN = /Test [Cc]ase '-\[\w+\.(\w+) (\w+)\]' (?:passed|failed)[^\n]*?\(([\d.]+) seconds\)/g;

export function nearestRankP90(samples) {
  const ordered = [...samples].sort((a, b) => a - b);
  return ordered[Math.max(0, Math.ceil(0.9 * ordered.length) - 1)];
}

export function hostedSeconds(logs) {
  const samples = new Map();
  for (const log of logs) {
    for (const match of log.matchAll(CASE_PATTERN)) {
      const key = `${match[1]}/${match[2]}()`;
      const values = samples.get(key) ?? [];
      values.push(Number(match[3]));
      samples.set(key, values);
    }
  }
  return Object.fromEntries(
    [...samples.entries()]
      .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
      .map(([name, values]) => [name, Math.round(nearestRankP90(values) * 10) / 10]),
  );
}

export function main(argv = process.argv.slice(2), {stdout = process.stdout, stderr = process.stderr} = {}) {
  if (argv.length === 0) {
    stderr.write('usage: ui_test_hosted_seconds.mjs <log> [log...]\n');
    return 64;
  }
  const logs = argv.map(file => readFileSync(file, 'utf8'));
  const seconds = hostedSeconds(logs);
  // An empty map would silently push every case back to its ceiling in the budget.
  if (Object.keys(seconds).length === 0) {
    stderr.write('no XCTest case timings found in the given logs\n');
    return 65;
  }
  stdout.write(`${JSON.stringify(seconds, null, 2)}\n`);
  return 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main();
}
