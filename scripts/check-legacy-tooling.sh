#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Required legacy contracts; migrate with equivalent coverage before removal.
node -e '
const {spawn} = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");

const rawWorkers = process.env.PORTAVOZ_TOOLING_WORKERS || "";
let workers;
if (rawWorkers) {
  if (!/^[0-9]+$/.test(rawWorkers) || Number(rawWorkers) < 1 || Number(rawWorkers) > 32) {
    console.error("PORTAVOZ_TOOLING_WORKERS must be an integer within 1...32.");
    process.exit(64);
  }
  workers = Number(rawWorkers);
} else {
  const cpuCount = typeof os.availableParallelism === "function" ? os.availableParallelism() : os.cpus().length;
  workers = Math.max(1, Math.min(8, cpuCount || 4));
}

function tokenize(command) {
  const argv = [];
  let token = "";
  let quote = null;
  let escaping = false;
  for (let i = 0; i < command.length; i += 1) {
    const ch = command[i];
    if (escaping) {
      token += ch;
      escaping = false;
    } else if (quote === "\x27") {
      if (ch === "\x27") quote = null;
      else token += ch;
    } else if (quote === "\"") {
      if (ch === "\\") escaping = true;
      else if (ch === "\"") quote = null;
      else token += ch;
    } else if (ch === "\\") {
      escaping = true;
    } else if (ch === "\x27" || ch === "\"") {
      quote = ch;
    } else if (/\s/.test(ch)) {
      if (token.length > 0) {
        argv.push(token);
        token = "";
      }
    } else {
      token += ch;
    }
  }
  if (escaping || quote !== null) {
    throw new Error(`Unterminated escape or quote in command: ${command}`);
  }
  if (token.length > 0) argv.push(token);
  return argv;
}

const commands = [];
let current = "";
for (const rawLine of fs.readFileSync(0, "utf8").split(/\r?\n/)) {
  const line = rawLine.trim();
  if (!line || line.startsWith("#")) continue;
  if (line.endsWith("\\")) {
    current += line.slice(0, -1).trimEnd() + " ";
  } else {
    commands.push((current + line).trim());
    current = "";
  }
}
if (current) commands.push(current.trim());
if (commands.length === 0) {
  console.error("No legacy tooling commands to execute.");
  process.exit(2);
}

let nextIndex = 0;
let firstFailureCode = 0;
const failures = [];
const activeChildren = new Set();

function terminateActive(sig = "SIGTERM") {
  for (const child of activeChildren) {
    try { child.kill(sig); } catch {}
  }
}

for (const sig of ["SIGINT", "SIGTERM"]) {
  process.on(sig, () => {
    if (firstFailureCode === 0) firstFailureCode = sig === "SIGINT" ? 130 : 143;
    terminateActive(sig);
  });
}

function runOne(command) {
  const argv = tokenize(command);
  return new Promise((resolve) => {
    const child = spawn(argv[0], argv.slice(1), {stdio: ["ignore", "pipe", "pipe"]});
    activeChildren.add(child);
    const outChunks = [];
    const errChunks = [];
    child.stdout.on("data", (chunk) => outChunks.push(chunk));
    child.stderr.on("data", (chunk) => errChunks.push(chunk));
    child.on("error", (err) => {
      activeChildren.delete(child);
      resolve({command, code: 127, signal: null, stdout: Buffer.concat(outChunks).toString("utf8"), stderr: String(err)});
    });
    child.on("close", (code, signal) => {
      activeChildren.delete(child);
      resolve({
        command,
        code: code ?? (signal ? 128 : 0),
        signal: signal ?? null,
        stdout: Buffer.concat(outChunks).toString("utf8"),
        stderr: Buffer.concat(errChunks).toString("utf8"),
      });
    });
  });
}

async function worker() {
  while (firstFailureCode === 0) {
    const idx = nextIndex++;
    if (idx >= commands.length) return;
    const result = await runOne(commands[idx]);
    if (result.code !== 0) {
      if (firstFailureCode === 0) {
        firstFailureCode = result.code;
        failures.push(result);
        terminateActive("SIGTERM");
      }
      return;
    }
  }
}

Promise.all(Array.from({length: Math.min(workers, commands.length)}, () => worker())).then(() => {
  if (firstFailureCode !== 0) {
    for (const f of failures) {
      const detail = f.signal ? `signal ${f.signal}` : `exit ${f.code}`;
      console.error(`FAILED (${detail}): ${f.command}`);
      if (f.stdout) process.stderr.write(f.stdout.endsWith("\n") ? f.stdout : f.stdout + "\n");
      if (f.stderr) process.stderr.write(f.stderr.endsWith("\n") ? f.stderr : f.stderr + "\n");
    }
    process.exit(firstFailureCode);
  }
  console.log(`Legacy tooling passed: ${commands.length} checks across ${workers} workers.`);
});
' <<'COMMANDS'
python3 scripts/ui_test_scope.py --validate-catalog
python3 -m unittest Tests.Tooling.test_collect_field_evidence
python3 -m unittest Tests.Tooling.test_release_reliability
python3 -m unittest Tests.Tooling.test_make_release
python3 -m unittest Tests.Tooling.test_release_notes
python3 -m unittest Tests.Tooling.test_deployment_floor
python3 -m unittest Tests.Tooling.test_site_interactions
python3 -m unittest Tests.Tooling.test_dev_install
python3 -m unittest Tests.Tooling.test_candidate_automation
python3 -m unittest Tests.Tooling.test_perf_binary
python3 -m unittest Tests.Tooling.test_perf_host_readiness
python3 -m unittest Tests.Tooling.test_apuntador_leak_baseline
python3 -m unittest Tests.Tooling.test_benchmark_watchdog
python3 -m unittest Tests.Tooling.test_source_integration_qualification
python3 -m unittest Tests.Tooling.test_verify_cloudkit_capabilities
python3 -m unittest Tests.Tooling.test_production_sync_qualification
python3 -m unittest Tests.Tooling.test_production_sync_qualification_packaging
python3 -m unittest Tests.Tooling.test_assistive_technology_qualification
python3 -m unittest Tests.Tooling.test_swift_test_failure_summary
python3 -m unittest Tests.Tooling.test_ci_workflow
python3 -m unittest Tests.Tooling.test_ci_swift_cache
python3 -m unittest Tests.Tooling.test_ci_time_report
python3 -m unittest Tests.Tooling.test_ci_swift_source_stamps
python3 -m unittest Tests.Tooling.test_ios_portability
python3 -m unittest Tests.Tooling.test_ui_nightly_health
python3 -m unittest Tests.Tooling.test_pr_evidence
python3 -m unittest Tests.Tooling.test_swift_test_scope
python3 -m unittest Tests.Tooling.test_ui_test_ci_gate
python3 -m unittest Tests.Tooling.test_ui_test_execution
python3 -m unittest Tests.Tooling.test_ui_interruption_evidence_archive
python3 -m unittest Tests.Tooling.test_ui_interruption_safety
python3 -m unittest Tests.Tooling.test_app_payload_permissions
python3 -m unittest Tests.Tooling.test_release_symbols
python3 -m unittest Tests.Tooling.test_ui_bundle_metadata
python3 -m unittest Tests.Tooling.test_ui_host
python3 -m unittest Tests.Tooling.test_ui_copy_policy
python3 -m unittest Tests.Tooling.test_commitment_quality
python3 scripts/commitment_quality.py validate \
  --fixture Fixtures/CommitmentQuality/public-synthetic-v1.json
python3 -m unittest Tests.Tooling.test_meeting_memory_graph_quality
python3 -m unittest Tests.Tooling.test_meeting_memory_graph_query_receipt
python3 scripts/meeting_memory_graph_quality.py verify-public \
  --fixture Fixtures/MeetingMemoryGraph/public-synthetic-v1.json
python3 -m unittest Tests.Tooling.test_commitment_link_quality
python3 -m unittest Tests.Tooling.test_commitment_link_policy_review
python3 scripts/commitment_link_quality.py validate \
  --fixture Fixtures/CommitmentLinkQuality/public-synthetic-v1.json
python3 -m unittest Tests.Tooling.test_resource_baseline
python3 -m unittest Tests.Tooling.test_resource_host_observation
python3 -m unittest Tests.Tooling.test_exact_path_matrix
python3 -m unittest Tests.Tooling.test_exact_path_mutation_matrix
python3 -m unittest Tests.Tooling.test_exact_path_mutation_cross_host
python3 -m unittest Tests.Tooling.test_exact_path_mutation_baseline
python3 -m unittest Tests.Tooling.test_exact_path_cross_host
python3 -m unittest Tests.Tooling.test_exact_path_baseline
python3 -m unittest Tests.Tooling.test_ask_quality
python3 -m unittest Tests.Tooling.test_ask_quality_pair
python3 -m unittest Tests.Tooling.test_ask_quality_attribution
python3 -m unittest Tests.Tooling.test_retrieval_chunk_resource_fixture
python3 -m unittest Tests.Tooling.test_retrieval_chunk_evidence
python3 -m unittest Tests.Tooling.test_semantic_scale_manifest
python3 scripts/ask_quality.py verify-public \
  --fixture Fixtures/AskQuality/public-synthetic-v1.json
python3 scripts/ask_quality.py verify-public \
  --fixture Fixtures/AskQuality/public-synthetic-v2.json
python3 scripts/retrieval_chunk_resource_fixture.py verify-public \
  --fixture Fixtures/RetrievalChunkResource/public-bilingual-homogeneous-v1.json
python3 -m unittest Tests.Tooling.test_apuntador_validation
python3 -m unittest Tests.Tooling.test_apuntador_web_fixture
python3 -m unittest Tests.Tooling.test_live_assist_validation
python3 -m unittest Tests.Tooling.test_live_question_training
python3 -m unittest Tests.Tooling.test_run_swift_tests
python3 -m unittest Tests.Tooling.test_run_xctest_pool
python3 scripts/apuntador_validation.py verify-public \
  --fixture Fixtures/ApuntadorValidation/public-bilingual-v1.json \
  --budget docs/evidence/apuntador-validation-budget.json
python3 scripts/apuntador_web_fixture.py verify-public \
  --fixture Fixtures/ApuntadorWeb/public-local-v1.json
python3 scripts/live_assist_validation.py verify-public \
  --fixture Fixtures/LiveAssistValidation/public-bilingual-v1.json \
  --budget docs/evidence/live-assist-validation-budget.json
python3 -m unittest Tests.Tooling.test_ui_test_scope
python3 -m unittest Tests.Tooling.test_first_install_site
python3 -m unittest Tests.Tooling.test_ui_test_runtime
python3 -m unittest Tests.Tooling.test_run_ui_tests
python3 -m unittest Tests.Tooling.test_ui_test_host_preflight
python3 -m unittest Tests.Tooling.test_meeting_detail_contract
python3 -m unittest Tests.Tooling.test_meeting_detail_performance
COMMANDS
