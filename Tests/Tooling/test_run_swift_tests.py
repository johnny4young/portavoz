import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
RUNNER = ROOT / "scripts" / "run-swift-tests.sh"


class RunSwiftTestsTests(unittest.TestCase):
    def run_runner(
        self,
        *,
        fixture_mode: str = "real",
        swift_exit_code: int = 0,
        arguments: tuple[str, ...] = (),
        startup_attempts: int = 1500,
        interrupt_after_start: bool = False,
        worker_start_delay: float = 0,
        fork_on_term: bool = False,
        readiness_timeout: float = 10,
        completion_timeout: float = 20,
        workers: str | None = None,
        xctest_exit: int = 0,
        scope: str | None = None,
        swift_output: str = "✔ Test run with 1 test in 1 suite passed after 0.001 seconds.",
    ) -> tuple[subprocess.CompletedProcess[str], dict[str, object] | None, Path]:
        root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, root, True)
        binary = root / "bin"
        binary.mkdir()
        swift_log = root / "swift.json"
        fake_swift = binary / "swift"
        fake_swift.write_text(
            "#!/bin/sh\n"
            "if [ \"$1\" = build ]; then\n"
            "  if [ \"$2\" = --show-bin-path ]; then echo \"$FAKE_PRODUCTS\"; exit 0; fi\n"
            "  echo \"$@\" >> \"$SWIFT_BUILD_LOG\"\n"
            "  exit \"${SWIFT_BUILD_EXIT:-0}\"\n"
            "fi\n"
            "test \"$1\" = test || exit 65\n"
            "shift\n"
            "if [ \"$1\" = list ]; then\n"
            "  printf 'PortavozTests.AlphaTests/testOne\\nPortavozTests.GammaSuite/plain()\\n'\n"
            "  exit 0\n"
            "fi\n"
            "\"$REAL_PYTHON\" - \"$SWIFT_LOG\" \"$@\" <<'PY'\n"
            "import json, os, sys\n"
            "descriptor_path = os.environ.get(\n"
            "    'PORTAVOZ_TEST_WEB_FIXTURE_DESCRIPTOR', '')\n"
            "with open(descriptor_path, encoding='utf-8') as source:\n"
            "    descriptor = json.load(source)\n"
            "os.kill(descriptor['processID'], 0)\n"
            "with open(sys.argv[1], 'w', encoding='utf-8') as destination:\n"
            "    json.dump({\n"
            "        'arguments': sys.argv[2:],\n"
            "        'descriptorPath': descriptor_path,\n"
            "        'descriptor': descriptor,\n"
            "    }, destination)\n"
            "PY\n"
            "printf '%s\\n' \"$SWIFT_OUTPUT\"\n"
            "if [ \"${SWIFT_BLOCK:-false}\" = true ]; then\n"
            "  if [ \"${SWIFT_FORK_ON_TERM:-false}\" = true ]; then\n"
            # The child starts only after the group TERM, so it never receives it.
            "    trap 'late-worker & echo $! > \"$SWIFT_LATE_PID\"; exit 0' TERM\n"
            "    printf \"%s\\n\" \"$$\" > \"$SWIFT_WORKER_PID.tmp\"\n"
            "    mv \"$SWIFT_WORKER_PID.tmp\" \"$SWIFT_WORKER_PID\"\n"
            "    while :; do sleep 1; done\n"
            "  fi\n"
            "  sleep \"$SWIFT_WORKER_START_DELAY\"\n"
            "  trap 'exit 0' TERM INT\n"
            # The worker publishes its own PID only after both shells' traps
            # are installed. Atomic publication excludes an empty PID read.
            "  sh -c 'trap \"exit 0\" TERM INT; "
            "printf \"%s\\n\" \"$$\" > \"$SWIFT_WORKER_PID.tmp\"; "
            "mv \"$SWIFT_WORKER_PID.tmp\" \"$SWIFT_WORKER_PID\"; "
            "while :; do sleep 1; done' &\n"
            "  while :; do sleep 1; done\n"
            "fi\n"
            "exit \"$SWIFT_EXIT_CODE\"\n",
            encoding="utf-8",
        )
        fake_swift.chmod(0o755)
        late_worker = binary / "late-worker"
        late_worker.write_text(
            "#!/bin/sh\ntrap 'exit 0' TERM INT\nwhile :; do sleep 1; done\n",
            encoding="utf-8",
        )
        late_worker.chmod(0o755)
        products = root / "products"
        (products / "PortavozTests.xctest").mkdir(parents=True)
        fake_xcrun = binary / "xcrun"
        fake_xcrun.write_text(
            "#!/bin/sh\n"
            "echo \"$3\" >> \"$XCTEST_LOG\"\n"
            "class=${3##*.}\n"
            "echo \"Test Suite '$class' started at 2026-11-03 00:00:00.000.\"\n"
            "echo \"Test Suite '$class' passed at 2026-11-03 00:00:00.100.\"\n"
            "echo '\t Executed 1 test, with 0 failures (0 unexpected) in 0.1 (0.1) seconds'\n"
            "exit \"${XCTEST_EXIT:-0}\"\n",
            encoding="utf-8",
        )
        fake_xcrun.chmod(0o755)

        if fixture_mode != "real":
            real_node = shutil.which("node")
            if real_node is None:
                raise AssertionError("node is required on PATH")
            fake_node = binary / "node"
            if fixture_mode == "exit":
                body = "echo 'synthetic fixture failure' >&2\nexit 7\n"
            elif fixture_mode == "hang":
                body = (
                    "trap 'exit 0' TERM INT\n"
                    "while :; do sleep 1; done\n"
                )
            else:
                raise ValueError(f"unsupported fixture mode: {fixture_mode}")
            fake_node.write_text(
                "#!/bin/sh\n"
                "case \"$1\" in\n"
                "  *apuntador_web_fixture.mjs)\n"
                + body
                + "    ;;\n"
                "esac\n"
                f"exec \"{real_node}\" \"$@\"\n",
                encoding="utf-8",
            )
            fake_node.chmod(0o755)

        environment = os.environ.copy()
        environment.update(
            {
                "PATH": f"{binary}:{environment['PATH']}",
                "REAL_PYTHON": sys.executable,
                "SWIFT_LOG": str(swift_log),
                "SWIFT_EXIT_CODE": str(swift_exit_code),
                "SWIFT_OUTPUT": swift_output,
                "SWIFT_BLOCK": str(interrupt_after_start).lower(),
                "SWIFT_WORKER_PID": str(root / "worker.pid"),
                "SWIFT_WORKER_START_DELAY": str(worker_start_delay),
                "SWIFT_FORK_ON_TERM": str(fork_on_term).lower(),
                "SWIFT_LATE_PID": str(root / "late.pid"),
                "SWIFT_BUILD_LOG": str(root / "build.log"),
                "XCTEST_LOG": str(root / "xctest.log"),
                "FAKE_PRODUCTS": str(products),
                "TMPDIR": str(root),
                "PORTAVOZ_TEST_WEB_FIXTURE_STARTUP_ATTEMPTS": str(
                    startup_attempts
                ),
                # The runner must replace, never trust, an inherited value.
                "PORTAVOZ_TEST_WEB_FIXTURE_DESCRIPTOR": "/tmp/foreign.json",
            }
        )
        if workers is not None:
            environment["PORTAVOZ_SWIFT_TEST_WORKERS"] = workers
        environment["XCTEST_EXIT"] = str(xctest_exit)
        if scope is not None:
            environment["PORTAVOZ_SWIFT_TEST_SCOPE"] = scope
        command = [str(RUNNER), *arguments]
        with subprocess.Popen(
            command,
            cwd=ROOT,
            env=environment,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            start_new_session=True,
        ) as process:
            try:
                if interrupt_after_start:
                    deadline = time.monotonic() + readiness_timeout
                    worker_ready = False
                    while time.monotonic() < deadline:
                        if swift_log.exists() and self.worker_is_ready(root / "worker.pid"):
                            worker_ready = True
                            break
                        if process.poll() is not None:
                            break
                        time.sleep(0.02)
                    self.assertTrue(worker_ready, "Swift worker did not become ready")
                    process.send_signal(signal.SIGTERM)
                stdout, stderr = process.communicate(
                    timeout=10 if interrupt_after_start else completion_timeout
                )
            finally:
                # Only this helper's new session: a failed assertion or outer
                # timeout must not orphan its shell, fixture or open pipes.
                self.stop_owned_process_group(process)
            result = subprocess.CompletedProcess(
                command,
                process.returncode,
                stdout,
                stderr,
            )
        record = (
            json.loads(swift_log.read_text(encoding="utf-8"))
            if swift_log.exists()
            else None
        )
        return result, record, root

    @staticmethod
    def worker_is_ready(pid_path: Path) -> bool:
        try:
            worker_pid = int(pid_path.read_text(encoding="utf-8"))
            if worker_pid <= 0:
                return False
            os.kill(worker_pid, 0)
        except (FileNotFoundError, ValueError, ProcessLookupError):
            return False
        return True

    @staticmethod
    def stop_owned_process_group(process: subprocess.Popen[str]) -> None:
        # macOS reports EPERM, not ESRCH, when only unreaped members remain.
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            process.communicate(timeout=3)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
            process.communicate(timeout=3)

    def assert_runner_failure_releases_processes(self, error_type, **arguments):
        processes = []
        start_process = subprocess.Popen

        def capture_process(*args, **kwargs):
            process = start_process(*args, **kwargs)
            processes.append(process)
            return process

        with mock.patch.object(subprocess, "Popen", side_effect=capture_process):
            with self.assertRaises(error_type):
                self.run_runner(**arguments)
        self.assertEqual(len(processes), 1)
        process = processes[0]
        self.assertIsNotNone(process.returncode)
        self.assertTrue(process.stdout.closed)
        self.assertTrue(process.stderr.closed)
        self.assert_process_group_released(process.pid)

    def assert_process_group_released(self, group_id: int, timeout: float = 3):
        self.assert_released(os.killpg, group_id, timeout)

    def assert_released(self, probe, process_id: int, timeout: float = 3):
        deadline = time.monotonic() + timeout
        while True:
            try:
                probe(process_id, 0)
            except ProcessLookupError:
                return
            except PermissionError:
                # macOS reports EPERM while an exited member awaits reaping.
                pass
            self.assertLess(time.monotonic(), deadline, f"process {process_id} was not released")
            time.sleep(0.02)

    def assert_fixture_was_cleaned(self, record: dict[str, object], root: Path):
        descriptor = record["descriptor"]
        self.assertIsInstance(descriptor, dict)
        process_id = descriptor["processID"]
        self.assertIsInstance(process_id, int)
        with self.assertRaises(ProcessLookupError):
            os.kill(process_id, 0)
        self.assertFalse(Path(record["descriptorPath"]).exists())
        self.assertEqual(list(root.glob("portavoz-swift-tests.*")), [])

    def test_runs_swift_with_one_live_canonical_external_fixture(self):
        result, record, root = self.run_runner(
            arguments=("--filter", "AskWebFixtureIntegrationTests")
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNotNone(record)
        # A targeted run keeps plain swift test semantics.
        self.assertEqual(record["arguments"], ["--filter", "AskWebFixtureIntegrationTests"])
        self.assertFalse((root / "xctest.log").exists())
        descriptor = record["descriptor"]
        self.assertEqual(descriptor["schemaVersion"], 1)
        self.assertEqual(descriptor["generation"], "public-local-v1")
        self.assertEqual(
            descriptor["fixtureChecksum"],
            "97a560b3049bd0d2e0b41fc2e8f7664272f7d20fcf4771b6ec7940295822fd26",
        )
        self.assertTrue(descriptor["baseURL"].startswith("http://127.0.0.1:"))
        self.assertNotEqual(record["descriptorPath"], "/tmp/foreign.json")
        self.assert_fixture_was_cleaned(record, root)

    def test_preserves_swift_failure_and_still_cleans_the_fixture(self):
        result, record, root = self.run_runner(swift_exit_code=73)

        self.assertEqual(result.returncode, 73, result.stderr)
        self.assertIsNotNone(record)
        self.assert_fixture_was_cleaned(record, root)

    def test_fixture_child_failure_stops_before_swift(self):
        result, record, root = self.run_runner(fixture_mode="exit")

        self.assertEqual(result.returncode, 2)
        self.assertIsNone(record)
        self.assertIn(
            "Deterministic Apuntador Web fixture did not start",
            result.stderr,
        )
        self.assertIn("synthetic fixture failure", result.stderr)
        self.assertEqual(list(root.glob("portavoz-swift-tests.*")), [])

    def test_fixture_timeout_is_bounded_and_stops_before_swift(self):
        result, record, root = self.run_runner(
            fixture_mode="hang",
            startup_attempts=2,
        )

        self.assertEqual(result.returncode, 2)
        self.assertIsNone(record)
        self.assertIn(
            "Deterministic Apuntador Web fixture did not start",
            result.stderr,
        )
        self.assertEqual(list(root.glob("portavoz-swift-tests.*")), [])

    def test_interrupt_stops_swift_fixture_and_scratch_state(self):
        for worker_start_delay in (0, 0.5):
            with self.subTest(worker_start_delay=worker_start_delay):
                result, record, root = self.run_runner(
                    interrupt_after_start=True,
                    worker_start_delay=worker_start_delay,
                )

                self.assertEqual(result.returncode, 143, result.stderr)
                self.assertIsNotNone(record)
                self.assert_fixture_was_cleaned(record, root)
                # A parallel worker shares the swift test process group and stops with it.
                with self.assertRaises(ProcessLookupError):
                    os.kill(int((root / "worker.pid").read_text()), 0)

    def test_interrupt_stops_a_child_forked_after_the_group_signal(self):
        result, record, root = self.run_runner(interrupt_after_start=True, fork_on_term=True)
        finished = time.time()

        self.assertEqual(result.returncode, 143, result.stderr)
        self.assert_fixture_was_cleaned(record, root)
        late_pid = root / "late.pid"
        self.assert_released(os.kill, int(late_pid.read_text()))
        # Re-signalled well before the KILL fallback, which an outer 3 s budget would preempt.
        self.assertLess(finished - late_pid.stat().st_mtime, 3)

    def test_invalid_startup_budget_fails_before_starting_children(self):
        result, record, root = self.run_runner(startup_attempts=0)

        self.assertEqual(result.returncode, 64)
        self.assertIsNone(record)
        self.assertIn("must be within 1...1500", result.stderr)
        self.assertEqual(list(root.glob("portavoz-swift-tests.*")), [])

    def test_worker_count_is_bounded_and_forwarded(self):
        for invalid in ("0", "33", "four"):
            with self.subTest(workers=invalid):
                result, record, root = self.run_runner(workers=invalid)
                self.assertEqual(result.returncode, 64)
                self.assertIsNone(record)
                self.assertIn("PORTAVOZ_SWIFT_TEST_WORKERS", result.stderr)
        result, record, _ = self.run_runner(workers="6")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNotNone(record)

    def test_default_workers_uses_three_on_ci_and_scales_locally(self):
        def probe_workers(ci_value: str | None, fake_ncpu: str) -> str:
            with tempfile.TemporaryDirectory() as tmp:
                bin_dir = Path(tmp) / "bin"
                bin_dir.mkdir()
                sysctl = bin_dir / "sysctl"
                sysctl.write_text(f"#!/bin/sh\necho {fake_ncpu}\n", encoding="utf-8")
                sysctl.chmod(0o755)
                fn_source = "\n".join(
                    RUNNER.read_text(encoding="utf-8")
                    .split("default_workers() {", 1)[1]
                    .split("\n}\n", 1)[0]
                    .splitlines()
                )
                script = f"default_workers() {{\n{fn_source}\n}}\ndefault_workers\n"
                env = {k: v for k, v in os.environ.items() if k not in ("CI", "PORTAVOZ_SWIFT_TEST_WORKERS")}
                env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
                if ci_value is not None:
                    env["CI"] = ci_value
                out = subprocess.check_output(["bash", "-c", script], env=env, text=True, timeout=5)
                return out.strip()

        self.assertEqual(probe_workers("true", "14"), "3")
        self.assertEqual(probe_workers("false", "14"), "8")
        self.assertEqual(probe_workers(None, "14"), "8")
        self.assertEqual(probe_workers(None, "7"), "5")
        self.assertEqual(probe_workers(None, "4"), "3")

    def test_complete_run_builds_pools_xctest_classes_then_runs_swift_testing(self):
        result, record, root = self.run_runner(arguments=("-Xswiftc", "-warnings-as-errors"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((root / "build.log").read_text().split(), ["build", "--build-tests", "-Xswiftc", "-warnings-as-errors"])
        self.assertEqual((root / "xctest.log").read_text().split(), ["PortavozTests.AlphaTests"])
        self.assertIn("XCTest classes: 1; cases: 1 of 1 listed", result.stdout)
        self.assertEqual(record["arguments"],
                         ["--skip-build", "-Xswiftc", "-warnings-as-errors", "--filter", "^(PortavozTests\\.GammaSuite)/"])

    def test_the_batch_seed_and_nightly_switch_reach_the_pool(self):
        with mock.patch.dict(os.environ, {"PORTAVOZ_XCTEST_BATCH_SEED": "7",
                                          "PORTAVOZ_SWIFT_INCLUDE_NIGHTLY_ONLY": "1"}):
            result, _, _ = self.run_runner()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("XCTest batches: 1, seed 7;", result.stdout)

    def test_a_scope_pools_only_the_matching_listed_tests(self):
        result, record, root = self.run_runner(scope=r"^PortavozTests\.(AlphaTests)/")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((root / "xctest.log").read_text().split(), ["PortavozTests.AlphaTests"])
        self.assertIsNone(record, "no Swift Testing suite is in scope")
        result, record, _ = self.run_runner(scope=r"^PortavozTests\.(MissingTests)/")
        self.assertEqual(result.returncode, 2)
        self.assertIn("matched no listed test", result.stderr)

    def test_a_failing_xctest_class_fails_the_launcher_after_swift_testing_runs(self):
        result, record, root = self.run_runner(xctest_exit=1)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIsNotNone(record)
        self.assertIn("FAILED XCTest class: PortavozTests.AlphaTests", result.stdout)

    def test_a_swift_testing_filter_that_runs_nothing_fails_the_launcher(self):
        for output in (
            "warning: No matching test cases were run",
            "",
            "✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.",
        ):
            with self.subTest(output=output):
                result, record, _ = self.run_runner(swift_output=output)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIsNotNone(record)
                self.assertIn("Swift Testing ran no tests", result.stderr)

    def test_a_passing_summary_wins_over_the_xctest_side_warning(self):
        result, _, _ = self.run_runner(
            swift_output="warning: No matching test cases were run\n"
            "✔ Test run with 116 tests in 12 suites passed after 1.0 seconds."
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_an_interrupted_swift_testing_run_still_shows_its_output(self):
        marker = "◇ Test lastStarted() started."
        result, _, _ = self.run_runner(
            interrupt_after_start=True, swift_output=marker
        )
        self.assertEqual(result.returncode, 143, result.stderr)
        self.assertIn(marker, result.stdout)

    def test_a_failing_swift_testing_run_keeps_its_own_exit_status(self):
        result, _, _ = self.run_runner(
            swift_exit_code=1,
            swift_output="✘ Test run with 1 test in 1 suite failed after 0.001 seconds with 1 issue.",
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertNotIn("ran no tests", result.stderr)

    def test_failed_readiness_assertion_releases_processes_and_pipes(self):
        self.assert_runner_failure_releases_processes(
            AssertionError,
            fixture_mode="hang",
            interrupt_after_start=True,
            readiness_timeout=0.1,
        )

    def test_delayed_worker_readiness_timeout_releases_processes_and_pipes(self):
        self.assert_runner_failure_releases_processes(
            AssertionError,
            interrupt_after_start=True,
            worker_start_delay=0.5,
            readiness_timeout=0.1,
        )

    def test_outer_timeout_releases_processes_and_pipes(self):
        self.assert_runner_failure_releases_processes(
            subprocess.TimeoutExpired,
            fixture_mode="hang",
            completion_timeout=0.1,
        )


if __name__ == "__main__":
    unittest.main()
