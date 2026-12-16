import assert from 'node:assert/strict';
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, join} from 'node:path';
import test from 'node:test';
import * as collector from './collect-field-evidence.mjs';

function withTempDir(run) {
  const dir = mkdtempSync(join(tmpdir(), 'field-evidence-'));
  try {
    return run(dir);
  } finally {
    rmSync(dir, {recursive: true, force: true});
  }
}

function validReport() {
  return {
    formatVersion: 2,
    generatedAt: '2026-07-21T12:00:00Z',
    environment: {
      appVersion: '0.7.0',
      buildVersion: '700',
      operatingSystem: 'Version 26.0 (Build 25A123)',
      models: [{capability: 'live-transcription', state: 'installed'}],
    },
    storage: {
      schemaVersion: 15,
      privacyTrackingStartedAt: '2026-07-01T12:00:00Z',
      meetingCount: 1,
    },
    meetings: [
      {
        reference: 'meeting-0123456789ab',
        lifecycleState: 'needsAttention',
        transcriptRevision: 1,
        lastProcessingError: 'processing.transcription.failed',
        audioAssets: [
          {
            channel: 'microphone',
            role: 'local',
            container: 'caf',
            codec: 'lpcm',
            sampleRate: 48000,
            channelCount: 1,
            durationSeconds: 120,
            byteCount: 1000,
            healthStatus: 'healthy',
            peakDBFS: -1.2,
            rmsDBFS: -22.0,
          },
        ],
        transcript: {
          segmentCount: 2,
          microphoneSegmentCount: 1,
          systemSegmentCount: 1,
          attributedSegmentCount: 2,
        },
        processingJobs: [
          {
            kind: 'initial-transcription',
            inputFingerprintDigest: 'a'.repeat(64),
            state: 'succeeded',
            progress: 1,
            attempt: 1,
            maxAttempts: 3,
            createdAt: '2026-07-21T12:00:00Z',
            updatedAt: '2026-07-21T12:01:00Z',
          },
        ],
        generationRuns: [
          {
            kind: 'summary',
            providerID: 'foundation-models',
            modelID: 'local-model',
            modelRevision: '1',
            inputFingerprintDigest: 'b'.repeat(64),
            outputLanguage: 'en',
            startedAt: '2026-07-21T12:01:00Z',
            finishedAt: '2026-07-21T12:01:01Z',
            outcome: 'succeeded',
          },
        ],
        privacyReceipt: {
          status: 'all-content-stayed-on-device',
          coverage: 'complete',
          syncDisclosure: 'no-cloud-copy-recorded',
          trackingStartedAt: '2026-07-01T12:00:00Z',
          events: [
            {
              operation: 'summary-generation',
              destinationScope: 'remote',
              destinationHost: 'api.example.com',
              dataClassification: 'meeting-summary-material',
              consentSource: 'summary-engine-settings',
              providerID: 'api.example.com',
              modelID: 'support-model',
              attemptedAt: '2026-07-21T12:01:00Z',
            },
          ],
        },
      },
    ],
  };
}

function hostSnapshot() {
  return {
    physicalMemoryBytes: 16 * 1024 ** 3,
    processFootprintBytes: 123,
    processCPUSeconds: 1.25,
    thermalState: 'nominal',
    lowPowerModeEnabled: false,
    modelResidency: [],
  };
}

function writeApp(root) {
  const app = join(root, 'Portavoz Dev.app');
  const info = join(app, 'Contents', 'Info.plist');
  mkdirSync(dirname(info), {recursive: true});
  writeFileSync(
    info,
    `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>app.portavoz.mac.dev</string>
  <key>CFBundleShortVersionString</key>
  <string>0.7.0</string>
  <key>CFBundleVersion</key>
  <string>700</string>
</dict>
</plist>
`,
    'utf8',
  );
  return app;
}

function writeReport(root, payload = validReport(), name = 'portavoz-support.json') {
  const reportPath = join(root, name);
  const text = typeof payload === 'string'
    ? payload
    : JSON.stringify(payload, (_key, value) => (typeof value === 'bigint' ? `__BIGINT_${value.toString()}__` : value))
      .replace(/"__BIGINT_(-?\d+)__"/g, '$1');
  writeFileSync(reportPath, text, 'utf8');
  return reportPath;
}

function runCli(args) {
  let stdout = '';
  let stderr = '';
  const returncode = collector.main(args, {
    systemObserver: () => ({productVersion: '26.0', buildVersion: '25A123'}),
    stdout: {write(chunk) { stdout += chunk; }},
    stderr: {write(chunk) { stderr += chunk; }},
  });
  return {returncode, stdout, stderr};
}

function runCollector(report, app, output, extra = [], scenario = 'cold-live-captions') {
  return runCli([
    '--scenario',
    scenario,
    '--report',
    report,
    '--output',
    output,
    '--app',
    app,
    ...extra,
  ]);
}

function runFixture(report, app, output, fixture, extra = []) {
  return runCli([
    '--fixture',
    fixture,
    '--report',
    report,
    '--meeting-reference',
    'meeting-0123456789ab',
    '--output',
    output,
    '--app',
    app,
    ...extra,
  ]);
}

test('both support formats reach collection without claiming field proof', () => {
  for (const [version, includeHost] of [[2, false], [3, false], [3, true]]) {
    withTempDir(root => {
      const payload = validReport();
      payload.formatVersion = version;
      if (includeHost) {
        payload.environment.host = hostSnapshot();
      }
      const output = join(root, 'evidence');
      const result = runFixture(writeReport(root, payload), writeApp(root), output, 'model-cold-start');
      assert.equal(result.returncode, 0, result.stderr);
      assert.deepEqual(JSON.parse(readFileSync(join(output, 'support-before-refine.json'), 'utf8')), payload);
      const manifest = JSON.parse(readFileSync(join(output, 'manifest.json'), 'utf8'));
      assert.equal(manifest.outcome, 'incomplete');
      assert.ok(manifest.evidence.every(item => item.state === 'not-observed'));
      assert.equal(manifest.supportReports.beforeRefine.formatVersion, version);
    });
  }
});

test('collector rejects malformed host before creating an evidence directory', () => {
  const cases = [
    ['title', 'PRIVATE reunión — Don’t export'],
    ['physicalMemoryBytes', -1],
    ['physicalMemoryBytes', true],
    ['physicalMemoryBytes', 1n << 64n],
    ['processFootprintBytes', -1],
    ['processCPUSeconds', -0.1],
    ['processCPUSeconds', true],
    ['processCPUSeconds', 10n ** 400n],
    ['thermalState', 'unknown'],
    ['lowPowerModeEnabled', 1],
    ['modelResidency', {}],
    ['modelResidency', [{family: 'secret', status: 'resident', activeUseCount: 0}]],
  ];
  for (const [key, value] of cases) {
    withTempDir(root => {
      const payload = validReport();
      payload.formatVersion = 3;
      payload.environment.host = hostSnapshot();
      payload.environment.host[key] = value;
      const output = join(root, 'evidence');
      const result = runCollector(writeReport(root, payload), writeApp(root), output);
      assert.notEqual(result.returncode, 0);
      assert.match(result.stderr, /error: report\.environment\.host/);
      assert.doesNotMatch(result.stderr, /PRIVATE/);
      assert.equal(existsSync(output), false);
    });
  }
  for (const nonFinite of [Number.NaN, Number.POSITIVE_INFINITY]) {
    const payload = validReport();
    payload.formatVersion = 3;
    payload.environment.host = {...hostSnapshot(), processCPUSeconds: nonFinite};
    assert.throws(() => collector.validateReport(payload), /report\.environment\.host\.processCPUSeconds must be finite/);
  }
});

test('host residency rejects duplicate or untyped owner evidence', () => {
  const original = {family: 'liveSpeech', status: 'resident', activeUseCount: 1};
  const records = [[original, original]];
  for (const [key, value] of [
    ['status', 'failed'],
    ['activeUseCount', -1],
    ['activeUseCount', true],
    ['activeUseCount', 1n << 63n],
    ['measuredFootprintBytes', -1],
    ['measuredFootprintBytes', 1n << 64n],
    ['modelName', 'PRIVATE'],
  ]) {
    records.push([{...original, [key]: value}]);
  }
  for (const residency of records) {
    withTempDir(root => {
      const payload = validReport();
      payload.formatVersion = 3;
      payload.environment.host = {...hostSnapshot(), modelResidency: residency};
      const output = join(root, 'evidence');
      const result = runFixture(writeReport(root, payload), writeApp(root), output, 'model-cold-start');
      assert.notEqual(result.returncode, 0);
      assert.match(result.stderr, /error: report\.environment\.host\.modelResidency/);
      assert.equal(existsSync(output), false);
    });
  }
});

test('legacy format does not silently admit new host fields', () => {
  withTempDir(root => {
    const payload = validReport();
    payload.environment.host = hostSnapshot();
    const result = runCollector(writeReport(root, payload), writeApp(root), join(root, 'evidence'));
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /forbidden keys: host/);
    assert.equal(existsSync(join(root, 'evidence')), false);
  });
});

test('packages valid report without source paths', () => {
  withTempDir(root => {
    const report = writeReport(root);
    const app = writeApp(root);
    const output = join(root, 'evidence');
    const result = runCollector(report, app, output, [
      '--check', 'recording-started-before-ready=pass',
      '--check', 'captions-attached-without-restart=pass',
      '--check', 'pre-attach-audio-recovered=pass',
      '--check', 'failure-state-visible=pass',
      '--elapsed-seconds', '12.5',
    ]);

    assert.equal(result.returncode, 0, result.stderr);
    const manifest = JSON.parse(readFileSync(join(output, 'manifest.json'), 'utf8'));
    assert.equal(manifest.protocolVersion, 1);
    assert.equal(manifest.outcome, 'pass');
    assert.deepEqual(manifest.app, {version: '0.7.0', build: '700'});
    assert.deepEqual(manifest.macOS, {productVersion: '26.0', buildVersion: '25A123'});
    assert.equal(manifest.elapsedSeconds, 12.5);
    assert.equal(JSON.stringify(manifest).includes(report), false);
    assert.equal(JSON.stringify(manifest).includes(app), false);
    assert.deepEqual(JSON.parse(readFileSync(join(output, 'support-diagnostics.json'), 'utf8')), validReport());
    assert.equal(statSync(output).mode & 0o777, 0o700);
    assert.equal(statSync(join(output, 'manifest.json')).mode & 0o777, 0o600);
  });
});

test('packages canonical mixed-language fixture before and after refine', () => {
  withTempDir(root => {
    const beforePayload = validReport();
    const afterPayload = structuredClone(beforePayload);
    afterPayload.generatedAt = '2026-07-21T12:05:00Z';
    afterPayload.meetings[0].transcriptRevision = 2;
    const before = writeReport(root, beforePayload, 'before.json');
    const after = writeReport(root, afterPayload, 'after.json');
    const output = join(root, 'evidence');
    const result = runFixture(before, writeApp(root), output, 'mixed-language', [
      '--after-refine-report', after,
      '--evidence', 'recording.start.committed=pass',
      '--evidence', 'recording.stop.durable=pass',
      '--evidence', 'post-capture.admission.completed=pass',
      '--evidence', 'translation.live.separated=pass',
      '--evidence', 'refine.language.preserved=pass',
    ]);

    assert.equal(result.returncode, 0, result.stderr);
    const manifest = JSON.parse(readFileSync(join(output, 'manifest.json'), 'utf8'));
    assert.equal(manifest.protocolVersion, 2);
    assert.equal(manifest.fixture, 'mixed-language');
    assert.equal(manifest.meetingReference, 'meeting-0123456789ab');
    assert.equal(manifest.outcome, 'pass');
    assert.deepEqual(
      Object.fromEntries(manifest.evidence.map(item => [item.id, item.subsystem])),
      {
        'recording.start.committed': 'recording-start',
        'recording.stop.durable': 'stop-durability',
        'post-capture.admission.completed': 'post-capture-admission',
        'translation.live.separated': 'live-translation',
        'refine.language.preserved': 'refine',
      },
    );
    assert.equal(manifest.supportReports.beforeRefine.selectedMeeting.transcriptRevision, 1);
    assert.equal(manifest.supportReports.afterRefine.selectedMeeting.transcriptRevision, 2);
    assert.equal(statSync(join(output, 'support-before-refine.json')).isFile(), true);
    assert.equal(statSync(join(output, 'support-after-refine.json')).isFile(), true);
    assert.equal(existsSync(join(output, 'support-diagnostics.json')), false);
  });
});

test('mixed-language fixture requires after-refine report', () => {
  withTempDir(root => {
    const result = runFixture(writeReport(root), writeApp(root), join(root, 'evidence'), 'mixed-language');
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /mixed-language requires --after-refine-report/);
  });
});

test('fixture rejects evidence owned by another fixture', () => {
  withTempDir(root => {
    const result = runFixture(writeReport(root), writeApp(root), join(root, 'evidence'), 'built-in-speaker-mic', [
      '--evidence', 'refine.language.preserved=pass',
    ]);
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /unknown evidence for built-in-speaker-mic/);
  });
});

test('fixture rejects refine pass without newer transcript revision', () => {
  withTempDir(root => {
    const before = writeReport(root, validReport(), 'before.json');
    const after = writeReport(root, validReport(), 'after.json');
    const result = runFixture(before, writeApp(root), join(root, 'evidence'), 'mixed-language', [
      '--after-refine-report', after,
      '--evidence', 'refine.language.preserved=pass',
    ]);
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /cannot pass without a newer transcript revision/);
  });
});

test('fixture rejects route pass without both capture channels', () => {
  withTempDir(root => {
    const result = runFixture(writeReport(root), writeApp(root), join(root, 'evidence'), 'built-in-speaker-mic', [
      '--evidence', 'capture.route.preserved=pass',
    ]);
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /cannot pass without microphone and system assets/);
  });
});

test('rejects timestamp without UTC offset', () => {
  withTempDir(root => {
    const payload = validReport();
    payload.generatedAt = '2026-07-21T12:00:00';
    const result = runFixture(writeReport(root, payload), writeApp(root), join(root, 'evidence'), 'model-cold-start');
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /generatedAt must include a UTC offset/);
  });
});

test('rejects unknown content-bearing key', () => {
  withTempDir(root => {
    const payload = validReport();
    payload.meetings[0].title = 'SECRET meeting title';
    const result = runCollector(writeReport(root, payload), writeApp(root), join(root, 'evidence'));
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /forbidden keys: title/);
    assert.equal(existsSync(join(root, 'evidence')), false);
  });
});

test('rejects wrong support format', () => {
  withTempDir(root => {
    const payload = validReport();
    payload.formatVersion = 1;
    const result = runCollector(writeReport(root, payload), writeApp(root), join(root, 'evidence'));
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /formatVersion must be 2/);
  });
});

test('rejects natural language in identifier field', () => {
  withTempDir(root => {
    const payload = validReport();
    payload.environment.models[0].capability = 'SECRET spoken words';
    const result = runCollector(writeReport(root, payload), writeApp(root), join(root, 'evidence'));
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /capability has an unsafe value/);
  });
});

test('refuses the installed release app before reading it', () => {
  withTempDir(root => {
    const result = runCollector(writeReport(root), '/Applications/Portavoz.app', join(root, 'evidence'));
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /refusing to inspect \/Applications\/Portavoz\.app/);
  });
});

test('rejects check from another scenario', () => {
  withTempDir(root => {
    const result = runCollector(writeReport(root), writeApp(root), join(root, 'evidence'), [
      '--check', 'warning-cleared=pass',
    ]);
    assert.notEqual(result.returncode, 0);
    assert.match(result.stderr, /unknown check for cold-live-captions/);
  });
});

test('packages complete app-intents-siri evidence', () => {
  withTempDir(root => {
    const output = join(root, 'evidence');
    const result = runCollector(
      writeReport(root),
      writeApp(root),
      output,
      [
        '--check', 'shortcuts-action-visible=pass',
        '--check', 'spotlight-action-visible=pass',
        '--check', 'siri-phrase-started-recording=pass',
        '--check', 'recording-stopped-and-saved=pass',
      ],
      'app-intents-siri',
    );
    assert.equal(result.returncode, 0, result.stderr);
    const manifest = JSON.parse(readFileSync(join(output, 'manifest.json'), 'utf8'));
    assert.equal(manifest.scenario, 'app-intents-siri');
    assert.equal(manifest.outcome, 'pass');
    assert.deepEqual([...new Set(Object.values(manifest.checks))], ['pass']);
  });
});

test('test_current_macos_uses_only_the_exact_system_binary', () => {
  const responses = {
    '-productVersion': '26.0\n',
    '-buildVersion': '25A123\n',
  };
  const calls = [];
  const runner = (binary, args, options) => {
    assert.equal(binary, '/usr/bin/sw_vers');
    assert.deepEqual(options, {encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']});
    calls.push([binary, ...args]);
    return responses[args[0]];
  };

  assert.deepEqual(
    collector.currentMacos({runner}),
    {productVersion: '26.0', buildVersion: '25A123'},
  );
  assert.equal(calls.length, 2);
});

test('injected macOS observation remains fail closed', () => {
  for (const observation of [
    [],
    {productVersion: '26.0'},
    {productVersion: '26.0', buildVersion: '25A123', callerOverride: 'unsafe'},
    {productVersion: '/tmp/fake', buildVersion: '25A123'},
  ]) {
    assert.throws(() => collector.validateMacosObservation(observation), collector.EvidenceError);
  }
});
