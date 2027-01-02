#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Global hooks slow every fixture commit, and a global ignore file can hide a missing .gitignore rule.
export GIT_CONFIG_GLOBAL=/dev/null

node --test scripts/ci_time_*.test.mjs scripts/ci_swift_cache_key.test.mjs scripts/ci_local_cache.test.mjs scripts/local_pr_gate.test.mjs scripts/vm_sequoia_smoke.test.mjs scripts/ui_nightly_health.test.mjs scripts/swift_test_scope.test.mjs scripts/check_english_source.test.mjs scripts/verify_nightly_for_release.test.mjs scripts/swift_test_failure_summary.test.mjs scripts/pr_evidence.test.mjs scripts/ui_test_hosted_seconds.test.mjs scripts/ui_host.test.mjs scripts/run_xctest_pool.test.mjs scripts/ui_test_execution.test.mjs scripts/check_ui_interruption_safety.test.mjs scripts/check_ui_test_host.test.mjs scripts/ui_test_runtime.test.mjs scripts/ui_test_ci_gate.test.mjs scripts/ui_test_scope.test.mjs scripts/export_localizations.test.mjs scripts/materialize_cloudkit_entitlements.test.mjs scripts/release_notes.test.mjs scripts/verify_release_appcast.test.mjs scripts/verify_drift.test.mjs scripts/benchmark_watchdog.test.mjs scripts/live_question_training.test.mjs scripts/retrieval_chunk_resource_fixture.test.mjs scripts/apuntador_web_fixture.test.mjs scripts/meeting_detail_performance.test.mjs scripts/meeting_detail_contract.test.mjs scripts/strict_json.test.mjs scripts/commitment_quality.test.mjs scripts/meeting_memory_graph_quality.test.mjs scripts/meeting_memory_graph_query_receipt.test.mjs scripts/apuntador_validation.test.mjs scripts/ask_quality.test.mjs scripts/ask_quality_pair.test.mjs scripts/ask_quality_attribution.test.mjs scripts/ask_answer_quality.test.mjs scripts/retrieval_chunk_evidence.test.mjs scripts/collect_field_evidence.test.mjs scripts/semantic_scale_manifest.test.mjs scripts/commitment_link_quality.test.mjs scripts/commitment_link_policy_review.test.mjs scripts/exact_path_matrix.test.mjs scripts/exact_path_cross_host.test.mjs scripts/exact_path_baseline.test.mjs scripts/exact_path_mutation_matrix.test.mjs scripts/exact_path_mutation_cross_host.test.mjs scripts/exact_path_mutation_baseline.test.mjs scripts/release_reliability.test.mjs scripts/source_integration_qualification.test.mjs scripts/production_sync_qualification.test.mjs scripts/production_sync_qualification_packaging.test.mjs scripts/assistive_technology_qualification.test.mjs scripts/perf_host_readiness.test.mjs scripts/resource_host_observation.test.mjs scripts/live_assist_validation.test.mjs scripts/long_capture_evidence.test.mjs scripts/resource_baseline.test.mjs scripts/apuntador_leak_baseline.test.mjs scripts/candidate_automation.test.mjs scripts/repository_hygiene.test.mjs scripts/mlx_metallib.test.mjs scripts/swift_backdeploy_libs.test.mjs scripts/polar_release_pins.test.mjs scripts/sync_site_release.test.mjs scripts/generate-rss.test.mjs scripts/inject_site_config.test.mjs scripts/verify_signing_identity.test.mjs scripts/dictation_ratchet.test.mjs

failures=0

node scripts/dictation_ratchet.mjs || failures=1
node scripts/ui_test_scope.mjs --validate-catalog || failures=1
node scripts/check_english_source.mjs || failures=1
node scripts/retrieval_chunk_resource_fixture.mjs verify-public --fixture Fixtures/RetrievalChunkResource/public-bilingual-homogeneous-v1.json || failures=1
node scripts/apuntador_web_fixture.mjs verify-public --fixture Fixtures/ApuntadorWeb/public-local-v1.json >/dev/null || failures=1
node scripts/commitment_quality.mjs validate --fixture Fixtures/CommitmentQuality/public-synthetic-v1.json >/dev/null || failures=1
node scripts/meeting_memory_graph_quality.mjs verify-public --fixture Fixtures/MeetingMemoryGraph/public-synthetic-v1.json >/dev/null || failures=1
node scripts/apuntador_validation.mjs verify-public --fixture Fixtures/ApuntadorValidation/public-bilingual-v1.json --budget docs/evidence/apuntador-validation-budget.json >/dev/null || failures=1
node scripts/ask_quality.mjs verify-public --fixture Fixtures/AskQuality/public-synthetic-v1.json >/dev/null || failures=1
node scripts/ask_quality.mjs verify-public --fixture Fixtures/AskQuality/public-synthetic-v2.json >/dev/null || failures=1
node scripts/commitment_link_quality.mjs validate --fixture Fixtures/CommitmentLinkQuality/public-synthetic-v1.json >/dev/null || failures=1
node scripts/live_assist_validation.mjs verify-public --fixture Fixtures/LiveAssistValidation/public-bilingual-v1.json --budget docs/evidence/live-assist-validation-budget.json >/dev/null || failures=1

forbidden_tracked='^(\.agents|\.claude|\.codex|\.design-sync|\.planning|\.tickets|plans|tickets|docs/plans|docs/tickets|artifacts|screenshots|test-results)/|^docs/(ROADMAP\.md|refactor-20260714\.md|STRATEGY-20260716\.md)$|(^|/)(DerivedData|xcuserdata)/|\.xcodeproj/|\.xcresult/|\.profraw$|\.profdata$|\.xcactivitylog$'
tracked_forbidden="$(git ls-files | grep -E "$forbidden_tracked" || true)"
if [[ -n "$tracked_forbidden" ]]; then
  echo "Ephemeral/generated files must not be tracked:" >&2
  echo "$tracked_forbidden" >&2
  failures=1
fi

tracked_ignored="$(git ls-files -ci --exclude-standard || true)"
if [[ -n "$tracked_ignored" ]]; then
  echo "Tracked files also match .gitignore:" >&2
  echo "$tracked_ignored" >&2
  failures=1
fi

conflict_markers="$(git grep -nEI '^(<{7}|\|{7}|>{7})( |$)' -- . 2>/dev/null || true)"
if [[ -n "$conflict_markers" ]]; then
  echo "Unresolved merge-conflict markers in tracked files:" >&2
  echo "$conflict_markers" >&2
  failures=1
fi

# Ticket keys and local execution-band identifiers belong in private planning,
# not tracked repository files. Durable public architecture references such as
# D116 and Band 6 are intentionally not ticket keys and remain valid project
# documentation.
private_ref_pattern='(^|[^[:alnum:]_])(ENG|JIRA|TICKET|TASK|STORY|EPIC|SPIKE|PORTAVOZ|PV|APT|APUN)-[0-9]{1,6}([^[:alnum:]_]|$)'
if ! printf 'APT-%s\nAPUN-%s\n' 7 5 | grep -Eq "$private_ref_pattern"; then
  echo "Internal-reference pattern does not recognize local execution bands." >&2
  failures=1
fi
ticket_refs="$(
  git grep -nEI "$private_ref_pattern" -- \
    . 2>/dev/null || true
)"
if [[ -n "$ticket_refs" ]]; then
  echo "Internal ticket references found in tracked repository files:" >&2
  echo "$ticket_refs" >&2
  failures=1
fi

# Every `uses` must have one plain form, so quoted, flow-style and unpinned
# references are all rejected without parsing YAML.
mutable_actions="$(
  grep -rnE --include='*.yml' --include='*.yaml' \
    "(^|[[:space:][{,\"'])uses[\"']?[[:space:]]*:|[?][[:space:]]+[\"']?uses" .github \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]+(\./[^[:space:]]+|[[:alnum:]_.-]+/[^[:space:]@"]+@[0-9a-f]{40}|docker://[^[:space:]@]+@sha256:[0-9a-f]{64})([[:space:]]+#.*)?[[:space:]]*$' || true
)"
if [[ -n "$mutable_actions" ]]; then
  echo "GitHub Actions must use immutable full-length commit SHAs, as a plain 'uses: owner/repo@<sha>':" >&2
  echo "$mutable_actions" >&2
  failures=1
fi

# YAML can spell "secrets: inherit" many ways, so the word itself is banned
# outside comment lines instead of parsing the mapping. A backslash or
# alias in the value is banned too, because either can hide the word.
inherited_secrets="$(
  grep -rniE --include='*.yml' --include='*.yaml' \
    "(^|[^[:alnum:]_])inherit([^[:alnum:]_]|$)|secrets[\"']?[[:space:]]*:(.*\\\\|[[:space:]]*[*])" .github/workflows \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true
)"
if [[ -n "$inherited_secrets" ]]; then
  echo "Workflows must pass secrets by name; 'inherit', escapes and aliases are not allowed:" >&2
  echo "$inherited_secrets" >&2
  failures=1
fi

# A UI run started from prebuilt products does not give the XCTest process the
# app's language: `-testLanguage` reaches the app, `Locale.current` in the test
# does not follow. Locale-aware expectations must read the locale the run declared
# (`UITestLocale.environmentLocale`), which the runner forwards explicitly.
ambient_locale_reads="$(
  grep -rn 'Locale\.current' Tests/PortavozUITests \
    | grep -v 'UITestSupport.swift:.*///' || true
)"
if [[ -n "$ambient_locale_reads" ]]; then
  echo "UI tests must read UITestLocale.environmentLocale, not Locale.current:" >&2
  echo "$ambient_locale_reads" >&2
  failures=1
fi

# A suite or direct preferences write from a test lands in ~/Library/Preferences,
# where cfprefsd rewrites it after any cleanup; the helper keeps suites in TMPDIR.
defaults_helper='Tests/PortavozTestSupport/IsolatedUserDefaults.swift'
suite_argument='(^|[(,])[[:space:]]*suiteName[[:space:]]*:'
preferences_write='(set|remove)PersistentDomain[[:space:]]*\(|CFPreferencesSet[[:alnum:]]*|CFPreferences[[:alnum:]]*Synchronize'
if ! grep -Eq "$suite_argument" "$defaults_helper" 2>/dev/null; then
  echo "No UserDefaults suite found in $defaults_helper; update this guard with the helper." >&2
  failures=1
fi
raw_suites="$(
  grep -rnE --include='*.swift' "$suite_argument|$preferences_write" Tests 2>/dev/null \
    | grep -v "^$defaults_helper:" || true
)"
if [[ -n "$raw_suites" ]]; then
  echo "Tests must create and write UserDefaults suites only through IsolatedUserDefaults:" >&2
  echo "$raw_suites" >&2
  failures=1
fi

# Loopback HTTP transport must never inherit system proxy, cache, cookie, or credential state.
if ! node -e '
const fs = require("node:fs");
const errors = [];
const fail = (msg) => errors.push(msg);

function scanString(src, i, stripComments) {
  let hashes = 0;
  while (src[i + hashes] === "#") hashes++;
  const start = i + hashes;
  if (src[start] !== "\"") return null;
  const multi = src.startsWith("\"\"\"", start);
  const openLen = multi ? 3 : 1;
  const hashPad = "#".repeat(hashes);
  const close = (multi ? "\"\"\"" : "\"") + hashPad;
  const interpOpen = "\\" + hashPad + "(";
  let j = start + openLen;
  let out = stripComments ? src.slice(i, j) : "";
  while (j < src.length) {
    if (src.startsWith(interpOpen, j)) {
      if (stripComments) out += interpOpen;
      j += interpOpen.length;
      const interp = scanInterpolation(src, j, stripComments);
      if (stripComments) out += interp.text;
      j = interp.end;
      continue;
    }
    if (src[j] === "\\" && src.startsWith(hashPad, j + 1)) {
      const next = j + 2 + hashes;
      if (stripComments) out += src.slice(j, next);
      j = next;
      continue;
    }
    if (src.startsWith(close, j)) {
      const end = j + close.length;
      if (stripComments) out += close;
      return { end, text: out };
    }
    if (stripComments) out += src[j];
    j++;
  }
  return { end: src.length, text: out };
}

function scanInterpolation(src, i, stripComments) {
  let depth = 1;
  let out = "";
  let j = i;
  while (j < src.length && depth > 0) {
    const ch = src[j];
    if (ch === "#" || ch === "\"") {
      const s = scanString(src, j, stripComments);
      if (s !== null) { if (stripComments) out += s.text; j = s.end; continue; }
    }
    if (ch === "/" && src[j + 1] === "/") {
      j += 2;
      while (j < src.length && src[j] !== "\n") j++;
      if (stripComments) out += "\n";
      continue;
    }
    if (ch === "/" && src[j + 1] === "*") {
      let cdepth = 1;
      j += 2;
      while (j < src.length && cdepth > 0) {
        if (src[j] === "/" && src[j + 1] === "*") { cdepth++; j += 2; }
        else if (src[j] === "*" && src[j + 1] === "/") { cdepth--; j += 2; }
        else j++;
      }
      if (stripComments) out += " ";
      continue;
    }
    if (ch === "(") depth++;
    else if (ch === ")") depth--;
    if (stripComments) out += ch;
    j++;
  }
  return { end: j, text: out };
}

function skipString(src, i) {
  const s = scanString(src, i, false);
  return s ? s.end : -1;
}

function stripSwiftComments(src) {
  let out = "";
  let i = 0;
  while (i < src.length) {
    const ch = src[i];
    if (ch === "#" || ch === "\"") {
      const s = scanString(src, i, true);
      if (s !== null) { out += s.text; i = s.end; continue; }
    }
    if (ch === "/" && src[i + 1] === "/") {
      i += 2;
      while (i < src.length && src[i] !== "\n") i++;
      out += "\n";
      continue;
    }
    if (ch === "/" && src[i + 1] === "*") {
      let depth = 1;
      i += 2;
      while (i < src.length && depth > 0) {
        if (src[i] === "/" && src[i + 1] === "*") { depth++; i += 2; }
        else if (src[i] === "*" && src[i + 1] === "/") { depth--; i += 2; }
        else i++;
      }
      out += " ";
      continue;
    }
    out += ch;
    i++;
  }
  return out;
}

function extractBlock(src, anchorRe) {
  const m = anchorRe.exec(src);
  if (!m) return null;
  let i = m.index + m[0].length;
  while (i < src.length && src[i] !== "{") {
    if (src[i] === "#" || src[i] === "\"") {
      const end = skipString(src, i);
      if (end !== -1) { i = end; continue; }
    }
    i++;
  }
  if (i >= src.length) return null;
  const open = i;
  let depth = 0;
  while (i < src.length) {
    if (src[i] === "#" || src[i] === "\"") {
      const end = skipString(src, i);
      if (end !== -1) { i = end; continue; }
    }
    if (src[i] === "{") depth++;
    else if (src[i] === "}") {
      depth--;
      if (depth === 0) return { start: open, end: i + 1, body: src.slice(open + 1, i) };
    }
    i++;
  }
  return null;
}

function extractSwitchArms(body) {
  const sw = extractBlock(body, /\bswitch\s+scope\b/);
  if (!sw) return null;
  const markers = [];
  const re = /\b(?:case\s+\.(\w+)|default)\s*:/g;
  let m;
  while ((m = re.exec(sw.body)) !== null) {
    markers.push({ name: m[1] || "default", start: m.index, bodyStart: m.index + m[0].length });
  }
  const arms = {};
  for (let k = 0; k < markers.length; k++) {
    const end = k + 1 < markers.length ? markers[k + 1].start : sw.body.length;
    arms[markers[k].name] = sw.body.slice(markers[k].bodyStart, end);
  }
  return arms;
}

function readClean(path, label) {
  if (!fs.existsSync(path)) { fail(`Missing ${path}; ${label}`); return null; }
  return stripSwiftComments(fs.readFileSync(path, "utf8"));
}

const loopbackPath = "Sources/IntelligenceKit/LoopbackURLSession.swift";
const loopback = readClean(loopbackPath, "loopback HTTP isolation is required.");
if (loopback !== null) {
  const reqs = [
    ["connectionProxyDictionary = [:]", /\bconnectionProxyDictionary\s*=\s*\[:\]/],
    ["urlCache = nil", /\burlCache\s*=\s*nil\b/],
    ["httpCookieStorage = nil", /\bhttpCookieStorage\s*=\s*nil\b/],
    ["httpCookieAcceptPolicy = .never", /\bhttpCookieAcceptPolicy\s*=\s*\.never\b/],
    ["httpShouldSetCookies = false", /\bhttpShouldSetCookies\s*=\s*false\b/],
    ["urlCredentialStorage = nil", /\burlCredentialStorage\s*=\s*nil\b/],
    ["requestCachePolicy = .reloadIgnoringLocalCacheData", /\brequestCachePolicy\s*=\s*\.reloadIgnoringLocalCacheData\b/],
    ["waitsForConnectivity = false", /\bwaitsForConnectivity\s*=\s*false\b/],
    ["URLSessionConfiguration.ephemeral", /\bURLSessionConfiguration\s*\.\s*ephemeral\b/],
    ["shared = URLSession(configuration: makeConfiguration())", /\bshared\s*=\s*URLSession\s*\(\s*configuration\s*:\s*makeConfiguration\s*\(\s*\)\s*\)/],
  ];
  for (const [label, re] of reqs) {
    if (!re.test(loopback)) fail(`${loopbackPath} must set ${label}.`);
  }
  if (/\bconnectionProxyDictionary\s*=\s*nil\b/.test(loopback)) {
    fail(`${loopbackPath} must not set connectionProxyDictionary = nil.`);
  }
  if (/\bURLSession\s*\.\s*shared\b/.test(loopback)) {
    fail(`${loopbackPath} must not reference URLSession.shared.`);
  }
}

const ollamaPath = "Sources/IntelligenceKit/OllamaService.swift";
const ollama = readClean(ollamaPath, "loopback Ollama session guard could not run.");
if (ollama !== null) {
  if (/\bURLSession\s*(?:\.\s*init\s*)?\(/.test(ollama)) {
    fail(`${ollamaPath} must not construct URLSession(...) or URLSession.init(...); use LoopbackURLSession.shared.`);
  }
  if (/\bURLSession\s*\.\s*shared\b/.test(ollama)) {
    fail(`${ollamaPath} must not reference URLSession.shared; use LoopbackURLSession.shared.`);
  }
  if (/(?:^|[^\w.])\.\s*shared\b/.test(ollama)) {
    fail(`${ollamaPath} must not use bare .shared; use LoopbackURLSession.shared.`);
  }
  const defaults = ollama.match(/session\s*:\s*URLSession\s*=\s*LoopbackURLSession\s*\.\s*shared\b/g) || [];
  if (defaults.length < 3) {
    fail(`${ollamaPath} must default all 3 probe methods to LoopbackURLSession.shared (found ${defaults.length}).`);
  }
  if (!/\bhttpShouldHandleCookies\s*=\s*false\b/.test(ollama)) {
    fail(`${ollamaPath} must set httpShouldHandleCookies = false.`);
  }
  if (!/\bcachePolicy\s*=\s*\.reloadIgnoringLocalCacheData\b/.test(ollama)) {
    fail(`${ollamaPath} must set cachePolicy = .reloadIgnoringLocalCacheData.`);
  }
}

const gatewayPath = "Sources/IntegrationsKit/URLSessionDataEgressGateway.swift";
const gateway = readClean(gatewayPath, "loopback gateway session guard could not run.");
if (gateway !== null) {
  if (/\b(?:session|injectedSession)\s*:\s*(?:Foundation\s*\.\s*)?URLSession\??\s*=\s*(?:(?:Foundation\s*\.\s*)?URLSession)?\s*\.\s*shared\b/.test(gateway)) {
    fail(`${gatewayPath} must not default session or injectedSession to URLSession.shared.`);
  }
  const sessionFn = extractBlock(gateway, /\bfunc\s+session\s*\(\s*for\s+scope\s*:/);
  if (!sessionFn) {
    fail(`${gatewayPath} must define func session(for scope: ...).`);
  } else {
    const outside = gateway.slice(0, sessionFn.start) + gateway.slice(sessionFn.end);
    if (/\bURLSession\s*\.\s*shared\b/.test(outside)) {
      fail(`${gatewayPath} must not reference URLSession.shared outside session(for:).`);
    }
    const arms = extractSwitchArms(sessionFn.body);
    if (!arms || !arms.localDevice || !arms.remote) {
      fail(`${gatewayPath} session(for:) must switch on scope with .localDevice and .remote arms.`);
    } else {
      if (!/\breturn\s+LoopbackURLSession\s*\.\s*shared\b/.test(arms.localDevice) ||
          /\b(?:Foundation\s*\.\s*)?URLSession\s*\.\s*shared\b/.test(arms.localDevice) ||
          /=\s*\.\s*shared\b/.test(arms.localDevice) ||
          /\breturn\s+(?:(?:Foundation\s*\.\s*)?URLSession)?\s*\.\s*shared\b/.test(arms.localDevice)) {
        fail(`${gatewayPath} must return LoopbackURLSession.shared (not URLSession.shared or .shared) for case .localDevice.`);
      }
      if (!/\breturn\s+(?:(?:Foundation\s*\.\s*)?URLSession)?\s*\.\s*shared\b/.test(arms.remote) ||
          /\bLoopbackURLSession\s*\.\s*shared\b/.test(arms.remote)) {
        fail(`${gatewayPath} must return URLSession.shared or .shared (not LoopbackURLSession.shared) for case .remote.`);
      }
    }
  }
  const performFn = extractBlock(gateway, /\bfunc\s+perform\s*\(/);
  if (!performFn) {
    fail(`${gatewayPath} must define func perform(...).`);
  } else {
    if (!/\bSelf\s*\.\s*normalizedRequest\s*\(/.test(performFn.body)) {
      fail(`${gatewayPath} perform(_:metadata:) must invoke Self.normalizedRequest(...).`);
    }
    if (!/\bLoopbackModelGuard\s*\(\s*session\s*:\s*session\s*\)/.test(performFn.body)) {
      fail(`${gatewayPath} perform(_:metadata:) must pass the scope-selected session to LoopbackModelGuard.`);
    }
  }
}

const discoveryPath = "Sources/IntegrationsKit/BYOKModelDiscovery.swift";
const discovery = readClean(discoveryPath, "loopback BYOK discovery session guard could not run.");
if (discovery !== null) {
  if (!/\blet\s+scope\s*=\s*DataEgressDestination\s*\(\s*url\s*:\s*validated\s*\)\s*\.\s*scope\b/.test(discovery)) {
    fail(`${discoveryPath} must bind let scope = DataEgressDestination(url: validated).scope.`);
  }
  if (!/\bSelf\s*\.\s*sessionConfiguration\s*\(\s*for\s*:\s*scope\s*,\s*timeoutInterval\s*:\s*timeoutInterval\s*\)/.test(discovery)) {
    fail(`${discoveryPath} must call Self.sessionConfiguration(for: scope, timeoutInterval: timeoutInterval).`);
  }
  const configFn = extractBlock(discovery, /\bstatic\s+func\s+sessionConfiguration\s*\(/);
  if (!configFn) {
    fail(`${discoveryPath} must define static func sessionConfiguration(...).`);
  } else {
    const arms = extractSwitchArms(configFn.body);
    if (!arms || !arms.localDevice || !arms.remote) {
      fail(`${discoveryPath} sessionConfiguration must switch on scope with .localDevice and .remote arms.`);
    } else {
      const ephemeralRe = /(?:^|[^\w])(?:URLSessionConfiguration\s*)?\.\s*ephemeral\b/;
      if (!/\bLoopbackURLSession\s*\.\s*makeConfiguration\s*\(\s*\)/.test(arms.localDevice) ||
          ephemeralRe.test(arms.localDevice)) {
        fail(`${discoveryPath} must use LoopbackURLSession.makeConfiguration() (not .ephemeral) for case .localDevice.`);
      }
      if (!ephemeralRe.test(arms.remote) ||
          /\bLoopbackURLSession\s*\.\s*makeConfiguration\s*\(\s*\)/.test(arms.remote)) {
        fail(`${discoveryPath} must use .ephemeral (not LoopbackURLSession.makeConfiguration()) for case .remote.`);
      }
    }
  }
}

if (errors.length > 0) {
  for (const e of errors) console.error(e);
  process.exit(1);
}
'; then
  failures=1
fi

# SwiftLint only covers `Sources`, so a test file has no size ceiling of its own.
# The architecture ratchets grew to a single 13.5k-line class before they were
# split by family; this keeps any test file from becoming that again.
oversized_tests="$(
  find Tests -name '*.swift' -print0 \
    | xargs -0 wc -l \
    | awk '$2 != "total" && $1 > 2400 { print $1 " " $2 }' || true
)"
if [[ -n "$oversized_tests" ]]; then
  echo "Test files must stay under 2400 lines; split them by family:" >&2
  echo "$oversized_tests" >&2
  failures=1
fi

ignore_probes=(
  .agents/session.md
  .codex/plan.md
  .design-sync/config.json
  .planning/next-slice.md
  .tickets/LOCAL-123.md
  plans/local-plan.md
  tickets/LOCAL-123.md
  docs/plans/local-plan.md
  docs/tickets/LOCAL-123.md
  docs/ROADMAP.md
  docs/refactor-20260714.md
  docs/STRATEGY-20260716.md
  PLAN.md
  TODO.md
  HANDOFF.md
  reports/local-audit.md
  scratch/notes.md
  private-evidence/commitment-link/private-pack.json
  artifacts/ui/result.txt
  screenshots/local-smoke.png
  test-results/run.json
  local-ui.xcresult/Info.plist
)

for probe in "${ignore_probes[@]}"; do
  if ! git check-ignore --quiet "$probe"; then
    echo "Expected local artifact is not ignored: $probe" >&2
    failures=1
  fi
done

bash -n scripts/make-app.sh
bash -n scripts/build-mlx-metallib.sh
bash -n scripts/make-release.sh
bash -n scripts/make-production-sync-qualification-app.sh
bash -n scripts/verify-cloudkit-capabilities.sh
bash -n scripts/run-release-reliability-gates.sh
bash -n scripts/run-ui-tests.sh
bash -n scripts/make-ui-host.sh
bash -n scripts/build-ui-host-products.sh
bash -n scripts/pr-evidence.sh
bash -n scripts/check-swift-cache-size.sh
bash -n scripts/run-ci-swiftlint.sh
bash -n scripts/install-ci-xcodegen.sh
bash -n scripts/verify-ci-toolchain.sh
bash -n scripts/check-ios-portability.sh
bash -n scripts/run-resource-baseline.sh
bash -n scripts/perf-binary.sh
bash -n scripts/run-perf-ledger.sh
bash -n scripts/run-scale-baseline.sh
bash -n scripts/run-semantic-scale-baseline.sh
bash -n scripts/run-spotlight-scale-baseline.sh
bash -n scripts/run-resource-recording-baseline.sh
bash -n scripts/run-live-assist-validation.sh
bash -n scripts/run-apuntador-leak-baseline.sh
bash -n scripts/run-exact-path-mutation-benchmark.sh
bash -n scripts/run-exact-path-mutation-host-matrix.sh
bash -n scripts/run-correction-composition-benchmark.sh
bash -n scripts/run-commitment-radar-benchmark.sh
bash -n scripts/run-graph-scale-benchmark.sh
bash -n scripts/check-pr-local.sh
bash -n scripts/run-ui-tests-changed-fast.sh
bash -n scripts/run-vm-sequoia-smoke.sh
bash -n scripts/vm-sequoia-guest-smoke.sh
bash -n scripts/git-hooks/pre-push
bash -n scripts/check-legacy-tooling.sh

if [[ "$failures" -ne 0 ]]; then
  exit 1
fi

echo "Repository hygiene passed: no tracked local state or ticket-key leakage."
