#!/usr/bin/env node
// Build a deterministic Meeting Detail UI performance evidence document.

import {mkdirSync, readFileSync, realpathSync, writeFileSync} from 'node:fs';
import {machine} from 'node:os';
import {dirname, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalJson} from './strict_json.mjs';
import {parseXml} from './verify_release_appcast.mjs';

export const PROFILES = Object.freeze([
  ['five-thousand', 5_000, 'Meeting Detail Playback Seek'],
  ['twenty-thousand', 20_000, 'Meeting Detail Transcript Scroll'],
]);
export const APPLICATION_KINDS = Object.freeze([
  'installed-dev-bundle',
  'development-bundle-override',
]);

export class EvidenceError extends Error {}

function walkElements(node, visit) {
  visit(node);
  for (const child of node.children) {
    walkElements(child, visit);
  }
}

function iterText(node) {
  let out = node.text ?? '';
  for (const child of node.children) {
    out += iterText(child);
  }
  return out;
}

export class XMLTable {
  constructor(root, ids) {
    this.root = root;
    this.ids = ids;
  }

  static read(filePath) {
    let root;
    try {
      const raw = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(filePath));
      root = parseXml(raw);
    } catch {
      throw new EvidenceError(`cannot read trace export: ${filePath}`);
    }
    const ids = new Map();
    walkElements(root, element => {
      const id = element.attributes.get('id');
      if (id !== undefined) {
        ids.set(id, element);
      }
    });
    return new XMLTable(root, ids);
  }

  get rows() {
    const out = [];
    walkElements(this.root, element => {
      if (element.localName === 'row') {
        out.push(element);
      }
    });
    return out;
  }

  element(row, tag) {
    let found = row.children.find(child => child.localName === tag);
    if (!found) {
      throw new EvidenceError(`trace row is missing ${tag}`);
    }
    const seen = new Set();
    while (found.attributes.has('ref')) {
      const reference = found.attributes.get('ref');
      if (seen.has(reference) || !this.ids.has(reference)) {
        throw new EvidenceError(`trace row has invalid ${tag} reference`);
      }
      seen.add(reference);
      found = this.ids.get(reference);
    }
    return found;
  }

  text(row, tag) {
    const value = iterText(this.element(row, tag)).trim();
    if (!value) {
      throw new EvidenceError(`trace row has empty ${tag}`);
    }
    return value;
  }

  nanoseconds(row, tag) {
    const raw = this.text(row, tag);
    if (!/^-?\d+$/.test(raw)) {
      throw new EvidenceError(`trace row has invalid ${tag}: ${raw}`);
    }
    const value = Number.parseInt(raw, 10);
    if (!Number.isSafeInteger(value)) {
      throw new EvidenceError(`trace row has invalid ${tag}: ${raw}`);
    }
    if (value < 0) {
      throw new EvidenceError(`trace row has negative ${tag}`);
    }
    return value;
  }
}

export function percentile(samples, fraction) {
  if (!samples.length) {
    throw new EvidenceError('cannot calculate a percentile without samples');
  }
  const ordered = [...samples].sort((a, b) => a - b);
  const index = Math.max(0, Math.ceil(ordered.length * fraction) - 1);
  return ordered[index];
}

export function intervalRows(table, name) {
  const matches = [];
  for (const row of table.rows) {
    for (const tag of ['string', 'name']) {
      let observedName;
      try {
        observedName = table.text(row, tag);
      } catch {
        continue;
      }
      if (observedName === name) {
        matches.push(row);
        break;
      }
    }
  }
  return matches;
}

export function intervalMeasurement(table, name, minimumSamples, maximumSamples = null) {
  const rows = intervalRows(table, name);
  const samples = rows.map(row => table.nanoseconds(row, 'duration') / 1_000_000);
  if (samples.length < minimumSamples || samples.some(sample => sample <= 0)) {
    throw new EvidenceError(
      `${name} needs at least ${minimumSamples} positive samples; got ${samples.length}`,
    );
  }
  if (maximumSamples !== null && samples.length > maximumSamples) {
    throw new EvidenceError(
      `${name} permits at most ${maximumSamples} samples; got ${samples.length}`,
    );
  }
  return {
    name,
    sampleCount: samples.length,
    p50Milliseconds: percentile(samples, 0.5),
    p95Milliseconds: percentile(samples, 0.95),
    maximumMilliseconds: Math.max(...samples),
    samplesMilliseconds: samples,
  };
}

export function appRows(table) {
  const accepted = [];
  for (const row of table.rows) {
    let processName = '';
    try {
      processName = table.text(row, 'process').toLowerCase();
    } catch {
      processName = '';
    }
    if (processName.includes('portavoz')) {
      accepted.push(row);
    }
  }
  return accepted;
}

export function eventMeasurement(table, durationTag) {
  const samples = appRows(table).map(row => table.nanoseconds(row, durationTag) / 1_000_000);
  return {
    count: samples.length,
    maximumMilliseconds: samples.length > 0 ? Math.max(...samples) : 0,
    samplesMilliseconds: samples,
  };
}

export function profileDocument(root, slug, segmentCount, interaction) {
  const signposts = XMLTable.read(join(root, `${slug}-os-signpost-interval.xml`));
  const firstContent = intervalMeasurement(signposts, 'Meeting Detail First Content', 1);
  const measuredInteraction = intervalMeasurement(signposts, interaction, 5, 5);
  const swiftui = XMLTable.read(join(root, `${slug}-swiftui-updates.xml`));
  const hitches = eventMeasurement(XMLTable.read(join(root, `${slug}-hitches.xml`)), 'duration');
  const hangs = eventMeasurement(
    XMLTable.read(join(root, `${slug}-potential-hangs.xml`)),
    'duration',
  );
  const profilerPath = join(root, `${slug}-time-profile.xml`);
  let profiler;
  try {
    profiler = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(profilerPath));
  } catch {
    throw new EvidenceError(`cannot read trace export: ${profilerPath}`);
  }
  const swiftuiLogPath = join(root, `${slug}-swiftui.log`);
  let swiftuiLog;
  try {
    swiftuiLog = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(swiftuiLogPath));
  } catch {
    throw new EvidenceError(`cannot read trace log: ${swiftuiLogPath}`);
  }
  const swiftuiRows = swiftui.rows;
  const swiftuiStatus = swiftuiRows.length > 0 ? 'captured' : 'unavailable-toolchain';

  return {
    name: slug,
    fixture: {
      durationMinutes: 120,
      segmentCount,
      speakerCount: 4,
      storage: 'disposable-temp-store',
      audio:
        interaction === 'Meeting Detail Playback Seek'
          ? 'synthetic-six-second-two-channel'
          : 'none',
      summaryMutation: {
        afterSeconds: 3,
        capturedBy: ['SwiftUI', 'Animation Hitches'],
        excludedFromInteractionTrace: true,
      },
    },
    firstContent,
    bodyInvalidations: {
      status: swiftuiStatus,
      updateRowCount: swiftuiRows.length,
      xctraceWarningPresent: swiftuiLog.includes('Trace file had no SwiftUI data'),
    },
    interaction: measuredInteraction,
    animationHitches: hitches,
    responsiveness: {
      potentialHangThresholdMilliseconds: 250,
      potentialHangCount: hangs.count,
      maximumPotentialHangMilliseconds: hangs.maximumMilliseconds,
      potentialHangsMilliseconds: hangs.samplesMilliseconds,
    },
    timeProfiler: {
      meetingDetailViewSymbolsPresent: profiler.includes('MeetingDetailView.body.getter'),
      transcriptSegmentsViewSymbolsPresent: profiler.includes('TranscriptSegmentsView'),
    },
  };
}

export function buildDocument(root, traceDurationSeconds, applicationKind = 'installed-dev-bundle') {
  if (!APPLICATION_KINDS.includes(applicationKind)) {
    throw new EvidenceError(`unsupported application kind: ${applicationKind}`);
  }
  const profiles = PROFILES.map(([slug, segmentCount, interaction]) =>
    profileDocument(root, slug, segmentCount, interaction),
  );
  let xcodeLines;
  let xctrace;
  let osLines;
  try {
    xcodeLines = readFileSync(join(root, 'xcode-version.txt'), 'utf8').split(/\r?\n/);
    xctrace = readFileSync(join(root, 'xctrace-version.txt'), 'utf8').trim();
    osLines = readFileSync(join(root, 'sw-vers.txt'), 'utf8').split(/\r?\n/);
  } catch {
    throw new EvidenceError('cannot read host/toolchain metadata');
  }
  if (xcodeLines.length < 2 || !xcodeLines[0] || !xcodeLines[1]) {
    throw new EvidenceError('xcode-version.txt is incomplete');
  }
  const operatingSystem = {};
  for (const line of osLines) {
    const colon = line.indexOf(':');
    if (colon !== -1) {
      operatingSystem[line.slice(0, colon)] = line.slice(colon + 1);
    }
  }
  if (
    !Object.prototype.hasOwnProperty.call(operatingSystem, 'ProductVersion') ||
    !Object.prototype.hasOwnProperty.call(operatingSystem, 'BuildVersion')
  ) {
    throw new EvidenceError('sw-vers.txt is incomplete');
  }
  const version = operatingSystem.ProductVersion.trim();
  const build = operatingSystem.BuildVersion.trim();

  const unavailable = profiles
    .filter(profile => profile.bodyInvalidations.status === 'unavailable-toolchain')
    .map(profile => profile.fixture.segmentCount);
  const limitations = [];
  if (unavailable.length > 0) {
    limitations.push(
      `Xcode emitted no SwiftUI update rows for segment counts ${unavailable.join(', ')}; ` +
        'the baseline records tool unavailability and does not represent body invalidations as zero.',
    );
  }
  return {
    schemaVersion: 2,
    generatedAt: new Date().toISOString(),
    host: {
      operatingSystem: version,
      operatingSystemBuild: build,
      architecture: machine(),
    },
    toolchain: {
      xcode: xcodeLines[0],
      xcodeBuild: xcodeLines[1].startsWith('Build version ')
        ? xcodeLines[1].slice('Build version '.length)
        : xcodeLines[1],
      xctrace,
      traceDurationSeconds,
    },
    profiles,
    limitations,
    reproduction: {
      script: 'scripts/run-detail-ui-baseline.sh',
      applicationKind,
      releaseApplicationProtected: true,
      userLibraryAccess: 'none',
    },
  };
}

function parseArgs(argv) {
  const options = {
    input: null,
    output: null,
    traceDuration: null,
    applicationKind: 'installed-dev-bundle',
  };
  for (let i = 0; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--input' && i + 1 < argv.length) {
      options.input = argv[++i];
    } else if (token.startsWith('--input=')) {
      options.input = token.slice('--input='.length);
    } else if (token === '--output' && i + 1 < argv.length) {
      options.output = argv[++i];
    } else if (token.startsWith('--output=')) {
      options.output = token.slice('--output='.length);
    } else if (token === '--trace-duration' && i + 1 < argv.length) {
      options.traceDuration = argv[++i];
    } else if (token.startsWith('--trace-duration=')) {
      options.traceDuration = token.slice('--trace-duration='.length);
    } else if (token === '--application-kind' && i + 1 < argv.length) {
      options.applicationKind = argv[++i];
    } else if (token.startsWith('--application-kind=')) {
      options.applicationKind = token.slice('--application-kind='.length);
    } else {
      throw new EvidenceError(`unexpected argument: ${token}`);
    }
  }
  if (!options.input || !options.output || options.traceDuration === null) {
    throw new EvidenceError(
      'usage: meeting_detail_performance.mjs --input DIR --output PATH --trace-duration SECONDS',
    );
  }
  if (!/^-?\d+$/.test(options.traceDuration)) {
    throw new EvidenceError('trace duration must be an integer');
  }
  options.traceDuration = Number.parseInt(options.traceDuration, 10);
  return options;
}

export function main(argv = process.argv.slice(2)) {
  try {
    const options = parseArgs(argv);
    if (options.traceDuration < 1) {
      throw new EvidenceError('trace duration must be positive');
    }
    const document = buildDocument(
      options.input,
      options.traceDuration,
      options.applicationKind,
    );
    mkdirSync(dirname(options.output), {recursive: true});
    writeFileSync(options.output, `${canonicalJson(document, 2)}\n`, 'utf8');
    process.stdout.write(`Meeting Detail performance baseline verified: ${options.output}\n`);
    return 0;
  } catch (error) {
    process.stderr.write(
      `meeting-detail-performance: ${error instanceof Error ? error.message : String(error)}\n`,
    );
    return 1;
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  process.exit(main());
}
