"""The installed payload must be readable and complete for the installing user.

A staged resource bundle that keeps its build-time owner-only modes, or that
lands outside `Contents/Resources`, passes signing, notarization and Gatekeeper
and then ends the app at first use on every Mac except the one that built it.
"""

from pathlib import Path
import os
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
MAKE_APP = (ROOT / "scripts/make-app.sh").read_text(encoding="utf-8")
VERIFY = (ROOT / "scripts/verify-distribution.sh").read_text(encoding="utf-8")
PAYLOAD = ROOT / "scripts/verify-app-payload.sh"
VALID_METALLIB = b"MTLB\x00\x00\x00\x00" + b"".join(
    f"\x00{kernel}\x00".encode("ascii")
    for kernel in (
        "gated_delta_fused_chunk_float_128_8",
        "seq_gated_delta_float_128_1",
        "sdpa_vector_float_64",
        "steel_attention_float16_bq32",
        "rmsfloat32",
    )
)


FAKE_OTOOL = """#!/bin/sh
case "$(basename "$2")" in
  portavoz-app)
    case "$1" in
      -hv) echo "MH_MAGIC_64 ARM64 ALL 0x00 EXECUTE" ;;
      -L) printf '%s:\\n\\t@rpath/libswiftCompatibilitySpan.dylib (compatibility version 0.0.0)\\n' "$2" ;;
      -l) printf '          cmd LC_RPATH\\n         path @executable_path/../Frameworks (offset 12)\\n' ;;
    esac ;;
  libswift*.dylib) [ "$1" = -hv ] && echo "MH_MAGIC_64 ARM64 E USR00 DYLIB" ;;
  *) echo "$2: is not an object file" ;;
esac
"""


def make_app(
    root: Path,
    *,
    resolved: str | None,
    loadable: bool = True,
    font_registered: bool = True,
    mode: int = 0o755,
    nested_layout: bool = False,
    cli_link: str | None = "../MacOS/portavoz-app",
    mcp_answers: bool = True,
    mlx_metallib: bytes | None = VALID_METALLIB,
    embeds_span: bool = True,
) -> Path:
    """A synthetic app whose binary reports what a real one would report.

    ``nested_layout`` stages the model under ``Contents/Resources`` the way
    Xcode 27's Swift Build lays out a resource bundle; the default is the
    flat layout Xcode 26's SwiftPM produces.
    """
    app = root / "Portavoz.app"
    staged = app / "Contents/Resources/Portavoz_IntelligenceKit.bundle"
    model_home = staged / "Contents/Resources" if nested_layout else staged
    (model_home / "PortavozLiveQuestionClassifier.mlmodelc").mkdir(parents=True)
    (staged / "Info.plist").write_text("", encoding="utf-8")
    if mlx_metallib is not None:
        mlx_bundle = app / "Contents/Resources/mlx-swift_Cmlx.bundle"
        mlx_home = mlx_bundle / "Contents/Resources" if nested_layout else mlx_bundle
        mlx_home.mkdir(parents=True, exist_ok=True)
        (mlx_home / "default.metallib").write_bytes(mlx_metallib)
    binary = app / "Contents/MacOS/portavoz-app"
    binary.parent.mkdir(parents=True)
    reported = staged if resolved is None else Path(resolved)
    mcp_reply = '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"portavoz"}}}' if mcp_answers else ""
    binary.write_text(
        "#!/bin/bash\n"
        f"if [ \"$1\" = mcp ] && [ \"$2\" = --db ] && [ \"$3\" = :memory: ]; then cat >/dev/null; printf '%s\\n' '{mcp_reply}'; exit 0; fi\n"
        "if [ \"$1\" = mcp ]; then cat >/dev/null; exit 1; fi\n"
        f'printf "classifierBundle={reported}\\nclassifierLoadable={str(loadable).lower()}'
        f'\\ndisplayFontRegistered={str(font_registered).lower()}\\n"\n'
        f"exit {0 if loadable else 1}\n",
        encoding="utf-8",
    )
    if embeds_span:
        frameworks = app / "Contents/Frameworks"
        frameworks.mkdir(parents=True)
        (frameworks / "libswiftCompatibilitySpan.dylib").write_text("dylib", encoding="utf-8")
    if cli_link is not None:
        helpers = app / "Contents/Helpers"
        helpers.mkdir(parents=True)
        (helpers / "portavoz-cli").symlink_to(cli_link)
    # Match packaging's readable payload, not the caller's creation mask.
    # The enclosing temporary directory remains private; an intentionally bad
    # bundle mode is applied only after constructing the valid baseline.
    for entry in [app, *app.rglob("*")]:
        if entry.is_symlink():
            # macOS checks a link's own mode; Linux ignores it and has no lchmod.
            if os.chmod in os.supports_follow_symlinks:
                entry.chmod(0o755, follow_symlinks=False)
            continue
        entry.chmod(0o755 if entry.is_dir() or entry == binary else 0o644)
    staged.chmod(mode)
    return app


class AppPayloadPermissionTests(unittest.TestCase):
    def test_packaging_normalises_modes_before_it_signs(self):
        normalise = MAKE_APP.index('chmod -R u+rwX,go+rX,go-w "$APP"')
        self.assertLess(
            normalise,
            MAKE_APP.index("codesign "),
            "the signature must cover the corrected modes",
        )
        self.assertLess(
            MAKE_APP.index('cp -R "$QUESTION_BUNDLE" "$APP/Contents/Resources/"'),
            normalise,
            "resources are staged before they are normalised",
        )

    def test_distribution_verification_runs_the_payload_gate_on_a_trusted_copy(self):
        self.assertIn('scripts/verify-app-payload.sh "$APP_COPY"', VERIFY)
        gate = VERIFY.index("verify-app-payload.sh")
        for trust in ("codesign --verify --deep --strict", "xcrun stapler validate", "spctl -a -vvv -t exec"):
            self.assertLess(
                VERIFY.index(trust),
                gate,
                "the extracted app runs only after its signature, ticket and Gatekeeper verdict passed",
            )
        self.assertLess(
            gate,
            VERIFY.index("record-distribution"),
            "no receipt is written for a payload the installing user cannot use",
        )

    def test_packaging_links_the_command_line_tool_before_it_signs(self):
        link = MAKE_APP.index('ln -s ../MacOS/portavoz-app "$APP/Contents/Helpers/portavoz-cli"')
        link_mode = MAKE_APP.index('chmod -h 755 "$APP/Contents/Helpers/portavoz-cli"')
        self.assertLess(link, link_mode)
        self.assertLess(link_mode, MAKE_APP.index("codesign "), "links keep their own mode under a strict umask")

    def test_payload_gate_requires_a_command_line_tool_that_answers_mcp(self):
        for options, accepted in [
            ({}, True),
            ({"cli_link": None}, False),
            ({"cli_link": "/usr/bin/true"}, False),
            ({"mcp_answers": False}, False),
        ]:
            with self.subTest(options=options), tempfile.TemporaryDirectory() as directory:
                result = self.run_payload_gate(make_app(Path(directory), resolved=None, **options))
                self.assertEqual(result.returncode == 0, accepted, result.stderr)

    def run_payload_gate(self, app: Path) -> subprocess.CompletedProcess:
        # The synthetic executable is a script; otool reports it as the real
        # Mach-O would, loading the Span back-deployment library through @rpath.
        fake_bin = app.parent / "fake-bin"
        fake_bin.mkdir(exist_ok=True)
        otool = fake_bin / "otool"
        otool.write_text(FAKE_OTOOL, encoding="utf-8")
        otool.chmod(0o755)
        env = {**os.environ, "PATH": f"{fake_bin}:{os.environ['PATH']}"}
        return subprocess.run(
            [str(PAYLOAD), str(app)], capture_output=True, text=True, check=False, env=env
        )

    def test_payload_gate_requires_the_embedded_swift_back_deployment_library(self):
        with tempfile.TemporaryDirectory() as directory:
            app = make_app(Path(directory), resolved=None, embeds_span=False)
            completed = self.run_payload_gate(app)
            self.assertEqual(completed.returncode, 65)
            self.assertIn("does not embed libswiftCompatibilitySpan.dylib", completed.stderr)

    def test_payload_gate_accepts_an_app_that_resolves_inside_itself(self):
        with tempfile.TemporaryDirectory() as directory:
            app = make_app(Path(directory), resolved=None)
            completed = self.run_payload_gate(app)
            self.assertEqual(completed.returncode, 0, completed.stderr)

    def test_payload_gate_fixture_is_independent_of_creation_mask(self):
        for mask in (0o077, 0o027, 0o022):
            previous = os.umask(mask)
            try:
                for nested in (False, True):
                    with self.subTest(mask=oct(mask), nested=nested):
                        with tempfile.TemporaryDirectory() as directory:
                            root = Path(directory)
                            app = make_app(root, resolved=None, nested_layout=nested)
                            completed = self.run_payload_gate(app)
                            self.assertEqual(completed.returncode, 0, completed.stderr)
                            self.assertEqual(root.stat().st_mode & 0o777, 0o700)
                            staged = app / "Contents/Resources/Portavoz_IntelligenceKit.bundle"
                            staged.chmod(0o700)
                            rejected = self.run_payload_gate(app)
                            self.assertEqual(rejected.returncode, 65)
                            self.assertIn("cannot read", rejected.stderr)
            finally:
                os.umask(previous)

    def test_payload_gate_accepts_the_nested_resource_layout(self):
        with tempfile.TemporaryDirectory() as directory:
            app = make_app(Path(directory), resolved=None, nested_layout=True)
            completed = self.run_payload_gate(app)
            self.assertEqual(completed.returncode, 0, completed.stderr)

    def test_packaging_accepts_either_classifier_layout(self):
        self.assertIn(
            '"$QUESTION_BUNDLE/Contents/Resources/PortavozLiveQuestionClassifier.mlmodelc"',
            MAKE_APP,
        )

    def test_payload_gate_rejects_an_unreadable_staged_bundle(self):
        with tempfile.TemporaryDirectory() as directory:
            app = make_app(Path(directory), resolved=None, mode=0o700)
            completed = self.run_payload_gate(app)
            self.assertEqual(completed.returncode, 65)
            self.assertIn("cannot read", completed.stderr)

    def test_payload_gate_rejects_a_missing_classifier(self):
        with tempfile.TemporaryDirectory() as directory:
            app = make_app(Path(directory), resolved=None)
            (app / "Contents/Resources/Portavoz_IntelligenceKit.bundle"
             / "PortavozLiveQuestionClassifier.mlmodelc").rmdir()
            completed = self.run_payload_gate(app)
            self.assertEqual(completed.returncode, 65)
            self.assertIn("staged Apuntador question classifier", completed.stderr)

    def test_payload_gate_rejects_resolution_from_the_build_machine(self):
        with tempfile.TemporaryDirectory() as directory:
            build_path = Path(directory) / ".build/release/Portavoz_IntelligenceKit.bundle"
            build_path.mkdir(parents=True)
            app = make_app(Path(directory), resolved=str(build_path))
            completed = self.run_payload_gate(app)
            self.assertEqual(completed.returncode, 65)
            self.assertIn("outside its own payload", completed.stderr)

    def test_payload_gate_rejects_a_bundle_whose_model_cannot_load(self):
        with tempfile.TemporaryDirectory() as directory:
            app = make_app(Path(directory), resolved=None, loadable=False)
            completed = self.run_payload_gate(app)
            self.assertEqual(completed.returncode, 65)
            self.assertIn("could not resolve its bundled assets", completed.stderr)

    def test_payload_gate_rejects_an_app_without_its_display_font(self):
        with tempfile.TemporaryDirectory() as directory:
            app = make_app(Path(directory), resolved=None, font_registered=False)
            completed = self.run_payload_gate(app)
            self.assertEqual(completed.returncode, 65)
            self.assertIn("display font", completed.stderr)

    def test_payload_gate_requires_a_valid_mlx_metallib(self):
        for mlx_metallib, detail in [
            (None, "MLX metallib"),
            (b"MTLB\x00\x00\x00\x00\x00rmsfloat32\x00", "lacks the MLX kernels"),
        ]:
            with self.subTest(detail=detail), tempfile.TemporaryDirectory() as directory:
                app = make_app(Path(directory), resolved=None, mlx_metallib=mlx_metallib)
                completed = self.run_payload_gate(app)
                self.assertEqual(completed.returncode, 65, completed.stderr)
                self.assertIn(detail, completed.stderr)

    def test_packaging_stages_the_display_font_with_its_licence(self):
        self.assertIn('cp -R Resources/Fonts/Fraunces "$APP/Contents/Resources/"', MAKE_APP)
        self.assertIn("Resources/Fonts/Fraunces/OFL.txt", MAKE_APP)

    def test_module_resources_resolve_without_the_trapping_accessor(self):
        sources = list((ROOT / "Sources").rglob("*.swift"))
        offenders = [
            path.relative_to(ROOT)
            for path in sources
            if re.search(r"\bBundle\.module\b", path.read_text(encoding="utf-8"))
            and path.name != "IntelligenceResourceBundle.swift"
        ]
        self.assertEqual(offenders, [], "the generated accessor traps instead of degrading")
        resolver = (ROOT / "Sources/IntelligenceKit/IntelligenceResourceBundle.swift").read_text(
            encoding="utf-8"
        )
        self.assertLess(
            resolver.index("mainResources"),
            resolver.index("moduleContainer"),
            "the packaged staging location is searched before the build directory",
        )

    def test_packaging_signs_sparkle_helpers_fail_fast_in_order(self):
        stripped = [line.strip() for line in MAKE_APP.splitlines()]
        helper_relpaths = [
            "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc",
            "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app",
        ]
        framework_relpath = "Contents/Frameworks/Sparkle.framework"
        expected_helpers = [
            f'codesign "${{SIGN_FLAGS[@]}}" --sign "$SIGN_ID" "$APP/{relpath}"'
            for relpath in helper_relpaths
        ]
        expected_framework = (
            f'codesign "${{SIGN_FLAGS[@]}}" --sign "$SIGN_ID" "$APP/{framework_relpath}"'
        )
        for line in stripped:
            if line.startswith("codesign ") and "Sparkle.framework" in line:
                self.assertNotIn("||", line, f"Sparkle codesign must not swallow failure: {line}")
                self.assertNotIn("2>/dev/null", line, f"Sparkle codesign must not hide stderr: {line}")
        for expected in expected_helpers:
            self.assertIn(expected, stripped)
        self.assertIn(expected_framework, stripped)

        normalise_idx = stripped.index('chmod -R u+rwX,go+rX,go-w "$APP"')
        helper_indices = [stripped.index(line) for line in expected_helpers]
        framework_idx = stripped.index(expected_framework)
        outer_idx = stripped.index('codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_ID" \\')
        self.assertLess(normalise_idx, helper_indices[0])
        self.assertEqual(helper_indices, sorted(helper_indices))
        self.assertLess(helper_indices[-1], framework_idx)
        self.assertLess(framework_idx, outer_idx)

        snippet = "\n".join(stripped[helper_indices[0] : framework_idx + 1])

        def run_signing_snippet(fail_target=None):
            with tempfile.TemporaryDirectory() as directory:
                tmp = Path(directory)
                fake_bin = tmp / "bin"
                fake_bin.mkdir()
                log = tmp / "signed.log"
                fake_codesign = fake_bin / "codesign"
                fake_codesign.write_text(
                    "#!/bin/bash\n"
                    'target="${@: -1}"\n'
                    f'printf "%s\\n" "$target" >> "{log}"\n'
                    'if [[ -n "${FAIL_TARGET:-}" && "$target" == "$FAIL_TARGET" ]]; then\n'
                    '  echo "forced signing failure: $target" >&2\n'
                    "  exit 1\n"
                    "fi\n",
                    encoding="utf-8",
                )
                fake_codesign.chmod(0o755)
                app = tmp / "Portavoz.app"
                env = os.environ.copy()
                env["PATH"] = f"{fake_bin}:{env['PATH']}"
                env["FAIL_TARGET"] = str(app / fail_target) if fail_target else ""
                script = (
                    "set -euo pipefail\n"
                    'SIGN_FLAGS=(--force --options runtime)\n'
                    'SIGN_ID="-"\n'
                    f'APP="{app}"\n'
                    f"{snippet}\n"
                )
                completed = subprocess.run(
                    ["bash", "-c", script],
                    env=env,
                    capture_output=True,
                    text=True,
                )
                signed = log.read_text(encoding="utf-8").splitlines() if log.exists() else []
                return completed, app, signed

        for relpath in helper_relpaths:
            with self.subTest(failing_helper=relpath):
                completed, app, signed = run_signing_snippet(fail_target=relpath)
                self.assertNotEqual(completed.returncode, 0, "helper signing failure must stop the build")
                self.assertNotIn(
                    str(app / framework_relpath),
                    signed,
                    "Sparkle.framework must not be signed after a helper signing failure",
                )

        with self.subTest(all_helpers_succeed=True):
            completed, app, signed = run_signing_snippet()
            self.assertEqual(completed.returncode, 0, completed.stderr)
            self.assertEqual(
                signed,
                [str(app / relpath) for relpath in [*helper_relpaths, framework_relpath]],
            )


if __name__ == "__main__":
    unittest.main()
