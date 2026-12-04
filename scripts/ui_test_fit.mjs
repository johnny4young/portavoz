#!/usr/bin/env node
// Fit a pull request's ranked UI candidates into what remains of its job after the build.

import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

import {
  ALL_TESTS,
  UI_JOB_BUDGET_SECONDS,
  UI_JOB_CEILING_MINUTES,
  UI_JOB_TEARDOWN_SECONDS,
  UI_TEST_OVERHEAD_SECONDS,
} from './ui_test_catalog.mjs';
import { caseSeconds, fitRanked, hostedSeconds, isEntryPoint, pythonFixed } from './ui_test_scope.mjs';

const THIS_FILE = fileURLToPath(import.meta.url);
const ROOT = resolve(dirname(THIS_FILE), '..');

function parseIntegerArg(raw, label) {
  const trimmed = raw.trim();
  if (!/^[+-]?\d+$/.test(trimmed)) {
    throw new TypeError(`invalid int value for ${label}: ${raw}`);
  }
  return Number.parseInt(trimmed, 10);
}

export function main(argv = process.argv.slice(2)) {
  let values;
  try {
    ({ values } = parseArgs({
      args: argv,
      strict: true,
      allowPositionals: false,
      options: {
        tests: { type: 'string' },
        ranked: { type: 'string', default: '' },
        elapsed: { type: 'string' },
        'ceiling-minutes': { type: 'string', default: String(UI_JOB_CEILING_MINUTES) },
      },
    }));
    if (values.tests === undefined) throw new TypeError('missing required option --tests');
    if (values.elapsed === undefined) throw new TypeError('missing required option --elapsed');
  } catch (error) {
    console.error(error.message);
    return 2;
  }

  let elapsed;
  let ceilingMinutes;
  try {
    elapsed = parseIntegerArg(values.elapsed, '--elapsed');
    ceilingMinutes = parseIntegerArg(values['ceiling-minutes'], '--ceiling-minutes');
  } catch (error) {
    console.error(error.message);
    return 2;
  }

  const seconds = hostedSeconds(ROOT);
  const allTests = values.tests.trim().split(/\s+/).filter(Boolean);
  const ranked = values.ranked.trim().split(/\s+/).filter(Boolean);
  const rankedSet = new Set(ranked);
  const required = allTests.filter((test) => !rankedSet.has(test));
  const needed = UI_TEST_OVERHEAD_SECONDS
    + required.reduce((sum, test) => sum + caseSeconds(test, seconds), 0);
  const room = ceilingMinutes * 60 - UI_JOB_TEARDOWN_SECONDS - elapsed;
  if (needed > room) {
    // Fail here, by name, rather than let the timeout kill the job mid-test.
    console.error(
      `::error title=ui-late-build::The build ended ${elapsed} s into the job; the ${required.length} `
        + `cases that must run need ${pythonFixed(needed, 0)} s and only ${pythonFixed(Math.max(0, room), 0)} s `
        + `remain before the ${ceilingMinutes}-minute timeout.`,
    );
    return 1;
  }
  const left = UI_JOB_BUDGET_SECONDS - UI_JOB_TEARDOWN_SECONDS - elapsed;
  const [tests, cut] = fitRanked(allTests, ranked, seconds, left);
  console.log(`tests=${tests.join(' ')}`);
  console.log(`cut=${cut.join(' ')}`);
  console.log(`deferred=${ALL_TESTS.length - tests.length}`);
  console.log(`left=${Math.max(0, Math.round(left))}`);
  return 0;
}

if (isEntryPoint(process.argv[1], THIS_FILE)) {
  process.exitCode = main();
}
