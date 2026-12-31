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

mutable_actions="$(
  grep -nE '^[[:space:]]*-?[[:space:]]*uses:[[:space:]]+[^[:space:]]+@' \
    .github/workflows/*.yml | \
    grep -Ev '@[0-9a-f]{40}([[:space:]]|#|$)' || true
)"
if [[ -n "$mutable_actions" ]]; then
  echo "GitHub Actions must use immutable full-length commit SHAs:" >&2
  echo "$mutable_actions" >&2
  failures=1
fi

inherited_secrets=""
if ! inherited_secrets="$(
  shopt -s nullglob
  workflows=(.github/workflows/*.yml .github/workflows/*.yaml)
  (( ${#workflows[@]} )) || exit 0
  awk '
    function trim(s) {
      sub(/^[ \t]+/, "", s)
      sub(/[ \t]+$/, "", s)
      return s
    }

    function leading_spaces(s,    i, n, c) {
      n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c != " " && c != "\t") return i - 1
      }
      return n
    }

    function is_quote_start_prev(prev) {
      return (prev == "" || prev == " " || prev == "\t" || prev == ":" || prev == "," || prev == "{" || prev == "[")
    }

    # Strip unquoted YAML comments (# at start of line or after space/tab).
    function strip_comment(s,    i, n, c, prev, q) {
      n = length(s)
      q = ""
      prev = ""
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\047") {
          if (c == "\047") {
            if (substr(s, i + 1, 1) == "\047") i++
            else q = ""
          }
        } else if (q == "\"") {
          if (c == "\\") i++
          else if (c == "\"") q = ""
        } else {
          if ((c == "\047" || c == "\"") && is_quote_start_prev(prev)) q = c
          else if (c == "#" && (i == 1 || prev == " " || prev == "\t")) {
            return substr(s, 1, i - 1)
          }
        }
        prev = c
      }
      return s
    }

    # Parse a single- or double-quoted scalar starting at pos.
    function read_quoted(s, pos, q,    i, n, c, nextc) {
      n = length(s)
      tok_val = ""
      tok_escaped = 0
      tok_closed = 0
      tok_end = n
      for (i = pos + 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\047") {
          if (c == "\047") {
            if (substr(s, i + 1, 1) == "\047") {
              tok_val = tok_val "\047"
              i++
            } else {
              tok_closed = 1
              tok_end = i
              return
            }
          } else {
            tok_val = tok_val c
          }
        } else {
          if (c == "\\") {
            tok_escaped = 1
            if (i < n) {
              nextc = substr(s, i + 1, 1)
              tok_val = tok_val "\\" nextc
              i++
            }
          } else if (c == "\"") {
            tok_closed = 1
            tok_end = i
            return
          } else {
            tok_val = tok_val c
          }
        }
      }
    }

    function hex_to_int(h,    i, n, d, v) {
      h = tolower(h)
      n = length(h)
      v = 0
      for (i = 1; i <= n; i++) {
        d = index("0123456789abcdef", substr(h, i, 1))
        if (d == 0) return -1
        v = v * 16 + (d - 1)
      }
      return v
    }

    # Decode YAML 1.2 double-quoted escapes into decoded_key; returns 0 on invalid/truncated escape.
    function decode_dq_key(s,    i, n, c, nextc, code) {
      decoded_key = ""
      n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c != "\\") {
          decoded_key = decoded_key c
          continue
        }
        if (i == n) return 0
        nextc = substr(s, i + 1, 1)
        i++
        if (nextc == "\\") decoded_key = decoded_key "\\"
        else if (nextc == "\"") decoded_key = decoded_key "\""
        else if (nextc == "/") decoded_key = decoded_key "/"
        else if (nextc == "0") decoded_key = decoded_key sprintf("%c", 1)
        else if (nextc == "a") decoded_key = decoded_key "\a"
        else if (nextc == "b") decoded_key = decoded_key "\b"
        else if (nextc == "t") decoded_key = decoded_key "\t"
        else if (nextc == "n") decoded_key = decoded_key "\n"
        else if (nextc == "v") decoded_key = decoded_key "\v"
        else if (nextc == "f") decoded_key = decoded_key "\f"
        else if (nextc == "r") decoded_key = decoded_key "\r"
        else if (nextc == "e") decoded_key = decoded_key sprintf("%c", 27)
        else if (nextc == " ") decoded_key = decoded_key " "
        else if (nextc == "x") {
          if (i + 2 > n) return 0
          code = hex_to_int(substr(s, i + 1, 2))
          if (code < 0) return 0
          decoded_key = decoded_key ((code > 0 && code < 128) ? sprintf("%c", code) : "?")
          i += 2
        } else if (nextc == "u") {
          if (i + 4 > n) return 0
          code = hex_to_int(substr(s, i + 1, 4))
          if (code < 0) return 0
          decoded_key = decoded_key ((code > 0 && code < 128) ? sprintf("%c", code) : "?")
          i += 4
        } else if (nextc == "U") {
          if (i + 8 > n) return 0
          code = hex_to_int(substr(s, i + 1, 8))
          if (code < 0) return 0
          decoded_key = decoded_key ((code > 0 && code < 128) ? sprintf("%c", code) : "?")
          i += 8
        } else {
          return 0
        }
      }
      return 1
    }

    # Classify a raw mapping key; sets key_is_secrets and key_suspect.
    function check_key_raw(raw,    s, explicit_q, had_prop, ch, rest) {
      key_is_secrets = 0
      key_suspect = 0
      explicit_q = 0
      had_prop = 0
      s = trim(raw)
      if (s ~ /^\?([ \t]|$)/) {
        explicit_q = 1
        s = trim(substr(s, 2))
      }
      while (1) {
        if (s ~ /^!<[^>]*>[ \t]+/) {
          had_prop = 1
          sub(/^!<[^>]*>[ \t]+/, "", s)
        } else if (s ~ /^![^ \t]*[ \t]+/) {
          had_prop = 1
          sub(/^![^ \t]*[ \t]+/, "", s)
        } else if (s ~ /^&[^] \t,{}[]+[ \t]+/) {
          had_prop = 1
          sub(/^&[^] \t,{}[]+[ \t]+/, "", s)
        } else {
          break
        }
      }
      s = trim(s)
      if (s == "") return
      ch = substr(s, 1, 1)
      if (ch == "\"") {
        read_quoted(s, 1, "\"")
        rest = trim(substr(s, tok_end + 1))
        if (tok_closed && rest == "") {
          if (tok_escaped) {
            if (!decode_dq_key(tok_val)) {
              key_suspect = 1
              return
            }
            if (tolower(decoded_key) == "secrets") {
              key_is_secrets = 1
              key_suspect = 1
              return
            }
          } else if (tolower(tok_val) == "secrets") {
            key_is_secrets = 1
          }
        } else if (tok_escaped) {
          key_suspect = 1
          return
        }
      } else if (ch == "\047") {
        read_quoted(s, 1, "\047")
        rest = trim(substr(s, tok_end + 1))
        if (tok_closed && rest == "" && tolower(tok_val) == "secrets") {
          key_is_secrets = 1
        }
      } else {
        if (tolower(s) == "secrets") {
          key_is_secrets = 1
        }
      }
      if (key_is_secrets && (had_prop || explicit_q)) {
        key_suspect = 1
      }
    }

    # Classify a secrets: value; returns "bad", "pending", "block", or "ok".
    function check_value_raw(raw,    v, ch, after) {
      v = trim(raw)
      if (v == "") return "pending"
      if (v ~ /^[>|][0-9+-]*$/) return "block"
      ch = substr(v, 1, 1)
      if (ch == "*" || ch == "&" || ch == "!") return "bad"
      if (ch == "{" || ch == "[") return "ok"
      if (ch == "\"") {
        read_quoted(v, 1, "\"")
        if (!tok_closed) return "ok"
        after = trim(substr(v, tok_end + 1))
        if (after ~ /^:([ \t]|$)/) return "ok"
        if (tok_escaped) return "bad"
        if (after == "" && tolower(tok_val) == "inherit") return "bad"
        return "ok"
      }
      if (ch == "\047") {
        read_quoted(v, 1, "\047")
        if (!tok_closed) return "ok"
        after = trim(substr(v, tok_end + 1))
        if (after ~ /^:([ \t]|$)/) return "ok"
        if (after == "" && tolower(tok_val) == "inherit") return "bad"
        return "ok"
      }
      if (v ~ /:([ \t]|$)/) return "ok"
      if (tolower(v) == "inherit") return "bad"
      return "ok"
    }

    function report_line() {
      if (reported_line != FNR) {
        printf "%s:%d:%s\n", FILENAME, FNR, $0
        reported_line = FNR
      }
    }

    function flush_pending_block() {
      if (pending_block && tolower(pending_block_text) == "inherit") {
        printf "%s\n", pending_block_ref
      }
      pending_block = 0
      pending_block_text = ""
      pending_block_ref = ""
    }

    # Find the next unquoted mapping colon or flow delimiter starting at pos.
    function read_flow_value_end(s, pos,    i, n, c, d, prev) {
      n = length(s)
      d = 0
      prev = ""
      for (i = pos; i <= n; i++) {
        c = substr(s, i, 1)
        if ((c == "\047" || c == "\"") && is_quote_start_prev(prev)) {
          read_quoted(s, i, c)
          i = tok_end
          if (!tok_closed) return n + 1
          prev = c
          continue
        }
        if (c == "{" || c == "[") {
          d++
        } else if (c == "}" || c == "]") {
          if (d == 0) return i
          d--
        } else if (c == "," && d == 0) {
          return i
        }
        prev = c
      }
      return n + 1
    }

    function scan_flow(s, pos,    n, c, sep, key_end, raw_key, val_end, raw_val, st, nextc) {
      n = length(s)
      while (pos <= n && flow_depth > 0) {
        while (pos <= n && (substr(s, pos, 1) == " " || substr(s, pos, 1) == "\t")) pos++
        if (pos > n) return

        # Pending value from a secrets: key at the end of a previous flow line.
        if (pending && pending_flow) {
          pending = 0
          pending_flow = 0
          flow_expect_val = 0
          c = substr(s, pos, 1)
          if (c == "{" || c == "[") {
            # Nested mapping/sequence handled below.
          } else {
            val_end = read_flow_value_end(s, pos)
            raw_val = substr(s, pos, val_end - pos)
            st = check_value_raw(raw_val)
            if (st == "bad") report_line()
            pos = val_end
            continue
          }
        }

        c = substr(s, pos, 1)
        if (c == "}" || c == "]") {
          if (secrets_map_depth > 0 && flow_depth == secrets_map_depth) {
            secrets_map_depth = 0
          }
          flow_depth--
          flow_expect_val = 0
          pos++
          if (flow_depth > 0) expect_entry[flow_depth] = 0
          continue
        }
        if (c == ",") {
          expect_entry[flow_depth] = 1
          flow_expect_val = 0
          pos++
          continue
        }
        if (c == "{" || c == "[") {
          flow_depth++
          flow_kind[flow_depth] = c
          expect_entry[flow_depth] = (c == "{") ? 1 : 0
          flow_expect_val = 0
          pos++
          continue
        }

        if (flow_expect_val) {
          val_end = read_flow_value_end(s, pos)
          raw_val = substr(s, pos, val_end - pos)
          if (trim(substr(raw_val, 1, 1)) == "{" || trim(substr(raw_val, 1, 1)) == "[") {
            flow_expect_val = 0
            continue
          }
          flow_expect_val = 0
          pos = val_end
          continue
        }

        if (flow_kind[flow_depth] == "{" && expect_entry[flow_depth]) {
          sep = 0
          key_end = pos
          key_prev = ""
          key_was_quoted = 0
          last_quote_end = 0
          while (key_end <= n) {
            c = substr(s, key_end, 1)
            if ((c == "\047" || c == "\"") && is_quote_start_prev(key_prev)) {
              read_quoted(s, key_end, c)
              key_end = tok_end + 1
              if (!tok_closed) break
              key_was_quoted = 1
              last_quote_end = tok_end
              key_prev = c
              continue
            }
            if (c == ":") {
              nextc = (key_end < n) ? substr(s, key_end + 1, 1) : ""
              if (nextc == "" || nextc == " " || nextc == "\t" || nextc == "," || nextc == "}" || nextc == "]" ||
                  (key_was_quoted && trim(substr(s, last_quote_end + 1, key_end - last_quote_end - 1)) == "")) {
                sep = key_end
                break
              }
            }
            if (c == "," || c == "}" || c == "]") break
            key_prev = c
            key_end++
          }
          if (sep > 0) {
            raw_key = substr(s, pos, sep - pos)
            if (secrets_map_depth == 0) {
              check_key_raw(raw_key)
              if (key_suspect) report_line()
            } else {
              key_is_secrets = 0
              key_suspect = 0
            }
            expect_entry[flow_depth] = 0
            pos = sep + 1
            while (pos <= n && (substr(s, pos, 1) == " " || substr(s, pos, 1) == "\t")) pos++
            if (pos > n) {
              if (key_is_secrets) {
                pending = 1
                pending_flow = 1
              }
              flow_expect_val = 1
              return
            }
            c = substr(s, pos, 1)
            if (c == "{" || c == "[") {
              if (key_is_secrets && c == "{" && secrets_map_depth == 0) {
                secrets_map_depth = flow_depth + 1
              }
              continue
            }
            val_end = read_flow_value_end(s, pos)
            raw_val = substr(s, pos, val_end - pos)
            if (key_is_secrets) {
              st = check_value_raw(raw_val)
              if (st == "bad") report_line()
            }
            pos = val_end
            continue
          } else {
            # Explicit key (? secrets) without a colon on this line.
            raw_key = substr(s, pos, key_end - pos)
            if (secrets_map_depth == 0) {
              check_key_raw(raw_key)
              if (key_suspect) report_line()
            }
            expect_entry[flow_depth] = 0
            pos = key_end
            continue
          }
        }

        # Inside a flow sequence or after a value: advance to next delimiter.
        val_end = read_flow_value_end(s, pos)
        if (val_end == pos) pos++
        else pos = val_end
      }
    }

    FNR == 1 {
      flush_pending_block()
      pending = 0
      pending_flow = 0
      pending_indent = -1
      block_scalar_indent = -1
      flow_depth = 0
      flow_expect_val = 0
      secrets_map_depth = 0
      reported_line = 0
    }

    {
      raw_line = $0
      sub(/\r$/, "", raw_line)

      # Track literal/folded block scalars cleanly.
      if (pending_block) {
        if (raw_line ~ /^[ \t]*$/) next
        raw_indent = leading_spaces(raw_line)
        if (raw_indent > pending_indent) {
          t = trim(raw_line)
          if (pending_block_text == "") pending_block_text = t
          else pending_block_text = pending_block_text pending_block_sep t
          next
        }
        flush_pending_block()
      }

      if (block_scalar_indent >= 0) {
        if (raw_line ~ /^[ \t]*$/) next
        raw_indent = leading_spaces(raw_line)
        if (raw_indent > block_scalar_indent) next
        block_scalar_indent = -1
      }

      line = strip_comment(raw_line)
      if (line ~ /^[ \t]*$/) next

      raw_indent = leading_spaces(line)

      if (flow_depth > 0) {
        scan_flow(line, raw_indent + 1)
        next
      }

      if (pending && !pending_flow) {
        if (raw_indent > pending_indent) {
          st = check_value_raw(substr(line, raw_indent + 1))
          if (st == "bad") report_line()
          pending = 0
          pending_indent = -1
          next
        }
        pending = 0
        pending_indent = -1
      }

      # Strip leading YAML sequence item indicators (- ) to find mapping key column.
      pos = raw_indent + 1
      n = length(line)
      while (pos <= n && substr(line, pos, 1) == "-") {
        nextc = (pos < n) ? substr(line, pos + 1, 1) : ""
        if (nextc == " " || nextc == "\t" || nextc == "") {
          pos++
          while (pos <= n && (substr(line, pos, 1) == " " || substr(line, pos, 1) == "\t")) pos++
        } else {
          break
        }
      }
      if (pos > n) next
      key_indent = pos - 1

      c = substr(line, pos, 1)
      if (c == "{" || c == "[") {
        flow_depth = 1
        flow_kind[1] = c
        expect_entry[1] = (c == "{") ? 1 : 0
        flow_expect_val = 0
        scan_flow(line, pos + 1)
        next
      }

      # Explicit mapping key indicator (? key).
      if (c == "?" && (pos == n || substr(line, pos + 1, 1) == " " || substr(line, pos + 1, 1) == "\t")) {
        sep = 0
        k = pos + 1
        while (k <= n) {
          ch = substr(line, k, 1)
          if (ch == "\047" || ch == "\"") {
            read_quoted(line, k, ch)
            k = tok_end + 1
            if (!tok_closed) break
            continue
          }
          if (ch == ":" && (k == n || substr(line, k + 1, 1) == " " || substr(line, k + 1, 1) == "\t")) {
            sep = k
            break
          }
          k++
        }
        raw_key = (sep > 0) ? substr(line, pos, sep - pos) : substr(line, pos)
        check_key_raw(raw_key)
        if (key_suspect) report_line()
        next
      }

      # Find key-value separator colon (must be followed by whitespace or end of line).
      sep = 0
      k = pos
      while (k <= n) {
        ch = substr(line, k, 1)
        if (ch == "\047" || ch == "\"") {
          read_quoted(line, k, ch)
          k = tok_end + 1
          if (!tok_closed) break
          continue
        }
        if (ch == ":" && (k == n || substr(line, k + 1, 1) == " " || substr(line, k + 1, 1) == "\t")) {
          sep = k
          break
        }
        k++
      }
      if (sep == 0) next

      raw_key = substr(line, pos, sep - pos)
      raw_val = trim(substr(line, sep + 1))
      check_key_raw(raw_key)
      if (key_suspect) report_line()

      if (key_is_secrets) {
        st = check_value_raw(raw_val)
        if (st == "bad") {
          report_line()
        } else if (st == "pending") {
          pending = 1
          pending_flow = 0
          pending_indent = key_indent
        } else if (st == "block") {
          pending_block = 1
          pending_block_sep = (substr(raw_val, 1, 1) == "|") ? "\n" : " "
          pending_indent = raw_indent
          pending_block_text = ""
          pending_block_ref = FILENAME ":" FNR ":" $0
        } else if (substr(raw_val, 1, 1) == "{" || substr(raw_val, 1, 1) == "[") {
          first_flow = substr(raw_val, 1, 1)
          if (first_flow == "{") secrets_map_depth = 1
          flow_depth = 1
          flow_kind[1] = first_flow
          expect_entry[1] = (first_flow == "{") ? 1 : 0
          flow_expect_val = 0
          scan_flow(raw_val, 2)
        }
      } else if (raw_val ~ /^[>|][0-9+-]*$/) {
        block_scalar_indent = raw_indent
      } else if (substr(raw_val, 1, 1) == "{" || substr(raw_val, 1, 1) == "[") {
        first_flow = substr(raw_val, 1, 1)
        flow_depth = 1
        flow_kind[1] = first_flow
        expect_entry[1] = (first_flow == "{") ? 1 : 0
        flow_expect_val = 0
        scan_flow(raw_val, 2)
      }
    }

    END {
      flush_pending_block()
    }
  ' "${workflows[@]}"
)"; then
  echo "Could not scan GitHub Actions workflows for inherited secrets." >&2
  failures=1
fi
if [[ -n "$inherited_secrets" ]]; then
  echo "GitHub Actions workflows must not inherit all repository secrets (use explicit secrets):" >&2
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
