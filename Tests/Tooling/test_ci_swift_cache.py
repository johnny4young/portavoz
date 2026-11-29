"""Cache compatibility and execution-policy regressions (no macOS required)."""

import contextlib
import importlib.util
import io
import os
from pathlib import Path
import re
import subprocess
import tempfile
import textwrap
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
COMMIT = "a" * 40
MAIN_ONLY = ("if: github.event_name != 'pull_request' && github.ref == 'refs/heads/main' && "
             "steps.swift_cache.outputs.cache-hit != 'true'")
SPEC = importlib.util.spec_from_file_location("ci_swift_cache_key", ROOT / "scripts/ci_swift_cache_key.py")
cache = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cache)


class SwiftCacheIdentityTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        for name in cache.GRAPH_INPUTS:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(name)
        self.environment = patch.dict(os.environ, {
            "DEVELOPER_DIR": str(self.root), "ImageOS": "macos26", "ImageVersion": "20261001.1",
        })
        self.environment.start()
        self.addCleanup(self.environment.stop)
        self.commands = patch.object(cache, "command_output", side_effect=lambda command: " ".join(command))
        self.commands.start()
        self.addCleanup(self.commands.stop)
        self.machine = patch.object(cache.platform, "machine", return_value="arm64")
        self.machine.start()
        self.addCleanup(self.machine.stop)

    def key(self, lane="build-and-test", commit=COMMIT):
        return cache.cache_key(self.root, lane, commit)

    def test_key_is_deterministic_bounded_and_safe_for_github_output(self):
        self.assertEqual(self.key(), self.key())
        self.assertRegex(self.key(), r"^swift-build-v3-build-and-test-[a-f0-9]{64}-[a-f0-9]{16}-[0-9a-f]{40}$")
        self.assertLess(len(self.key()), 512)

    def test_each_main_commit_seeds_its_own_entry_under_one_graph_prefix(self):
        prefix = cache.graph_prefix(self.root, "build-and-test")
        other = "b" * 40
        self.assertEqual(self.key(), prefix + COMMIT)
        self.assertEqual(self.key(commit=other), prefix + other)
        for commit in ("", "A" * 40, "a" * 39, "a" * 41, "refs/heads/main", f"{COMMIT}\nkey=x"):
            with self.subTest(commit=commit), self.assertRaises(ValueError):
                self.key(commit=commit)

    def test_a_moved_dependency_changes_the_key_but_keeps_the_toolchain_prefix(self):
        baseline = self.key()
        prefix = cache.cache_prefix(self.root, "build-and-test")
        graph = cache.graph_prefix(self.root, "build-and-test")
        for name in cache.GRAPH_INPUTS:
            with self.subTest(name=name):
                path = self.root / name
                original = path.read_bytes()
                path.write_bytes(original + b"\nchanged")
                self.assertNotEqual(self.key(), baseline)
                self.assertNotEqual(cache.graph_prefix(self.root, "build-and-test"), graph)
                self.assertEqual(cache.cache_prefix(self.root, "build-and-test"), prefix)
                self.assertTrue(self.key().startswith(prefix))
                path.write_bytes(original)
                self.assertEqual(self.key(), baseline)

    def test_flags_are_part_of_the_toolchain_identity(self):
        baseline = cache.cache_prefix(self.root, "build-and-test")
        changed = {**cache.BUILD_CONTRACT, "flags": ()}
        with patch.object(cache, "BUILD_CONTRACT", changed):
            self.assertNotEqual(cache.cache_prefix(self.root, "build-and-test"), baseline)
        ios_baseline = cache.cache_prefix(self.root, "ios-portability")
        for field, value in (("flags", ()), ("triple", "x86_64-apple-ios26.0-simulator"), ("targets", ("PortavozCore",))):
            with self.subTest(ios_field=field), patch.object(cache, "IOS_BUILD_CONTRACT", {**cache.IOS_BUILD_CONTRACT, field: value}):
                self.assertNotEqual(cache.cache_prefix(self.root, "ios-portability"), ios_baseline)

    def test_editing_a_workflow_or_script_keeps_the_seed(self):
        baseline = self.key()
        for name in (".github/workflows/ci.yml", "scripts/run-swift-tests.sh", "scripts/ci_swift_cache_key.py"):
            with self.subTest(name=name):
                path = self.root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("changed")
                self.assertEqual(self.key(), baseline)

    def test_every_compiling_workflow_uses_the_contract_flags(self):
        flags = " ".join(cache.BUILD_CONTRACT["flags"])
        for name in ("ci.yml", "ui-nightly.yml"):
            with self.subTest(name=name):
                workflow = (ROOT / ".github/workflows" / name).read_text()
                self.assertIn(f"run: scripts/run-swift-tests.sh {flags}\n", workflow)
        self.assertIn('swift build --build-tests ${build[@]+"${build[@]}"}',
                      (ROOT / "scripts/run-swift-tests.sh").read_text())
        self.assertIn(f"flags=({flags})\n", (ROOT / "scripts/build-ui-host-products.sh").read_text())
        ios_runner = (ROOT / "scripts/check-ios-portability.sh").read_text()
        self.assertIn(f'triple="{cache.IOS_BUILD_CONTRACT["triple"]}"', ios_runner)
        self.assertIn(f'targets=({" ".join(cache.IOS_BUILD_CONTRACT["targets"])})', ios_runner)
        for flag in cache.IOS_BUILD_CONTRACT["flags"]:
            self.assertIn(flag, ios_runner)

    def test_the_ui_lane_restores_the_seed_exactly_as_build_and_test_does(self):
        def restore_steps(job):
            block = job.split("      - name: Identify compatible Swift build state\n", 1)[1]
            block = block.split("            rm -rf .build\n          fi\n", 1)[0]
            return [line for line in block.splitlines() if line.strip() and not line.lstrip().startswith("#")]

        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        build = workflow.split("\n  build-and-test:\n", 1)[1].split("\n  ios-portability:\n", 1)[0]
        lane = workflow.split("\n  ui-tests:\n", 1)[1].split("\n  gate:\n", 1)[0]
        self.assertEqual(restore_steps(lane), restore_steps(build))

    def test_the_command_reads_the_toolchain_once(self):
        arguments = ["cache", "--lane", "build-and-test", "--commit", COMMIT]
        with patch.object(cache, "ROOT", self.root), patch("sys.argv", arguments), patch.object(
                cache, "cache_prefix", wraps=cache.cache_prefix) as prefix:
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(cache.main(), 0)
        self.assertEqual(prefix.call_count, 1)

    def test_a_clean_seed_is_restorable_through_the_graph_prefix(self):
        clean = cache.clean_cache_key(self.root, "build-and-test", COMMIT)

        self.assertTrue(clean.startswith(cache.graph_prefix(self.root, "build-and-test")))
        self.assertNotEqual(clean, self.key())
        with self.assertRaises(ValueError):
            cache.clean_cache_key(self.root, "build-and-test", "nope")

    def test_lane_image_architecture_and_developer_directory_are_separate(self):
        baseline = self.key()
        with self.assertRaises(ValueError):
            self.key("sequoia-compatibility")
        for name in ("ImageOS", "ImageVersion", "DEVELOPER_DIR"):
            with self.subTest(name=name):
                changed = self.root / "other-xcode"
                changed.mkdir(exist_ok=True)
                with patch.dict(os.environ, {name: str(changed)}):
                    self.assertNotEqual(self.key(), baseline)
        with patch.object(cache.platform, "machine", return_value="x86_64"):
            self.assertNotEqual(self.key(), baseline)

    def test_each_tool_and_sdk_identity_invalidates_the_key(self):
        for lane, commands in (("build-and-test", cache.COMMANDS), ("ios-portability", cache.IOS_COMMANDS)):
            baseline = self.key(lane=lane)
            for changed in commands:
                with self.subTest(lane=lane, command=changed), patch.object(
                    cache, "command_output",
                    side_effect=lambda command: "changed" if command == changed else " ".join(command),
                ):
                    self.assertNotEqual(self.key(lane=lane), baseline)

    def test_workspace_path_cannot_reuse_absolute_compiler_state(self):
        baseline = self.key()
        with patch.object(cache.Path, "resolve", return_value=Path("/different/workspace")):
            self.assertNotEqual(self.key(), baseline)

    def test_first_party_changes_keep_the_graph_prefix(self):
        baseline = cache.cache_prefix(self.root, "build-and-test")
        source = self.root / "Sources/Example.swift"
        source.parent.mkdir()
        for content in ("let value = 1", "let value = 2"):
            source.write_text(content)
            self.assertEqual(cache.cache_prefix(self.root, "build-and-test"), baseline)
        source.unlink()
        self.assertEqual(cache.cache_prefix(self.root, "build-and-test"), baseline)
        # This only proves key policy. Native fresh-checkout/changed-source runs
        # separately qualify SwiftPM invalidation; cache state is never test proof.

    def test_missing_input_or_tool_identity_fails_instead_of_a_broad_fallback(self):
        with patch.object(cache, "command_output", side_effect=subprocess.CalledProcessError(1, "xcrun")):
            with self.assertRaises(subprocess.CalledProcessError):
                self.key()
        (self.root / "Package.resolved").unlink()
        with self.assertRaises(FileNotFoundError):
            self.key()

    def test_unknown_lane_and_missing_developer_directory_are_rejected(self):
        with self.assertRaises(ValueError):
            self.key("unknown-lane")
        ios_key = self.key("ios-portability")
        self.assertRegex(ios_key, r"^swift-build-v3-ios-portability-[a-f0-9]{64}-[a-f0-9]{16}-[0-9a-f]{40}$")
        self.assertNotEqual(ios_key, self.key("build-and-test"))
        with patch.dict(os.environ, {"DEVELOPER_DIR": ""}):
            with self.assertRaises(ValueError):
                self.key()

    def test_cli_emits_the_prefix_and_key_lines_and_fails_closed(self):
        arguments = ["cache", "--lane", "build-and-test", "--commit", COMMIT]
        with patch.object(cache, "ROOT", self.root), patch("sys.argv", arguments):
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(cache.main(), 0)
            prefix = cache.cache_prefix(self.root, "build-and-test")
            graph = cache.graph_prefix(self.root, "build-and-test")
            clean = cache.clean_cache_key(self.root, "build-and-test", COMMIT)
            self.assertEqual(output.getvalue(), f"prefix={prefix}\ngraph_prefix={graph}\nkey={self.key()}\nclean_key={clean}\n")
            with patch.object(cache, "graph_digest", side_effect=ValueError("invalid")):
                with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as error:
                    cache.main()
                self.assertEqual(error.exception.code, 1)


class SwiftCacheCommandTests(unittest.TestCase):
    def test_command_collection_is_bounded_and_rejects_empty_or_failed_output(self):
        with patch.object(cache.subprocess, "run") as run:
            run.return_value.stdout = "identity\n"
            self.assertEqual(cache.command_output(("xcrun", "swift", "--version")), "identity")
            run.assert_called_once_with(("xcrun", "swift", "--version"), check=True,
                                        text=True, capture_output=True, timeout=30)
            run.return_value.stdout = " \n"
            with self.assertRaises(ValueError):
                cache.command_output(("xcrun",))
            run.side_effect = subprocess.TimeoutExpired("xcrun", 30)
            with self.assertRaises(subprocess.TimeoutExpired):
                cache.command_output(("xcrun",))


class SwiftCacheWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        cls.jobs = dict(re.findall(r"^  ([a-z][a-z-]+):\n(.*?)(?=^  [a-z][a-z-]+:\n|\Z)",
                                  cls.workflow, re.MULTILINE | re.DOTALL))

    def test_only_complete_swift_test_lanes_use_the_cache(self):
        for name, job in self.jobs.items():
            with self.subTest(job=name):
                # The UI lane reads build-and-test's seed and never saves one.
                self.assertEqual("actions/cache/restore@" in job, name in (*cache.LANES, "ui-tests"))
                self.assertEqual("actions/cache/save@" in job, name in cache.LANES)

    def test_every_run_restores_its_graph_then_its_toolchain_and_tests_are_unconditional(self):
        for lane in cache.LANES:
            with self.subTest(lane=lane):
                job = self.jobs[lane]
                steps = job.split("      - ")[1:]
                expected_path = ".build/ios-portability" if lane == "ios-portability" else ".build"
                expected_run = ("run: scripts/check-ios-portability.sh"
                                if lane == "ios-portability"
                                else "run: scripts/run-swift-tests.sh")
                compile_steps = [step for step in steps if expected_run in step]
                self.assertEqual(len(compile_steps), 1)
                self.assertNotIn("if:", compile_steps[0])
                self.assertNotIn("continue-on-error:", compile_steps[0])
                self.assertNotIn("--skip-build", compile_steps[0])
                if lane == "build-and-test":
                    # Only the PR scope can narrow the run; main and manual runs leave it empty.
                    self.assertIn("PORTAVOZ_SWIFT_TEST_SCOPE: ${{ needs.scope.outputs.swift_filter }}", compile_steps[0])
                    self.assertNotIn("--filter", compile_steps[0])
                identity = next(step for step in steps if "id: swift_cache_key" in step)
                self.assertIn(f'--lane {lane} --commit "$GITHUB_SHA"', identity)
                restore = next(step for step in steps if "actions/cache/restore@" in step)
                self.assertNotIn("if:", restore)
                self.assertIn("restore-keys: |\n            ${{ steps.swift_cache_key.outputs.graph_prefix }}\n"
                              "            ${{ steps.swift_cache_key.outputs.prefix }}\n", restore)
                self.assertNotIn("lookup-only", restore)
                self.assertIn('SEGMENT_DOWNLOAD_TIMEOUT_MINS: "2"', restore)
                self.assertEqual(job.count("restore-keys:"), 1)
                self.assertNotIn("enableCrossOsArchive", job)
                expected_key = (
                    "${{ steps.swift_cache_key.outputs.graph_prefix }}${{ steps.swift_cache_key.outputs.bucket }}"
                    if lane == "ios-portability"
                    else "${{ steps.swift_cache_key.outputs.key }}"
                )
                self.assertEqual(job.count(f"          path: {expected_path}\n"), 2)
                self.assertEqual(job.count(f"key: {expected_key}"), 2)
                save = next(step for step in steps if "actions/cache/save@" in step)
                self.assertIn("if: steps.swift_cache_size.outputs.save == 'true'", save)
                self.assertNotIn("always()", job)
                self.assertLess(job.index(expected_run), job.index("id: swift_cache_size"))
                self.assertLess(job.index("id: swift_cache_size"), job.index("actions/cache/save@"))
                freshness = next(step for step in steps if 'ci_swift_source_stamps.py restore' in step)
                self.assertIn("if: steps.swift_cache.outputs.cache-matched-key != ''", freshness)
                self.assertLess(job.index('ci_swift_source_stamps.py restore'), job.index(expected_run))
                snapshot = next(step for step in steps if 'ci_swift_source_stamps.py snapshot' in step)
                self.assertIn(MAIN_ONLY, snapshot)
                self.assertLess(job.index(expected_run), job.index('ci_swift_source_stamps.py snapshot'))
                self.assertLess(job.index('ci_swift_source_stamps.py snapshot'), job.index('actions/cache/save@'))

    def test_actual_size_gate_does_not_save_oversize_or_failed_measurements(self):
        for lane in cache.LANES:
            step = self.jobs[lane].split("      - name: Check Swift cache size\n", 1)[1].split("      - name:", 1)[0]
            self.assertIn(MAIN_ONLY, step)
            self.assertIn("run: scripts/check-swift-cache-size.sh", step)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary = root / "du"
            binary.write_text('#!/bin/sh\nprintf "%s\\t.build\\n" "$SIZE"\nexit "$DU_EXIT"\n')
            binary.chmod(0o755)
            for size, status, admitted in ((1, 0, True), (6291456, 0, True), (6291457, 0, False), (1, 1, False)):
                with self.subTest(size=size, status=status):
                    output = root / "output"
                    output.write_text("")
                    env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}",
                               SIZE=str(size), DU_EXIT=str(status), GITHUB_OUTPUT=str(output))
                    result = subprocess.run([str(ROOT / "scripts/check-swift-cache-size.sh")], env=env,
                                            capture_output=True, text=True, timeout=5)
                    self.assertEqual(output.read_text() == "save=true\n", admitted)
                    self.assertEqual(result.returncode == 0, status == 0)
                    self.assertNotIn("build cold", result.stdout)
                    self.assertEqual("::warning title=Swift cache too large::" in result.stdout,
                                     status == 0 and not admitted)
            # Custom path + custom KiB limit (used by ios-portability) and invalid-limit rejection.
            output = root / "output-ios"
            output.write_text("")
            env = dict(os.environ, PATH=f"{root}:{os.environ['PATH']}", SIZE="2097153", DU_EXIT="0", GITHUB_OUTPUT=str(output))
            over = subprocess.run([str(ROOT / "scripts/check-swift-cache-size.sh"), ".build/ios-portability", "2097152"],
                                  env=env, capture_output=True, text=True, timeout=5)
            self.assertEqual(over.returncode, 0)
            self.assertEqual(output.read_text(), "")
            self.assertIn("::warning title=Swift cache too large::", over.stdout)
            bad = subprocess.run([str(ROOT / "scripts/check-swift-cache-size.sh"), ".build", "2G"],
                                 env=env, capture_output=True, text=True, timeout=5)
            self.assertEqual(bad.returncode, 64)

    def test_only_main_pushes_can_produce_a_cache_seed(self):
        for lane in cache.LANES:
            with self.subTest(lane=lane):
                steps = self.jobs[lane].split("      - ")[1:]
                producers = [step for step in steps
                             if "ci_swift_source_stamps.py snapshot" in step or "id: swift_cache_size" in step]
                self.assertEqual(len(producers), 2)
                for step in producers:
                    self.assertIn(MAIN_ONLY, step)
                save = next(step for step in steps if "actions/cache/save@" in step)
                self.assertIn("if: steps.swift_cache_size.outputs.save == 'true'", save)

    def test_rejected_freshness_discards_the_graph_and_builds_cold(self):
        for lane in cache.LANES:
            step = self.jobs[lane].split("      - name: Verify cached source freshness\n", 1)[1].split("      - name:", 1)[0]
            self.assertNotIn("continue-on-error", step)
            shell = textwrap.dedent(step.split("        run: |\n", 1)[1])
            cache_dir = ".build/ios-portability" if lane == "ios-portability" else ".build"
            expected_swift_args = (
                "package --disable-default-traits --only-use-versions-from-resolved-file --scratch-path .build/ios-portability resolve"
                if lane == "ios-portability"
                else "package resolve"
            )
            for status in (0, 1):
                with self.subTest(lane=lane, status=status), tempfile.TemporaryDirectory() as directory:
                    root = Path(directory)
                    binary = root / "bin"
                    binary.mkdir()
                    (binary / "python3").write_text('#!/bin/sh\nexit "$RESTORE_EXIT"\n')
                    (binary / "python3").chmod(0o755)
                    (binary / "swift").write_text(f'#!/bin/sh\n[ "$*" = "{expected_swift_args}" ] || exit 9\nexit 0\n')
                    (binary / "swift").chmod(0o755)
                    (root / cache_dir / "debug").mkdir(parents=True)
                    env = dict(os.environ, PATH=f"{binary}:{os.environ['PATH']}", RESTORE_EXIT=str(status))
                    result = subprocess.run(["bash", "-eo", "pipefail", "-c", shell], cwd=root,
                                            env=env, capture_output=True, text=True, timeout=5)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual((root / cache_dir).exists(), status == 0)
                    self.assertEqual("::warning::" in result.stdout, status != 0)

    def test_a_seed_swiftpm_cannot_resolve_is_discarded_before_the_build(self):
        for lane in cache.LANES:
            step = self.jobs[lane].split("      - name: Verify cached source freshness\n", 1)[1].split("      - name:", 1)[0]
            shell = textwrap.dedent(step.split("        run: |\n", 1)[1])
            cache_dir = ".build/ios-portability" if lane == "ios-portability" else ".build"
            with self.subTest(lane=lane), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                binary = root / "bin"
                binary.mkdir()
                (binary / "python3").write_text("#!/bin/sh\nexit 0\n")
                (binary / "python3").chmod(0o755)
                (binary / "swift").write_text("#!/bin/sh\necho 'Disabled default traits' >&2\nexit 1\n")
                (binary / "swift").chmod(0o755)
                (root / cache_dir / "debug").mkdir(parents=True)
                env = dict(os.environ, PATH=f"{binary}:{os.environ['PATH']}")
                result = subprocess.run(["bash", "-eo", "pipefail", "-c", shell], cwd=root,
                                        env=env, capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse((root / cache_dir).exists())
                self.assertIn("::warning::", result.stdout)

    def test_cache_policy_runs_in_repository_hygiene(self):
        hygiene = (ROOT / "scripts/check-legacy-tooling.sh").read_text()
        self.assertIn("python3 -m unittest Tests.Tooling.test_ci_swift_cache\n", hygiene)
        self.assertIn("python3 -m unittest Tests.Tooling.test_ci_swift_source_stamps\n", hygiene)


if __name__ == "__main__":
    unittest.main()
