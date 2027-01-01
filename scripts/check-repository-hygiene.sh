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

extract_uses_value() {
  local raw="$1"
  local rest=""
  rest="$(printf '%s\n' "$raw" | LC_ALL=C sed -E 's/^[[:space:]]*(-[[:space:]]+)?(\{[[:space:]]*|[^{]*,[[:space:]]*)?["'\'']?uses["'\'']?[[:space:]]*:[[:space:]]*//')"
  case "$rest" in
    \"*)
      rest="${rest#\"}"
      if [[ "$rest" == *\"* ]]; then
        printf '%s\n' "${rest%%\"*}"
      else
        printf '%s\n' "\"$rest"
      fi
      ;;
    \'*)
      rest="${rest#\'}"
      if [[ "$rest" == *\'* ]]; then
        printf '%s\n' "${rest%%\'*}"
      else
        printf '%s\n' "'$rest"
      fi
      ;;
    *)
      rest="${rest%%#*}"
      rest="${rest%%,*}"
      rest="${rest%%\}*}"
      rest="$(printf '%s\n' "$rest" | LC_ALL=C sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
      printf '%s\n' "$rest"
      ;;
  esac
}

hygiene_tmp="$(mktemp -d "${TMPDIR:-/tmp}/hygiene-workflows.XXXXXX")"
trap 'rm -rf -- "$hygiene_tmp"' EXIT
workflow_raw="$hygiene_tmp/raw"
workflow_sorted="$hygiene_tmp/sorted"
find_status=0
find .github/workflows -maxdepth 1 -type f \( -name '*.yml' -o -name '*.yaml' \) -print0 > "$workflow_raw" || find_status=$?
workflow_files=()
if [[ "$find_status" -ne 0 ]]; then
  echo "Failed to enumerate GitHub Actions workflows under .github/workflows (find exit $find_status)." >&2
  failures=1
else
  sort_status=0
  LC_ALL=C sort -z < "$workflow_raw" > "$workflow_sorted" || sort_status=$?
  if [[ "$sort_status" -ne 0 ]]; then
    echo "Failed to sort GitHub Actions workflow list (sort exit $sort_status)." >&2
    failures=1
  else
    while IFS= read -r -d '' workflow_file; do
      workflow_files+=("$workflow_file")
    done < "$workflow_sorted"
  fi
fi

if [[ "$find_status" -eq 0 && "${#workflow_files[@]}" -eq 0 ]]; then
  echo "No GitHub Actions workflow files found under .github/workflows." >&2
  failures=1
elif [[ "${#workflow_files[@]}" -gt 0 ]]; then
  pinned_uses_regex='^(\./[^[:space:]]+|docker://[^[:space:]@]+@sha256:[0-9a-f]{64}|[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*@[0-9a-f]{40})$'
  uses_line_regex='^[[:space:]]*(-[[:space:]]+)?(\{[[:space:]]*|[^{]*,[[:space:]]*)?["'\'']?uses["'\'']?[[:space:]]*:'
  mutable_actions=""
  for workflow_file in "${workflow_files[@]}"; do
    action_uses_output=""
    action_uses_status=0
    action_uses_output="$(
      LC_ALL=C grep -nE -- "$uses_line_regex" "$workflow_file"
    )" || action_uses_status=$?
    if [[ "$action_uses_status" -gt 1 ]]; then
      echo "Failed to scan GitHub Actions workflows for mutable action references (grep exit $action_uses_status)." >&2
      failures=1
      break
    elif [[ "$action_uses_status" -eq 0 ]]; then
      while IFS= read -r match_line; do
        line_no="${match_line%%:*}"
        content="${match_line#*:}"
        if [[ "$content" =~ ^[[:space:]]*# ]]; then
          continue
        fi
        uses_value="$(extract_uses_value "$content")"
        uses_check_status=0
        printf '%s\n' "$uses_value" | LC_ALL=C grep -Eq -- "$pinned_uses_regex" || uses_check_status=$?
        if [[ "$uses_check_status" -gt 1 ]]; then
          echo "Failed to filter GitHub Actions workflow references (grep exit $uses_check_status)." >&2
          failures=1
          break 2
        elif [[ "$uses_check_status" -ne 0 ]]; then
          mutable_actions+="${workflow_file}:${line_no}:${content}"$'\n'
        fi
      done <<< "$action_uses_output"
    fi
  done
  if [[ -n "$mutable_actions" ]]; then
    echo "GitHub Actions must use immutable full-length commit SHAs:" >&2
    printf '%s' "$mutable_actions" >&2
    failures=1
  fi
fi

# YAML can spell "secrets: inherit" many ways, so the word itself is banned
# outside comment lines instead of parsing the mapping.
inherited_secrets=""
inherited_status=0
inherited_secrets="$(
  LC_ALL=C grep -rniw --include='*.yml' --include='*.yaml' -- 'inherit' .github/workflows
)" || inherited_status=$?
if [[ "$inherited_status" -gt 1 ]]; then
  echo "Failed to scan GitHub Actions workflows for inherited secrets (grep exit $inherited_status)." >&2
  failures=1
elif [[ "$inherited_status" -eq 0 ]]; then
  filtered_inherited=""
  filtered_status=0
  filtered_inherited="$(
    printf '%s\n' "$inherited_secrets" | LC_ALL=C grep -vE -- '^[^:]+:[0-9]+:[[:space:]]*#'
  )" || filtered_status=$?
  if [[ "$filtered_status" -gt 1 ]]; then
    echo "Failed to filter GitHub Actions workflow secret references (grep exit $filtered_status)." >&2
    failures=1
  elif [[ -n "$filtered_inherited" ]]; then
    echo "Workflows must pass secrets by name; the word 'inherit' is not allowed:" >&2
    echo "$filtered_inherited" >&2
    failures=1
  fi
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
