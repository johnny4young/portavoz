import itertools
import json
import os
import re
import subprocess
import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class CIWorkflowTests(unittest.TestCase):
    def test_release_authority_job_names_remain_stable(self):
        contract = json.loads(
            (ROOT / "docs/evidence/source-integration-qualification.json").read_text(
                encoding="utf-8"
            )
        )
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")

        expected = [
            "lint",
            "repository-hygiene",
        ]
        self.assertEqual(contract["hostedCI"]["requiredJobs"], expected)
        for job in [*expected, "build-and-test", "ios-portability"]:
            self.assertEqual(workflow.count(f"  {job}:\n"), 1, job)

    def test_mlx_still_compiles_in_the_nightly_and_every_shipping_build(self):
        self.assertIn('.default(enabledTraits: ["EmbeddedMLX"])', (ROOT / "Package.swift").read_text(encoding="utf-8"))
        for path in ("scripts/make-app.sh", "scripts/run-ui-tests.sh", "project.yml", "Makefile"):
            self.assertNotIn("--disable-default-traits", (ROOT / path).read_text(encoding="utf-8"), path)
        nightly = (ROOT / ".github/workflows/ui-nightly.yml").read_text(encoding="utf-8")
        products = nightly.split("  build-ui-products:\n", 1)[1].split("\n  interruption-controls:", 1)[0]
        self.assertIn("run: make test-ui-host-products-mlx\n", products)
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        self.assertIn("test-ui-host-products-mlx:\n\tscripts/build-ui-host-products.sh --with-mlx\n", makefile)
        builder = (ROOT / "scripts/build-ui-host-products.sh").read_text(encoding="utf-8")
        self.assertIn('flags=("${flags[@]:1}")', builder)
        self.assertIn('mlx_bundle="$(scripts/build-mlx-metallib.sh)"', builder)

    def test_a_build_without_default_traits_never_rewrites_the_lock_file(self):
        # SwiftPM otherwise drops the pins of every package the traits leave out.
        for path in (".github/workflows/ci.yml", ".github/workflows/ui-nightly.yml",
                     "scripts/build-ui-host-products.sh", "scripts/check-ios-portability.sh",
                     "scripts/check-pr-local.sh"):
            text = (ROOT / path).read_text(encoding="utf-8")
            self.assertIn("--disable-default-traits", text, path)
            self.assertEqual(
                text.count("--disable-default-traits"), text.count("--only-use-versions-from-resolved-file"), path)

    def test_main_ci_can_be_dispatched_when_a_push_run_is_missing(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        triggers = workflow.split("\npermissions:", 1)[0]

        self.assertIn("  push:\n    branches: [main]\n", triggers)
        self.assertIn("  pull_request:\n", triggers)
        self.assertIn("  workflow_dispatch:\n", triggers)
        # A dispatched run follows the push seed policy.
        self.assertIn("if: github.event_name != 'pull_request' && github.ref == 'refs/heads/main'", workflow)

    def test_only_a_pull_request_replaces_its_older_run(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")

        self.assertIn(
            "concurrency:\n"
            "  group: ci-${{ github.event.pull_request.number || github.sha }}\n"
            "  cancel-in-progress: ${{ github.event_name == 'pull_request' }}\n",
            workflow,
        )

    def test_nightly_products_travel_compressed_once(self):
        workflow = (ROOT / ".github/workflows/ui-nightly.yml").read_text(encoding="utf-8")

        self.assertIn('zstd -T0 -3 --rm "$RUNNER_TEMP/ui-products.tar"', workflow)
        self.assertIn(
            "path: ${{ runner.temp }}/ui-products.tar.zst\n"
            "          compression-level: 0\n",
            workflow,
        )
        self.assertIn('zstd -d --rm "$RUNNER_TEMP/ui-archive/ui-products.tar.zst"', workflow)
        self.assertNotIn("ui-products.tar.gz", workflow)

    def test_current_sdk_uses_one_fixed_toolchain_test_build(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")

        self.assertIn("&& 'tart-macos-26' || 'macos-26'", workflow)
        self.assertIn("github.event.pull_request.head.repo.full_name == github.repository", workflow)
        self.assertIn(
            "DEVELOPER_DIR: /Applications/Xcode_26.6.app/Contents/Developer",
            workflow,
        )
        self.assertEqual(
            workflow.count(
                "scripts/run-swift-tests.sh --disable-default-traits --only-use-versions-from-resolved-file -Xswiftc -warnings-as-errors"
            ),
            1,
        )
        self.assertNotIn("run: swift build", workflow)
        self.assertNotIn("Select newest Xcode", workflow)
        self.assertNotIn("sort -V", workflow)

    def test_no_sequoia_lane_remains(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        self.assertNotIn("sequoia-compatibility", workflow)
        self.assertNotIn("runs-on: macos-15", workflow)
        self.assertNotIn("install-ci-swift-toolchain.sh", workflow)
        self.assertFalse((ROOT / "scripts/install-ci-swift-toolchain.sh").exists())

    def test_ios_portability_is_isolated_without_fake_runtime_evidence(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        runner = (ROOT / "scripts/check-ios-portability.sh").read_text(
            encoding="utf-8"
        )

        self.assertEqual(workflow.count("  ios-portability:\n"), 1)
        self.assertIn("run: scripts/check-ios-portability.sh", workflow)
        self.assertIn("arm64-apple-ios26.0-simulator", runner)
        self.assertIn(
            "targets=(PortavozCore StorageKit ApplicationKit IntegrationsKit)",
            runner,
        )
        self.assertNotIn("xcodebuild test", runner)
        self.assertNotIn("CloudKit", runner)

    def test_lint_uses_checksum_pinned_official_archive_on_linux(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        runner = (ROOT / "scripts/run-ci-swiftlint.sh").read_text(encoding="utf-8")

        self.assertIn("run: scripts/run-ci-swiftlint.sh", workflow)
        self.assertNotIn("brew install swiftlint", workflow)
        self.assertIn('version="0.65.0"', runner)
        self.assertIn(
            "79306a34e5c7cc55a220cd108cbb861dcad5f10138dcdf261e2624ae8b0a486b",
            runner,
        )
        self.assertNotIn(":latest", runner)

    def test_ui_generator_is_checksum_pinned_and_no_test_retry_exists(self):
        installer = (ROOT / "scripts/install-ci-xcodegen.sh").read_text(
            encoding="utf-8"
        )
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(
            encoding="utf-8"
        )

        self.assertIn('version="2.46.0"', installer)
        self.assertIn(
            "4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806",
            installer,
        )
        self.assertNotIn("brew install xcodegen", workflow)
        self.assertNotIn("-retry-tests-on-failure", workflow)
        self.assertNotIn("test-iterations", workflow)

    def test_complete_ui_job_has_bounded_orchestration_headroom(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(
            encoding="utf-8"
        )
        scoped_job = workflow.split("  ui-tests:\n", 1)[1].split(
            "\n  gate:\n", 1
        )[0]

        self.assertEqual(
            scoped_job.count(
                "    timeout-minutes: ${{ inputs.full_ui && 90 || vars.USE_LOCAL_MACOS_RUNNER == 'true' && 30 || 14 }}\n"
            ),
            1,
        )

    def test_the_fit_knows_the_ui_job_timeout(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(
            encoding="utf-8"
        )
        scoped_job = workflow.split("  ui-tests:\n", 1)[1].split(
            "\n  gate:\n", 1
        )[0]
        catalog = (ROOT / "scripts/ui_test_catalog.mjs").read_text(encoding="utf-8")
        ceiling_minutes = int(
            re.search(r"export const UI_JOB_CEILING_MINUTES = (\d+);", catalog).group(1)
        )

        ceiling = (
            f"${{{{ inputs.full_ui && 90 || vars.USE_LOCAL_MACOS_RUNNER == 'true' && 30 || {ceiling_minutes} }}}}"
        )
        self.assertIn(f"    timeout-minutes: {ceiling}\n", scoped_job)
        self.assertIn(f"          CEILING: {ceiling}\n", scoped_job)
        self.assertIn('--ceiling-minutes "$CEILING"', scoped_job)

    def test_remote_swift_build_cache_runs_only_on_github_hosted_runners(self):
        ci = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        nightly = (ROOT / ".github/workflows/ui-nightly.yml").read_text(encoding="utf-8")
        clean = nightly.split("  clean-build-and-test:\n", 1)[1].split("\n  # After the jobs above", 1)[0]

        self.assertEqual(
            ci.count(
                "      - name: Restore compatible Swift build state\n"
                "        id: swift_cache\n"
                "        if: runner.environment == 'github-hosted'\n"
            ),
            3,
        )
        self.assertEqual(
            ci.count("if: steps.swift_cache_size.outputs.save == 'true' && runner.environment == 'github-hosted'\n"),
            2,
        )
        self.assertEqual(
            ci.count("if: steps.swift_cache_size.outputs.save == 'true' && runner.environment != 'github-hosted'\n"),
            2,
        )
        self.assertEqual(
            ci.count("      - name: Restore local Swift build state\n        id: local_swift_cache\n        if: runner.environment != 'github-hosted'\n"),
            3,
        )
        self.assertEqual(
            nightly.count("if: steps.swift_cache_size.outputs.save == 'true' && runner.environment == 'github-hosted'\n"),
            1,
        )
        self.assertEqual(
            nightly.count("if: steps.swift_cache_size.outputs.save == 'true' && runner.environment != 'github-hosted'\n"),
            2,
        )
        # Nightly clean-build-and-test remains an authoritative clean build (no .build restore).
        self.assertNotIn("--namespace swift-build", clean.split("Clean build and complete test suite", 1)[0])

    def test_build_lane_cuts_only_the_pull_request_ceiling(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(
            encoding="utf-8"
        )
        build_job = workflow.split("  build-and-test:\n", 1)[1].split(
            "\n  ios-portability:\n", 1
        )[0]

        self.assertEqual(
            build_job.count(
                "    timeout-minutes: ${{ github.event_name != 'pull_request' && 30 || vars.USE_LOCAL_MACOS_RUNNER == 'true' && 30 || 17 }}\n"
            ),
            1,
        )

    def test_one_job_builds_the_host_and_runs_it_without_a_second_compiler(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(
            encoding="utf-8"
        )
        runner = (ROOT / "scripts/run-ui-tests.sh").read_text(encoding="utf-8")
        builder = (ROOT / "scripts/build-ui-host-products.sh").read_text(encoding="utf-8")
        scoped_job = workflow.split("  ui-tests:\n", 1)[1].split(
            "\n  gate:\n", 1
        )[0]
        gate_job = workflow.split("  gate:\n", 1)[1]

        self.assertNotIn("build-ui-products", workflow)
        self.assertNotIn("run: make test-ui-build", workflow)
        self.assertNotIn("upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2\n        with:\n          name: ui-products", workflow)
        self.assertLess(scoped_job.index("Restore compatible Swift build state"),
                        scoped_job.index("run: make test-ui-host-products"))
        self.assertLess(scoped_job.index("run: make test-ui-host-products"), scoped_job.index("id: fit"))
        self.assertLess(scoped_job.index("id: fit"), scoped_job.index("run: make test-ui-run"))
        self.assertNotIn("actions/cache/save", scoped_job)
        self.assertIn("--spec project-ui-runner.yml", builder)
        self.assertIn("-testProductsPath", runner)
        self.assertIn('UI_TEST_PRODUCTS_PATH=$RUNNER_TEMP', scoped_job)
        # GitHub rejects the whole workflow for this context at job level.
        for job in (scoped_job, gate_job):
            self.assertNotIn("runner.temp", job.split("    steps:\n", 1)[0])
        self.assertNotIn("matrix", workflow)
        self.assertEqual(scoped_job.count("run: make test-ui-run"), 1)
        # One Linux classifier reads the lane's receipts and outcome.
        self.assertEqual(workflow.count("scripts/ui_test_ci_gate.mjs"), 1)
        self.assertIn("scripts/ui_test_ci_gate.mjs", gate_job)
        # Hosted evidence is English only; Spanish is never wired as a lane.
        self.assertIn('--english-outcome "$outcome"', gate_job)
        self.assertNotIn("spanish", workflow.lower())
        self.assertNotIn("outcome es", workflow)

    def test_repository_contracts_have_one_linux_owner_before_macos(self):
        ci = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        ui = ci.split("\n  scope:\n", 1)[1]

        self.assertEqual(ci.count("run: scripts/check-repository-hygiene.sh"), 1)
        self.assertEqual(ci.count("needs: [repository-hygiene, scope]\n"), 1)
        self.assertEqual(ci.count("    needs: scope\n"), 1)
        # scope is skipped on a main push; same-repo PRs skip macOS build-and-test
        # while external forks and manual dispatches keep it.
        self.assertIn(
            "if: ${{ !cancelled() && github.event_name != 'push' && needs.scope.result != 'failure' && (github.event_name != 'pull_request' || (github.event.pull_request.head.repo.full_name != github.repository && needs.scope.outputs.swift_required != 'false')) }}\n",
            ci,
        )
        self.assertNotIn("python3 -m unittest Tests.Tooling", ui)
        self.assertEqual(
            ui.count("scripts/ui_test_scope.mjs --validate-catalog"),
            1,
        )

    def test_ios_portability_runs_on_manual_dispatch_only(self):
        ci = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        lane = ci.split("  ios-portability:\n", 1)[1].split("\n  interruption:\n", 1)[0]
        select = ci.split("- name: Select the iOS lane\n", 1)[1].split("# Every attempt selects", 1)[0]

        self.assertIn("!cancelled() && github.event_name == 'workflow_dispatch' &&", lane)
        self.assertIn("needs.repository-hygiene.result == 'success'", lane)
        self.assertIn('"$BASE_SHA...$HEAD_SHA" -- Package.swift Package.resolved', select)
        self.assertNotIn("ios-scope", ci)
        self.assertFalse((ROOT / "scripts/ios_portability_scope.py").exists())

    def test_large_ui_evidence_is_kept_only_when_a_lane_did_not_pass(self):
        ui = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        nightly = (ROOT / ".github/workflows/ui-nightly.yml").read_text(encoding="utf-8")

        self.assertIn("if: always() && steps.lane.outputs.complete != 'true'\n",
                      ui.split("- name: Preserve UI evidence\n", 1)[1][:80])
        self.assertIn("id: lane\n", ui.split("- name: Record the lane receipt\n", 1)[1][:60])
        self.assertIn('--github-output "$GITHUB_OUTPUT"', ui)
        self.assertIn("steps.ui.outcome != 'success' || steps.classify.outputs.verified != 'true'", nightly)

    def test_small_receipts_and_pr_screenshots_are_kept_on_every_run(self):
        ui = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        for step in ("- name: Record the lane receipt\n", "- name: Record PR screenshots\n",
                     "- name: Publish PR screenshots\n", "- name: Publish compact classifier receipts\n"):
            self.assertIn("        if: always()\n", ui.split(step, 1)[1][:60], step)
        self.assertIn("dist/ui-test-results/en-lane.json", ui)
        self.assertIn("name: pr-screenshots-${{ github.run_id }}", ui)
        self.assertIn("path: dist/pr-screenshots\n          if-no-files-found: ignore", ui)

    def test_a_person_can_ask_for_the_complete_catalog_or_the_selection(self):
        ui = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        triggers = ui.split("\npermissions:", 1)[0]
        select = ui.split("- name: Select UI evidence\n", 1)[1].split("- name: Explain the selection", 1)[0]

        self.assertIn("    inputs:\n      full_ui:\n", triggers)
        self.assertIn("        type: boolean\n        default: false\n", triggers)
        self.assertIn('FULL_UI: ${{ inputs.full_ui }}', select)
        self.assertIn('"$EVENT_NAME" == "workflow_dispatch" && "$FULL_UI" == "true"', select)
        self.assertIn("scripts/ui_test_scope.mjs --all --format github", select)
        self.assertIn("--pull-request-base origin/main --head HEAD", select)

    def test_a_pull_request_shows_an_unknown_scope_and_what_it_defers(self):
        ui = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        explain = ui.split("- name: Explain the selection\n", 1)[1].split("\n  build-and-test:", 1)[0]

        self.assertIn('if [[ "$SCOPE_UNKNOWN" == "true" ]]; then', explain)
        self.assertIn("::warning title=UI scope unknown::Canaries and what fits of the harness self-test are selected.", explain)
        self.assertIn("-f full_ui=true", explain)
        fit = ui.split("- name: Fit the selection to what remains of the job\n", 1)[1].split("- name: Run ", 1)[0]
        self.assertIn('echo "Deferred to nightly: $deferred" | tee -a "$GITHUB_STEP_SUMMARY"', fit)

    def test_reruns_are_allowed_and_no_earlier_run_narrows_a_selection(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        contract = json.loads((ROOT / "docs/evidence/source-integration-qualification.json").read_text(encoding="utf-8"))

        self.assertNotIn("github.run_attempt == 1", workflow)
        self.assertNotIn("RUN_ATTEMPT", workflow)
        self.assertNotIn("verification-anchor", workflow)
        self.assertNotIn("github.event.before", workflow)
        self.assertNotIn("PREVIOUS_HEAD_SHA", workflow)
        # A release still takes only a first attempt of the main push.
        self.assertIs(contract["hostedCI"]["rejectReruns"], True)

    def test_one_workflow_owns_pull_requests_and_always_triggers(self):
        workflows = ROOT / ".github/workflows"
        workflow = (workflows / "ci.yml").read_text(encoding="utf-8")
        triggers = workflow.split("\npermissions:", 1)[0]

        self.assertFalse((workflows / "ui-tests.yml").exists())
        self.assertNotIn("paths", triggers)
        self.assertIn("  pull_request:\n", triggers)
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", workflow)

    def test_pull_request_jobs_stay_off_the_push_the_release_contract_reads(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")

        for job in ("scope", "gate"):
            body = workflow.split(f"\n  {job}:\n", 1)[1]
            self.assertIn("github.event_name != 'push'", body.split("    steps:\n", 1)[0], job)

    def test_only_a_pull_request_reports_the_required_check_name(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        gate = workflow.split("\n  gate:\n", 1)[1].split("    steps:\n", 1)[0]

        # GitHub counts a skipped required check as passing, so skipping is not enough here.
        self.assertIn("name: ${{ github.event_name == 'pull_request' && 'gate' || 'gate-manual' }}", gate)
        self.assertNotIn("ui-test-gate", workflow)

    def test_a_rerun_of_failed_jobs_runs_again_a_lane_without_complete_evidence(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        lane = workflow.split("\n  ui-tests:\n", 1)[1].split("\n  gate:\n", 1)[0]
        steps = re.findall(r"^      - name: (.*)$", lane, re.MULTILINE)
        last = lane.split("- name: Fail the lane when its evidence is not complete\n", 1)[1]
        command = last.split("run: ", 1)[1].strip()

        self.assertEqual(steps[-1], "Fail the lane when its evidence is not complete")
        self.assertIn("if: always()\n", last)
        self.assertIn("COMPLETE: ${{ steps.lane.outputs.complete }}", last)
        for complete, status in (("true", 0), ("false", 1), ("", 1)):
            with self.subTest(complete=complete):
                run = subprocess.run(["bash", "-c", command], env={**os.environ, "COMPLETE": complete},
                                     capture_output=True, timeout=5)
                self.assertEqual(run.returncode, status)

    def test_no_required_job_can_be_green_by_continuing_on_error(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")

        self.assertNotRegex(workflow, r"(?m)^    continue-on-error:")
        self.assertEqual(workflow.count("continue-on-error: true"), 1)
        self.assertIn("id: ui\n        continue-on-error: true\n", workflow)

    def test_the_gate_needs_every_lane(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        jobs = re.findall(r"^  ([a-z][a-z-]+):\n", workflow.split("\njobs:\n", 1)[1], re.MULTILINE)
        gate = workflow.split("\n  gate:\n", 1)[1]
        needed = re.search(r"needs: \[(.*)\]", gate).group(1).split(", ")

        # The alert and manual measurement run after required lanes, outside the gate.
        self.assertEqual(set(needed), set(jobs) - {"gate", "alert", "meeting-review-comparison"})
        self.assertIn("if: always() && github.event_name != 'push'", gate)


class UIPrerequisiteTests(unittest.TestCase):
    """Exercise the workflow's real final shell, not a duplicate Python policy."""

    @classmethod
    def setUpClass(cls):
        import re
        import textwrap

        cls.workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        cls.jobs = dict(re.findall(
            r"^  ([a-z][a-z-]+):\n(.*?)(?=^  [a-z][a-z-]+:\n|\Z)",
            cls.workflow, re.MULTILINE | re.DOTALL))
        final_step = cls.jobs["gate"].split(
            "      - name: Require every lane the selection asked for\n", 1)[1]
        cls.shell = textwrap.dedent(final_step.split("        run: |\n", 1)[1])

    def run_gate(self, **overrides):
        import os
        import subprocess

        environment = dict(os.environ, EVENT_NAME="workflow_dispatch", PR_IS_SAME_REPO="false",
                           HYGIENE_RESULT="success", LINT_RESULT="success",
                           SWIFT_REQUIRED="true",
                           BUILD_RESULT="success", IOS_REQUIRED="true", IOS_RESULT="success", SCOPE_SUMMARY="reason",
                           SCOPE_RESULT="success", UI_REQUIRED="true",
                           CONTROLS_REQUIRED="true",
                           CONTROLS_RESULT="success", UI_RESULT="success",
                           UI_VERIFIED="true", UI_STATE="passed")
        environment.update(overrides)
        return subprocess.run(["bash", "-euo", "pipefail", "-c", self.shell],
                              env=environment, text=True, capture_output=True, timeout=5)

    def test_native_and_product_builds_are_independent_single_owners(self):
        native = self.jobs["interruption"]
        build = self.jobs["ui-tests"]
        self.assertIn("    needs: [scope, build-and-test]\n", native)
        self.assertIn("&& 'tart-macos-26' || 'macos-26'", native)
        self.assertIn("&& 'tart-macos-26' || 'macos-26'", build)
        self.assertIn("needs.scope.outputs.interruption_controls == 'true'", native)
        self.assertEqual(native.count("run: make test-ui-interruption-safety "), 1)
        self.assertNotIn("test-ui-build", native)
        self.assertNotIn("test-ui-interruption-safety", build)
        self.assertEqual(build.count("run: make test-ui-host-products"), 1)
        self.assertIn("if: always()", native)
        self.assertIn("name: ui-interruption-safety-${{ github.run_id }}-${{ github.run_attempt }}", native)

    def test_interruption_evidence_is_archived_by_its_owning_job(self):
        native = self.jobs["interruption"]
        self.assertNotIn("archive-ui-interruption-evidence", self.jobs["ui-tests"])
        self.assertEqual(native.count("scripts/archive-ui-interruption-evidence.sh"), 1)
        self.assertIn("steps.interruption_controls.outcome != 'skipped'", native)
        upload = native.split("      - name: Upload interruption-control evidence\n", 1)[1]
        self.assertIn("path: ${{ runner.temp }}/ui-interruption-safety.tar.gz", upload)
        self.assertNotIn("path: ${{ runner.temp }}/ui-interruption-safety\n", upload)
        self.assertIn("if-no-files-found: error", upload)
        self.assertIn("steps.interruption_archive.outcome == 'success'", upload)
        self.assertNotIn("continue-on-error: true", upload)

    def test_locales_join_both_prerequisites_even_when_native_is_skipped(self):
        lane = self.jobs["ui-tests"]
        self.assertIn("needs: [scope, build-and-test, interruption]", lane)
        self.assertIn("always() && !cancelled()", lane)
        self.assertIn("needs.interruption.result == 'success'", lane)
        self.assertIn("needs.interruption.result == 'skipped'", lane)
        gate = self.jobs["gate"]
        self.assertIn("CONTROLS_REQUIRED: ${{ needs.scope.outputs.interruption_controls }}", gate)
        self.assertIn("CONTROLS_RESULT: ${{ needs.interruption.result }}", gate)

    def test_actual_gate_rejects_every_invalid_native_outcome_even_with_green_ui(self):
        states = ("success", "failure", "cancelled", "skipped", "", "neutral")
        for required in ("true", "false", "", "TRUE"):
            for result in states:
                with self.subTest(required=required, result=result):
                    accepted = (required, result) in (("true", "success"), ("false", "skipped"))
                    run = self.run_gate(CONTROLS_REQUIRED=required, CONTROLS_RESULT=result)
                    self.assertEqual(run.returncode == 0, accepted, run.stdout + run.stderr)
                    if not accepted:
                        self.assertIn("Native interruption controls contradict selection", run.stderr)

    def test_no_ui_change_requires_no_native_work(self):
        run = self.run_gate(UI_REQUIRED="false", CONTROLS_REQUIRED="false",
                            CONTROLS_RESULT="skipped",
                            UI_RESULT="skipped", UI_VERIFIED="", UI_STATE="")
        self.assertEqual(run.returncode, 0, run.stderr)

    def test_no_swift_change_allows_skipped_build_only_on_pull_request_without_other_macos_lanes(self):
        base = dict(EVENT_NAME="pull_request", PR_IS_SAME_REPO="false", SWIFT_REQUIRED="false", BUILD_RESULT="skipped", IOS_REQUIRED="false", IOS_RESULT="skipped",
                    UI_REQUIRED="false", CONTROLS_REQUIRED="false", CONTROLS_RESULT="skipped",
                    UI_RESULT="skipped", UI_VERIFIED="", UI_STATE="")
        self.assertEqual(self.run_gate(**base).returncode, 0)
        for overrides in (
            {"BUILD_RESULT": "success"},
            {"BUILD_RESULT": "failure"},
            {"PR_IS_SAME_REPO": ""},
            {"PR_IS_SAME_REPO": "TRUE"},
            {"SWIFT_REQUIRED": ""},
            {"SWIFT_REQUIRED": "TRUE"},
            {"UI_REQUIRED": "true", "UI_RESULT": "success", "UI_VERIFIED": "true", "UI_STATE": "passed"},
            {"IOS_REQUIRED": "true", "IOS_RESULT": "success"},
            {"EVENT_NAME": "workflow_dispatch"},
        ):
            with self.subTest(**overrides):
                run = self.run_gate(**{**base, **overrides})
                self.assertNotEqual(run.returncode, 0, run.stdout)

    def test_pull_request_gate_skips_macos_on_same_repo_and_requires_build_on_forks(self):
        same_repo_base = dict(EVENT_NAME="pull_request", PR_IS_SAME_REPO="true", SWIFT_REQUIRED="true",
                              BUILD_RESULT="skipped", IOS_RESULT="skipped", CONTROLS_RESULT="skipped", UI_RESULT="skipped")
        self.assertEqual(self.run_gate(**same_repo_base).returncode, 0)
        for overrides in (
            {"BUILD_RESULT": "success"},
            {"BUILD_RESULT": "failure"},
            {"HYGIENE_RESULT": "failure"},
            {"LINT_RESULT": "failure"},
            {"SCOPE_RESULT": "failure"},
            {"IOS_RESULT": "success"},
            {"CONTROLS_RESULT": "success"},
            {"UI_RESULT": "success"},
        ):
            with self.subTest(same_repo=True, **overrides):
                run = self.run_gate(**{**same_repo_base, **overrides})
                self.assertNotEqual(run.returncode, 0, run.stdout)

        fork_base = dict(EVENT_NAME="pull_request", PR_IS_SAME_REPO="false", SWIFT_REQUIRED="true",
                         BUILD_RESULT="success", IOS_RESULT="skipped", CONTROLS_RESULT="skipped", UI_RESULT="skipped")
        self.assertEqual(self.run_gate(**fork_base).returncode, 0)
        for overrides in (
            {"BUILD_RESULT": "skipped"},
            {"BUILD_RESULT": "failure"},
            {"PR_IS_SAME_REPO": ""},
            {"IOS_RESULT": "success"},
            {"CONTROLS_RESULT": "success"},
            {"UI_RESULT": "success"},
        ):
            with self.subTest(same_repo=False, **overrides):
                run = self.run_gate(**{**fork_base, **overrides})
                self.assertNotEqual(run.returncode, 0, run.stdout)

    def test_no_ui_selection_rejects_unexpected_native_work(self):
        run = self.run_gate(UI_REQUIRED="false")
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("cannot require native controls", run.stderr)

    def test_other_failures_cannot_hide_behind_successful_native_controls(self):
        for key in ("HYGIENE_RESULT", "LINT_RESULT", "SCOPE_RESULT", "BUILD_RESULT", "UI_RESULT"):
            for result in ("failure", "cancelled", "skipped", ""):
                with self.subTest(key=key, result=result):
                    run = self.run_gate(**{key: result})
                    self.assertNotEqual(run.returncode, 0, run.stdout)
        run = self.run_gate(UI_STATE="passed", UI_VERIFIED="false")
        self.assertNotEqual(run.returncode, 0, run.stdout)

    def test_every_combination_of_a_required_lane_and_a_result_is_decided(self):
        states = ("success", "failure", "cancelled", "skipped", "")
        for hygiene, lint, scope, build in itertools.product(states, repeat=4):
            with self.subTest(hygiene=hygiene, lint=lint, scope=scope, build=build):
                run = self.run_gate(HYGIENE_RESULT=hygiene, LINT_RESULT=lint, SCOPE_RESULT=scope, BUILD_RESULT=build)
                self.assertEqual(run.returncode == 0, {hygiene, lint, scope, build} == {"success"}, run.stderr)

    def test_a_hosted_failure_stays_red_and_names_the_rerun(self):
        run = self.run_gate(UI_RESULT="failure", UI_STATE="infrastructure-advisory", UI_VERIFIED="false")

        self.assertNotEqual(run.returncode, 0, run.stdout)
        self.assertIn("infrastructure-advisory", run.stderr)
        self.assertIn("Rerun the failed jobs", run.stderr)

    def test_a_selection_that_said_nothing_is_not_a_skip(self):
        for required in ("", "TRUE", "maybe"):
            with self.subTest(required=required):
                run = self.run_gate(UI_REQUIRED=required, CONTROLS_REQUIRED="false", CONTROLS_RESULT="skipped",
                                    UI_RESULT="skipped")
                self.assertNotEqual(run.returncode, 0, run.stdout)
                self.assertIn("did not say whether UI is required", run.stderr)

    def test_a_skipped_ui_lane_needs_the_reason_scope_gave(self):
        for overrides in ({"SCOPE_SUMMARY": ""}, {"UI_RESULT": "success"}, {"UI_RESULT": "cancelled"}):
            with self.subTest(**overrides):
                values = dict(UI_REQUIRED="false", CONTROLS_REQUIRED="false", CONTROLS_RESULT="skipped",
                              UI_RESULT="skipped", UI_VERIFIED="", UI_STATE="")
                run = self.run_gate(**{**values, **overrides})
                self.assertNotEqual(run.returncode, 0, run.stdout)
                self.assertIn("needs its reason and a skipped lane", run.stderr)

    def test_ios_portability_follows_the_event(self):
        for event, result, accepted in (("pull_request", "skipped", True), ("pull_request", "success", False),
                                        ("workflow_dispatch", "success", True), ("workflow_dispatch", "skipped", False),
                                        ("workflow_dispatch", "failure", False), ("pull_request", "cancelled", False)):
            with self.subTest(event=event, result=result):
                extra = {"CONTROLS_RESULT": "skipped", "UI_RESULT": "skipped"} if event == "pull_request" else {}
                run = self.run_gate(EVENT_NAME=event, IOS_RESULT=result, **extra)
                self.assertEqual(run.returncode == 0, accepted, run.stderr)

    def select_ios_lane(self, repository, base, head):
        import tempfile
        import textwrap

        step = self.jobs["scope"].split("- name: Select the iOS lane\n", 1)[1].split("        run: |\n", 1)[1]
        with tempfile.NamedTemporaryFile("r") as output:
            environment = dict(os.environ, BASE_SHA=base, HEAD_SHA=head, GITHUB_OUTPUT=output.name)
            run = subprocess.run(["bash", "-e", "-c", textwrap.dedent(step.split("\n\n", 1)[0])], cwd=repository,
                                 env=environment, text=True, capture_output=True, timeout=10)
            return run.returncode, output.read()

    def commit_change(self, repository, path):
        def git(*arguments):
            return subprocess.run(["git", "-c", "user.name=test", "-c", "user.email=test@example.com", *arguments],
                                  cwd=repository, check=True, text=True, capture_output=True).stdout.strip()

        if not (repository / ".git").exists():
            git("init", "-q")
        (repository / path).write_text(f"{git('rev-list', '--all', '--count')}\n", encoding="utf-8")
        git("add", "-A")
        git("commit", "-q", "-m", path)
        return git("rev-parse", "HEAD")

    def test_only_the_package_manifest_and_lock_select_the_ios_lane(self):
        import tempfile

        for path, required in (("Package.swift", "true"), ("Package.resolved", "true"),
                               ("Sources.swift", "false"), ("Package.swift.md", "false")):
            with self.subTest(path=path), tempfile.TemporaryDirectory() as directory:
                repository = Path(directory)
                base = self.commit_change(repository, "README.md")
                head = self.commit_change(repository, path)

                status, output = self.select_ios_lane(repository, base, head)

                self.assertEqual((status, output), (0, f"required={required}\n"))

    def test_an_unreadable_diff_fails_instead_of_skipping_the_ios_lane(self):
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            repository = Path(directory)
            head = self.commit_change(repository, "README.md")

            status, output = self.select_ios_lane(repository, "0" * 40, head)

            self.assertNotEqual(status, 0)
            self.assertEqual(output, "")

    def test_a_manual_dispatch_needs_the_ios_compile_to_pass(self):
        for result, accepted in (("success", True), ("skipped", False), ("failure", False), ("cancelled", False)):
            with self.subTest(result=result):
                run = self.run_gate(EVENT_NAME="workflow_dispatch", IOS_REQUIRED="true", IOS_RESULT=result)
                self.assertEqual(run.returncode == 0, accepted, run.stderr)

    def test_a_failed_receipt_download_still_reaches_the_classifier_and_the_final_step(self):
        gate = self.jobs["gate"]
        self.assertIn("if: always() && github.event_name == 'workflow_dispatch' && needs.scope.outputs.required == 'true'",
                      gate.split("- name: Classify functional evidence", 1)[1][:260])
        self.assertIn("if: always()\n", gate.split("- name: Require every lane", 1)[1][:60])
        self.assertIn("name: ui-receipts-${{ github.run_id }}-${{ needs.ui-tests.outputs.attempt }}", gate)


class UIArtifactTransportTests(unittest.TestCase):
    @staticmethod
    def receipt(locale: str):
        return {
            "budgetStatus": "passed",
            "budgetViolations": [],
            "buildDurationSeconds": 2.0,
            "caseCount": 1,
            "locale": locale,
            "maximumSeconds": 1.0,
            "measurementPolicy": "xcresult-duration-with-activity-boundary-exclusions-v2",
            "p50Seconds": 1.0,
            "p95Seconds": 1.0,
            "runtimeAdjustments": [],
            "schemaVersion": 3,
            "selectorCount": 1,
            "testDurationSeconds": 1.0,
            "testWallDurationSeconds": 2.0,
            "tests": [{
                "durationSeconds": 1.0,
                "identifier": "LibraryUITests/testLibrary()",
                "result": "Passed",
            }],
        }

    @staticmethod
    def execution(locale: str):
        return {
            "classification": "completed",
            "failureSignature": None,
            "locale": locale,
            "logSHA256": "a" * 64,
            "resultBundlePresent": True,
            "runtimeReceiptPresent": True,
            "schemaVersion": 1,
            "selectorCount": 1,
            "xcodebuildExitStatus": 0,
        }

    def lane_receipt(self, **change):
        cases = [{"identifier": case["identifier"]} for case in self.receipt("en")["tests"]]
        return {"sha": "a" * 40, "attempt": 1, "selection": {"selected": ["PortavozUITests/LibraryUITests/testLibrary"]},
                "executed": cases, "notExecuted": [], **change}

    def receipt_paths(self, locale):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        marker = "      - name: Publish compact classifier receipts\n"
        self.assertIn(marker, workflow, "the classifier must not download result bundles")
        step = workflow.split(marker, 1)[1].split("\n      - name:", 1)[0]
        self.assertIn("if: always()", step)
        self.assertIn("name: ui-receipts-${{ github.run_id }}-${{ github.run_attempt }}", step)
        self.assertIn("if-no-files-found: error", step)
        paths = step.split("          path: |\n", 1)[1].split(
            "          if-no-files-found:", 1)[0]
        paths = [line.strip().replace("/en-", f"/{locale}-")
                 for line in paths.splitlines() if line.strip()]
        self.assertEqual(set(paths), {
            f"dist/ui-test-results/{locale}-runtime.json",
            f"dist/ui-test-results/{locale}-execution.json",
            f"dist/ui-test-results/{locale}-outcome.txt",
            f"dist/ui-test-results/{locale}-lane.json",
        })
        self.assertEqual(len(paths), 4)
        return paths

    def test_classifier_fetches_only_receipts_without_removing_raw_evidence(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        gate = workflow.split("\n  gate:\n", 1)[1]
        self.assertIn("name: ui-receipts-${{ github.run_id }}-${{ needs.ui-tests.outputs.attempt }}", gate)
        self.assertNotIn("ui-evidence-", gate)
        raw = workflow.split("      - name: Preserve UI evidence\n", 1)[1]
        self.assertIn("name: ui-evidence-${{ github.run_id }}-${{ github.run_attempt }}", raw)
        self.assertIn("path: dist/ui-test-results", raw)
        self.assertIn("retention-days: 7", raw)
        self.receipt_paths("en")

    def classify_transported_files(
        self, *, remove=None, replace=None, lanes=("en",),
    ):
        import os
        import shutil
        import subprocess
        import tempfile
        import textwrap

        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        step = workflow.split(
            "      - name: Classify functional evidence and hosted runtime drift\n", 1)[1]
        shell = textwrap.dedent(step.split("        run: |\n", 1)[1].split(
            "\n      - name:", 1)[0])
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            producer = root / "producer"
            results = producer / "dist/ui-test-results"
            results.mkdir(parents=True)
            for locale in lanes:
                (results / f"{locale}-runtime.json").write_text(json.dumps(self.receipt(locale)))
                (results / f"{locale}-execution.json").write_text(json.dumps(self.execution(locale)))
                (results / f"{locale}-outcome.txt").write_text("success\n")
                (results / f"{locale}-lane.json").write_text(json.dumps(self.lane_receipt()))
            (results / "en.xcresult").mkdir()
            (results / "en.xcresult/large-result").write_bytes(b"unneeded by the classifier")
            (results / "en.log").write_text("retained diagnostic log")
            if remove:
                (results / remove).unlink()
            if replace:
                name, contents = replace
                (results / name).write_text(contents)

            consumer = root / "consumer"
            destination = consumer / "dist/ui-test-results"
            destination.mkdir(parents=True)
            for locale in lanes:
                for relative in self.receipt_paths(locale):
                    source = producer / relative
                    if source.exists():
                        shutil.copyfile(source, destination / source.name)
            self.assertFalse((destination / "en.xcresult").exists())
            self.assertFalse((destination / "en.log").exists())
            self.assertTrue((results / "en.xcresult/large-result").is_file())
            (consumer / "scripts").mkdir()
            shutil.copyfile(ROOT / "scripts/ui_test_ci_gate.mjs",
                            consumer / "scripts/ui_test_ci_gate.mjs")
            output = root / "github-output"
            environment = dict(os.environ, HEAD_SHA="a" * 40, ATTEMPT="1", GITHUB_OUTPUT=str(output))
            result = subprocess.run(["bash", "-euo", "pipefail", "-c", shell],
                                    cwd=consumer, env=environment, capture_output=True,
                                    text=True, timeout=5)
            return result, output.read_text() if output.exists() else ""

    def test_actual_classifier_accepts_the_english_lane_without_result_bundles(self):
        run, outputs = self.classify_transported_files()
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertIn("verified=true", outputs)

    def test_a_lane_receipt_of_another_head_or_with_gaps_never_qualifies(self):
        cases = (
            ({"sha": "b" * 40}, "another head"), ({"attempt": 2}, "another attempt"), ({"executed": []}, "zero tests"),
            ({"notExecuted": ["y"]}, "did not run"), ({"selection": {"selected": ["a", "b"]}}, "different counts"),
            ({"selection": {"selected": []}}, "different counts"), ({"selection": None}, "shape differs"),
            ({"executed": [{"identifier": "AnotherUITests/testOther()"}]}, "disagrees with the runtime"),
        )
        for change, message in cases:
            with self.subTest(change=change):
                run, outputs = self.classify_transported_files(
                    replace=("en-lane.json", json.dumps(self.lane_receipt(**change))))
                self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
                self.assertIn(message, run.stderr)
                self.assertIn("verified=false", outputs)

        run, outputs = self.classify_transported_files(remove="en-lane.json")
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertIn("lane receipt is unreadable", run.stderr)

    def test_transported_spanish_lane_never_qualifies(self):
        run, outputs = self.classify_transported_files(lanes=("en", "es"))
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertIn("es: unsupported locale lane", run.stderr)
        self.assertIn("verified=false", outputs)
        self.assertIn("--locales en \\\n", (ROOT / ".github/workflows/ci.yml").read_text())

    def test_transport_cannot_hide_missing_or_corrupt_required_evidence(self):
        for locale in ("en",):
            for suffix in ("runtime.json", "execution.json", "outcome.txt"):
                name = f"{locale}-{suffix}"
                with self.subTest(missing=name):
                    run, outputs = self.classify_transported_files(remove=name)
                    self.assertNotEqual(run.returncode, 0, run.stdout)
                    self.assertNotIn("verified=true", outputs)
                with self.subTest(corrupt=name):
                    run, outputs = self.classify_transported_files(replace=(name, "corrupt"))
                    self.assertNotEqual(run.returncode, 0, run.stdout)
                    self.assertNotIn("verified=true", outputs)



class NightlyUIWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = (ROOT / ".github/workflows/ui-nightly.yml").read_text(encoding="utf-8")

    def test_nightly_runs_on_demand_only_without_cron(self):
        triggers = self.workflow.split("\npermissions:", 1)[0]
        self.assertNotIn("schedule:", triggers)
        self.assertIn("  workflow_dispatch:\n", triggers)
        self.assertNotIn("pull_request", triggers)
        self.assertNotIn("  push:", triggers)
        self.assertIn("group: ui-nightly-${{ github.ref }}\n  cancel-in-progress: false", self.workflow)

    def test_every_scheduled_run_executes_the_catalog(self):
        self.assertNotIn("freshness", self.workflow)
        self.assertNotIn("actions: read", self.workflow)

    def test_four_shards_share_one_build_and_cover_the_validated_catalog(self):
        self.assertEqual(self.workflow.count("run: make test-ui-host-products-mlx"), 1)
        self.assertEqual(self.workflow.count("run: make test-ui-run"), 1)
        self.assertIn("node scripts/ui_test_scope.mjs --validate-catalog --all --format github", self.workflow)
        self.assertIn("shard: [1, 2, 3, 4]", self.workflow)
        self.assertIn('--all --shard "${{ matrix.shard }}/4" --format github', self.workflow)
        self.assertIn("fail-fast: false", self.workflow)
        self.assertIn("UI_TEST_LOCALES: en", self.workflow)
        self.assertIn('UI_TEST_ENFORCE_RUNTIME_BUDGET: "false"', self.workflow)
        self.assertIn("run: make test-ui-interruption-safety", self.workflow)

    def test_each_shard_uses_the_pull_request_classifier(self):
        self.assertEqual(self.workflow.count("continue-on-error: true"), 1)
        self.assertIn("node scripts/ui_test_ci_gate.mjs --results dist/ui-test-results --locales en", self.workflow)
        self.assertIn('--english-outcome "$OUTCOME"', self.workflow)
        self.assertIn("OUTCOME: ${{ steps.ui.outcome }}", self.workflow)
        # Success must mean verified evidence; an advisory shard fails the run.
        self.assertIn('if [[ "$STATE" != "passed" || "$VERIFIED" != "true" ]]; then', self.workflow)
        self.assertIn("VERIFIED: ${{ steps.classify.outputs.verified }}", self.workflow)

    def test_a_night_never_holds_more_than_two_macos_slots(self):
        interruption = self.workflow.split("  interruption-controls:\n", 1)[1].split("\n  # Main's seeds", 1)[0]
        clean = self.workflow.split("  clean-build-and-test:\n", 1)[1].split("\n  # After the jobs above", 1)[0]
        shard = self.workflow.split("  shard:\n", 1)[1].split("\n  alert:\n", 1)[0]

        # Lightweight interruption controls overlap with build-ui-products, while
        # clean-build-and-test waits for build-ui-products so two compiles never contend.
        self.assertNotIn("needs:", interruption)
        self.assertIn("needs: [build-ui-products]\n", clean)
        self.assertIn("needs: [build-ui-products, interruption-controls, clean-build-and-test]\n", shard)
        self.assertIn("!cancelled() && needs.build-ui-products.result == 'success'", shard)
        self.assertIn("max-parallel: 2\n", shard)
        self.assertEqual(self.workflow.split("\n  shard:\n", 1)[1].count("shard: [1, 2, 3, 4]"), 1)

    def test_any_unverified_or_cancelled_job_reaches_the_alert(self):
        alert = self.workflow.split("\n  alert:\n", 1)[1]

        self.assertIn("needs: [build-ui-products, interruption-controls, clean-build-and-test, shard]\n", alert)
        self.assertIn("if: always()\n", alert)
        self.assertIn("issues: write\n", alert)
        self.assertIn("NEEDS: ${{ toJSON(needs) }}\n", alert)
        self.assertIn("runs-on: ubuntu-latest\n", alert)
        # Only the alert may write; the jobs running tests keep read-only tokens.
        self.assertEqual(self.workflow.count("issues: write"), 1)
        self.assertIn("permissions:\n  contents: read\n", self.workflow)

    def test_the_watch_runs_on_demand_only_without_cron(self):
        watch = (ROOT / ".github/workflows/ui-nightly-watch.yml").read_text(encoding="utf-8")
        triggers = watch.split("\npermissions:", 1)[0]

        self.assertNotIn("  push:", triggers)
        self.assertNotIn("  schedule:", triggers)
        self.assertIn("  workflow_dispatch:\n", triggers)
        self.assertNotIn("pull_request", triggers)
        self.assertIn("  actions: read\n", watch)
        self.assertIn("  issues: write\n", watch)
        self.assertIn("scripts/ui_nightly_health.mjs freshness", watch)

    def test_a_red_push_run_reaches_its_alert(self):
        ci = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        alert = ci.split("\n  alert:\n", 1)[1]

        self.assertIn("needs: [repository-hygiene, lint]\n", alert)
        self.assertIn("if: always() && github.event_name == 'push'\n", alert)
        self.assertIn("NEEDS: ${{ toJSON(needs) }}\n", alert)
        self.assertIn("RUN_NUMBER: ${{ github.run_number }}\n", alert)
        self.assertIn("scripts/ui_nightly_health.mjs push-alert", alert)
        self.assertIn("OWNER: ${{ github.repository_owner }}\n", alert)
        self.assertIn('--assignee "$OWNER"', alert)
        # Only the alert may write.
        self.assertEqual(ci.count("issues: write"), 1)
        self.assertIn("issues: write\n", alert)
        self.assertIn("actions: read\n", alert)
        self.assertIn("\npermissions:\n  contents: read\n", ci)
        self.assertNotIn("continue-on-error", alert)

    def test_the_watch_repairs_a_push_alert_that_could_not_report(self):
        watch = (ROOT / ".github/workflows/ui-nightly-watch.yml").read_text(encoding="utf-8")

        job = watch.split("\n  ci-push:\n", 1)[1]
        self.assertIn("scripts/ui_nightly_health.mjs push-watch", job)
        self.assertIn("OWNER: ${{ github.repository_owner }}\n", job)
        self.assertIn('--assignee "$OWNER"', job)
        self.assertNotIn("continue-on-error", watch)

    def test_pull_requests_select_within_the_budget_and_report_what_was_cut(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")

        self.assertEqual(workflow.count("node scripts/ui_test_scope.mjs --ranked"), 2)
        self.assertNotIn("ui_test_scope.mjs --budget", workflow)
        self.assertIn("node scripts/ui_test_scope.mjs --all --format github", workflow)
        self.assertIn("ranked: ${{ steps.select.outputs.ranked }}", workflow)
        self.assertIn("cut: ${{ steps.fit.outputs.cut }}", workflow)
        self.assertIn("UI_TESTS: ${{ steps.fit.outputs.tests }}", workflow)
        self.assertIn("UI_CUT: ${{ needs.ui-tests.outputs.cut }}", workflow)
        self.assertIn("DEFERRED: ${{ steps.fit.outputs.deferred }}", workflow)
        self.assertIn('Deferred to nightly: $deferred', workflow)
        self.assertNotIn("needs.scope.outputs.deferred", workflow)
        self.assertIn("::notice title=ui-budget-cut::", workflow)
        self.assertIn('--cut "$CUT"', workflow)
        self.assertIn("Not run, for nightly to own: $UI_CUT", workflow)

    def test_nightly_owns_a_clean_build_and_seeds_only_from_main(self):
        clean = self.workflow.split("  clean-build-and-test:\n", 1)[1].split("\n  # After the jobs above", 1)[0]

        self.assertNotIn("actions/cache/restore@", clean)
        self.assertIn("run: scripts/run-swift-tests.sh --disable-default-traits --only-use-versions-from-resolved-file -Xswiftc -warnings-as-errors\n", clean)
        self.assertIn("PORTAVOZ_XCTEST_BATCH_SEED: ${{ github.run_id }}\n", clean)
        self.assertIn('PORTAVOZ_SWIFT_INCLUDE_NIGHTLY_ONLY: "1"\n', clean)
        self.assertLess(clean.index("run-swift-tests.sh"), clean.index("ci_swift_source_stamps.py snapshot"))
        self.assertEqual(clean.count("if: github.ref == 'refs/heads/main'"), 2)
        self.assertIn("if: steps.swift_cache_size.outputs.save == 'true'", clean)
        self.assertIn("key: ${{ steps.swift_cache_key.outputs.clean_key }}", clean)

    def test_every_macos_job_uses_the_fixed_toolchain(self):
        self.assertEqual(
            self.workflow.count(
                "runs-on: ${{ vars.USE_LOCAL_MACOS_RUNNER == 'true' && 'tart-macos-26' || 'macos-26' }}"
            ),
            4,
        )
        self.assertEqual(self.workflow.count("DEVELOPER_DIR: /Applications/Xcode_26.6.app/Contents/Developer"), 4)
        self.assertEqual(self.workflow.count("run: scripts/verify-ci-toolchain.sh 26 26.6"), 4)

    def test_centinela_execute_gates_macos_runs_and_update_cask_serializes(self):
        centinela_exec = (ROOT / ".github/workflows/centinela-execute.yml").read_text(encoding="utf-8")
        update_cask = (ROOT / ".github/workflows/update-cask.yml").read_text(encoding="utf-8")
        ci = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        swiftlint_runner = (ROOT / "scripts/run-ci-swiftlint.sh").read_text(encoding="utf-8")

        self.assertIn("concurrency:\n", centinela_exec)
        self.assertIn("    if: >-", centinela_exec)
        self.assertIn("centinela: draft-pr", centinela_exec)
        self.assertIn("/centinela fix-nits", centinela_exec)
        self.assertIn("concurrency:\n  group: update-cask\n", update_cask)
        self.assertIn("Cache checksum-pinned SwiftLint 0.65.0", ci)
        self.assertIn("PORTAVOZ_SWIFTLINT_CACHE_DIR", swiftlint_runner)


if __name__ == "__main__":
    unittest.main()
