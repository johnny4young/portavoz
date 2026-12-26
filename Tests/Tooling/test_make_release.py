import base64
import json
import os
import shlex
import shutil
import subprocess
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path


REPOSITORY = Path(__file__).resolve().parents[2]
SCRIPT = REPOSITORY / "scripts" / "make-release.sh"
LEGACY_SUB_CA_NOT_AFTER = datetime(2027, 2, 1, 22, 12, 15, tzinfo=timezone.utc)


class MakeReleaseTests(unittest.TestCase):
    version = "1.0.0"
    build = "202608300001"
    commit = "a" * 40

    def test_missing_appcast_signer_fails_before_build(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            missing_signer = repository / "tools" / "missing-generate-appcast"

            result = self.run_release(repository, missing_signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("generate_appcast", result.stderr)
            self.assertFalse((repository / "build-called").exists())

    def test_stale_generate_appcast_fails_before_build(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            stale_signer = repository / "tools" / "generate_appcast"
            self.write_executable(stale_signer, "#!/bin/bash\nexit 0\n")

            result = self.run_release(repository, stale_signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("sparkle:bundleIdentifier", result.stderr)
            self.assertFalse((repository / "build-called").exists())

    def test_signer_from_another_sparkle_release_fails_before_the_dmg(self):
        for case, pinned in (("other version", "#!/bin/bash\n# sparkle:bundleIdentifier newer\n"), ("missing", None)):
            with self.subTest(case), tempfile.TemporaryDirectory() as directory:
                repository = self.make_repository(Path(directory))
                signer = self.make_signer(repository)
                pinned_step = ""
                if pinned is not None:
                    self.write_executable(repository / "pinned-signer", pinned)
                    pinned_step = (
                        "mkdir -p .build/artifacts/sparkle/Sparkle/bin\n"
                        "cp pinned-signer .build/artifacts/sparkle/Sparkle/bin/generate_appcast\n")
                self.write_executable(
                    repository / "scripts" / "make-app.sh",
                    f"#!/bin/bash\nset -euo pipefail\ntouch build-called\n{pinned_step}")

                result = self.run_release(repository, signer)

                self.assertNotEqual(result.returncode, 0)
                self.assertIn("is not the generate_appcast of the pinned Sparkle", result.stderr)
                self.assertTrue((repository / "build-called").exists())
                self.assertFalse((repository / "signer-arguments").exists())
                self.assertFalse((repository / "dist" / "release").exists())

    def test_unusable_sparkle_public_key_fails_before_build(self):
        truncated = base64.b64encode(b"k" * 31).decode() + "\n"
        for case, contents in (("missing", None), ("empty", "   \n"), ("truncated", truncated)):
            with self.subTest(case), tempfile.TemporaryDirectory() as directory:
                repository = self.make_repository(Path(directory))
                key_path = repository / "assets" / "sparkle-public-key"
                if contents is None:
                    key_path.unlink()
                else:
                    key_path.write_text(contents, encoding="utf-8")

                result = self.run_release(repository, self.make_signer(repository))

                self.assertNotEqual(result.returncode, 0)
                self.assertIn("sparkle-public-key", result.stderr)
                self.assertFalse((repository / "build-called").exists())

    def test_missing_polar_pin_fails_before_build(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            for pin in ("ORGANIZATION_ID", "BENEFIT_ID", "CHECKOUT_URL"):
                name = f"PORTAVOZ_POLAR_{pin}"
                with self.subTest(name):
                    result = self.run_release(repository, self.make_signer(repository), {name: ""})

                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(name, result.stderr)
                    self.assertFalse((repository / "build-called").exists())

    def test_successful_signer_without_appcast_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = repository / "tools" / "generate_appcast"
            self.write_executable(signer, "#!/bin/bash\n# sparkle:bundleIdentifier\nexit 0\n")

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("release appcast not found", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)
            self.assertFalse((repository / "dist" / "release" / "portavoz.rb").exists())

    def test_symlinked_appcast_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, symlink_appcast=True)

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("must not be a symbolic link", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)
            self.assertFalse((repository / "dist" / "release" / "portavoz.rb").exists())

    def test_malformed_signature_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, signature="not-base64")

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("malformed EdDSA signature", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_wrong_appcast_identity_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, version="0.9.9")

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("version/build does not match", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_wrong_appcast_build_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, build="202608299999")

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("version/build does not match", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_appcast_without_bundle_identifier_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, include_bundle_identifier=False)

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("bundleIdentifier", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_appcast_with_wrong_bundle_identifier_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, bundle_identifier="com.other.app")

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("bundleIdentifier", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_unsigned_feed_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, sign_feed=False)

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("sparkle-signatures", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_wrong_public_key_feed_signature_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            wrong_key_path = Path(directory) / "other-private-key.pem"
            self.generate_keypair(repository / "tools" / "node", wrong_key_path)
            signer = self.make_signer(repository, private_key_path=wrong_key_path)

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("signature verification failed", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_wrong_enclosure_url_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(
                repository,
                url="https://example.invalid/Portavoz-1.0.0.dmg",
            )

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("enclosure URL does not match", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_wrong_enclosure_length_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, length=4)

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("enclosure length does not match", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_appcast_offering_older_macos_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, minimum_system="14.4")

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("must require macOS 15.0 or newer", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_a_version_missing_from_the_changelog_fails_before_build(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            (repository / "CHANGELOG.md").write_text("## 0.9.0 — May 1, 2026\n\n- Older\n", encoding="utf-8")

            result = self.run_release(repository, self.make_signer(repository))

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("no section for 1.0.0", result.stderr)
            self.assertFalse((repository / "build-called").exists())

    def test_appcast_without_the_embedded_notes_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, description="")

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("does not embed the release notes", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_appcast_with_other_notes_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, description="<description>Older notes</description>")

            result = self.run_release(repository, signer)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("does not embed the release notes", result.stderr)
            self.assertNotIn("Release 1.0.0 ready", result.stdout)

    def test_unreadable_notes_fail_with_an_error_line(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository, corrupts_notes=True)

            result = self.run_release(repository, signer)

            self.assertEqual(result.returncode, 64)
            self.assertIn("error: release notes cannot be read", result.stderr)
            self.assertNotIn("Traceback", result.stderr)

    def test_the_signer_is_asked_to_embed_the_notes_beside_the_archive(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))

            result = self.run_release(repository, self.make_signer(repository))

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("--embed-release-notes", (repository / "signer-arguments").read_text(encoding="utf-8"))
            notes = repository / "dist" / "release" / "Portavoz-1.0.0.html"
            self.assertIn("<strong>Fixes</strong>", notes.read_text(encoding="utf-8"))

    def test_exact_signed_appcast_allows_release_completion(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            signer = self.make_signer(repository)

            result = self.run_release(repository, signer)

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Verified signed release appcast", result.stdout)
            self.assertIn("Release 1.0.0 ready", result.stdout)
            cask = repository / "dist" / "release" / "portavoz.rb"
            self.assertTrue(cask.is_file())
            self.assertTrue(cask.read_text(encoding="utf-8").startswith('cask "portavoz" do\n  version "1.0.0"'))

    def test_the_dsym_is_kept_outside_the_folder_the_signer_scans(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))

            result = self.run_release(repository, self.make_signer(repository))

            self.assertEqual(result.returncode, 0, result.stderr)
            kept = repository / "dist" / "dsym" / f"Portavoz-{self.version}-{self.build}.app.dSYM"
            self.assertEqual((kept / "Contents" / "Info.plist").read_text(encoding="utf-8"), "symbols")
            self.assertIn(f"Crash symbols: dist/dsym/{kept.name}", result.stdout)
            self.assertEqual(list((repository / "dist" / "release").rglob("*.dSYM")), [])

    def test_expired_signing_certificate_fails_before_build(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            sha1 = self.make_security_stub(repository, cert_kind="g2", expired=True)

            result = self.run_release(repository, self.make_signer(repository), {"PORTAVOZ_SIGN_IDENTITY": sha1})

            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("expired on", result.stderr)
            self.assertFalse((repository / "build-called").exists())

    def test_legacy_sub_ca_signing_certificate_fails_before_build(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            sha1 = self.make_security_stub(repository, cert_kind="legacy")

            result = self.run_release(repository, self.make_signer(repository), {"PORTAVOZ_SIGN_IDENTITY": sha1})

            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("OU=Apple Certification Authority", result.stderr)
            self.assertIn("OU=G2", result.stderr)
            self.assertFalse((repository / "build-called").exists())

    def test_legacy_sub_ca_override_allows_unexpired_legacy_cert_with_warning(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            sha1 = self.make_security_stub(repository, cert_kind="legacy")

            result = self.run_release(
                repository,
                self.make_signer(repository),
                {"PORTAVOZ_SIGN_IDENTITY": sha1, "PORTAVOZ_ALLOW_LEGACY_SUB_CA": "1"},
            )

            if datetime.now(timezone.utc) < LEGACY_SUB_CA_NOT_AFTER:
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("legacy Developer ID Sub-CA", result.stderr)
                self.assertTrue((repository / "build-called").exists())
            else:
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("2027-02-01T22:12:15.000Z", result.stderr)
                self.assertFalse((repository / "build-called").exists())

        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            sha1 = self.make_security_stub(repository, cert_kind="legacy", expired=True)

            result = self.run_release(
                repository,
                self.make_signer(repository),
                {"PORTAVOZ_SIGN_IDENTITY": sha1, "PORTAVOZ_ALLOW_LEGACY_SUB_CA": "1"},
            )

            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("expired on", result.stderr)
            self.assertFalse((repository / "build-called").exists())

    def test_valid_g2_signing_certificate_expiring_soon_warns_and_proceeds(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            sha1 = self.make_security_stub(repository, cert_kind="g2", days_remaining=15)

            result = self.run_release(repository, self.make_signer(repository), {"PORTAVOZ_SIGN_IDENTITY": sha1})

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("expires in", result.stderr)
            self.assertTrue((repository / "build-called").exists())

    def test_non_developer_id_signing_certificate_fails_before_build(self):
        for override in ("0", "1"):
            with self.subTest(override=override), tempfile.TemporaryDirectory() as directory:
                repository = self.make_repository(Path(directory))
                sha1 = self.make_security_stub(repository, cert_kind="apple-development")

                result = self.run_release(
                    repository,
                    self.make_signer(repository),
                    {"PORTAVOZ_SIGN_IDENTITY": sha1, "PORTAVOZ_ALLOW_LEGACY_SUB_CA": override},
                )

                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertFalse((repository / "build-called").exists())

    def test_provisioning_profile_certificate_mismatch_fails_before_build(self):
        with tempfile.TemporaryDirectory() as directory:
            repository = self.make_repository(Path(directory))
            sha1 = self.make_security_stub(repository, cert_kind="g2", profile_matches=False)

            result = self.run_release(repository, self.make_signer(repository), {"PORTAVOZ_SIGN_IDENTITY": sha1})

            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("DeveloperCertificates", result.stderr)
            self.assertFalse((repository / "build-called").exists())

    def make_security_stub(
        self,
        repository: Path,
        *,
        cert_kind: str = "g2",
        expired: bool = False,
        days_remaining: int = 365,
        profile_matches: bool = True,
    ) -> str:
        now = datetime.now(timezone.utc)
        not_before = (now - timedelta(days=30)).strftime("%Y-%m-%dT%H:%M:%SZ")
        not_after = (
            (now - timedelta(days=1)) if expired else (now + timedelta(days=days_remaining))
        ).strftime("%Y-%m-%dT%H:%M:%SZ")
        fixture_module = (REPOSITORY / "scripts" / "signing_test_fixture.mjs").as_uri()
        payload = json.dumps(
            {
                "certKind": cert_kind,
                "notBefore": not_before,
                "notAfter": not_after,
                "profileMatches": profile_matches,
            }
        )
        script = (
            f"import {{G2_ISSUER_RDNS, LEGACY_ISSUER_RDNS, WWDR_ISSUER_RDNS, formatFindIdentityOutput, "
            f"makeProvisioningProfilePlist, makeSyntheticCertificate}} from {json.dumps(fixture_module)};"
            "const cfg = JSON.parse(process.argv[1]);"
            "const issuer = cfg.certKind === 'legacy' ? LEGACY_ISSUER_RDNS : cfg.certKind === 'apple-development' ? WWDR_ISSUER_RDNS : G2_ISSUER_RDNS;"
            "const subjectCN = cfg.certKind === 'apple-development' ? 'Apple Development: Fixture (TEAMID1234)' : 'Developer ID Application: Fixture (TEAMID1234)';"
            "const cert = makeSyntheticCertificate({subject: [['UID', 'TEAMID1234'], ['CN', subjectCN], ['OU', 'TEAMID1234'], ['O', 'Fixture'], ['C', 'US']], issuer, notBefore: cfg.notBefore, notAfter: cfg.notAfter});"
            "const other = makeSyntheticCertificate({issuer: LEGACY_ISSUER_RDNS, notBefore: cfg.notBefore, notAfter: cfg.notAfter});"
            "const profilePlist = makeProvisioningProfilePlist({developerCertificates: cfg.profileMatches ? [cert] : [other]});"
            "const findId = formatFindIdentityOutput([{sha1: cert.sha1, name: cert.name}]);"
            "process.stdout.write(JSON.stringify({sha1: cert.sha1, pem: cert.pem, findId, profilePlist}));"
        )
        generated = subprocess.run(
            [str(repository / "tools" / "node"), "--input-type=module", "-e", script, payload],
            check=True,
            capture_output=True,
            text=True,
        )
        bundle = json.loads(generated.stdout)
        tools = repository / "tools"
        find_id_path = tools / "find-identity.txt"
        pem_path = tools / "certs.pem"
        plist_path = tools / "profile.plist"
        profile_path = tools / "test.provisionprofile"
        find_id_path.write_text(bundle["findId"], encoding="utf-8")
        pem_path.write_text(bundle["pem"], encoding="utf-8")
        plist_path.write_text(bundle["profilePlist"], encoding="utf-8")
        profile_path.write_text("stub-cms-profile\n", encoding="utf-8")
        self.write_executable(
            tools / "security",
            f"""#!/bin/bash
set -euo pipefail
case "$1" in
  find-identity) cat {shlex.quote(str(find_id_path))} ;;
  find-certificate) cat {shlex.quote(str(pem_path))} ;;
  cms) cat {shlex.quote(str(plist_path))} ;;
  *) printf 'unexpected security invocation: %s\\n' "$*" >&2; exit 70 ;;
esac
""",
        )
        (tools / "default-sign-identity.txt").write_text(bundle["sha1"], encoding="utf-8")
        return bundle["sha1"]

    @staticmethod
    def generate_keypair(node_binary: Path, private_key_path: Path) -> str:
        script = (
            "const {generateKeyPairSync} = require('node:crypto');"
            "const {writeFileSync} = require('node:fs');"
            "const {privateKey, publicKey} = generateKeyPairSync('ed25519');"
            "writeFileSync(process.argv[1], privateKey.export({format: 'pem', type: 'pkcs8'}), 'utf8');"
            "process.stdout.write(publicKey.export({format: 'der', type: 'spki'}).subarray(-32).toString('base64'));"
        )
        result = subprocess.run(
            [str(node_binary), "-e", script, str(private_key_path)],
            check=True,
            capture_output=True,
            text=True,
        )
        return result.stdout.strip()

    @staticmethod
    def sign_dmg(node_binary: Path, private_key_path: Path) -> str:
        script = (
            "const {createPrivateKey, sign} = require('node:crypto');"
            "const key = createPrivateKey(require('node:fs').readFileSync(process.argv[1], 'utf8'));"
            "process.stdout.write(sign(null, Buffer.from('dmg'), key).toString('base64'));"
        )
        return subprocess.run(
            [str(node_binary), "-e", script, str(private_key_path)],
            check=True,
            capture_output=True,
            text=True,
        ).stdout

    def make_repository(self, root: Path) -> Path:
        repository = root / "repository"
        scripts = repository / "scripts"
        tools = repository / "tools"
        assets = repository / "assets"
        casks = repository / "packaging" / "Casks"
        scripts.mkdir(parents=True)
        tools.mkdir()
        assets.mkdir()
        casks.mkdir(parents=True)

        (repository / "CHANGELOG.md").write_text(
            "## 1.0.0 — May 2, 2026\n\n- **Fixes** — they help\n\n## 0.9.0 — May 1, 2026\n\n- Older\n",
            encoding="utf-8",
        )
        shutil.copy2(SCRIPT, scripts / SCRIPT.name)
        shutil.copy2(REPOSITORY / "scripts" / "release_notes.mjs", scripts / "release_notes.mjs")
        shutil.copy2(REPOSITORY / "scripts" / "entry_point.mjs", scripts / "entry_point.mjs")
        shutil.copy2(REPOSITORY / "scripts" / "ui_host.mjs", scripts / "ui_host.mjs")
        shutil.copy2(
            REPOSITORY / "scripts" / "verify_signing_identity.mjs",
            scripts / "verify_signing_identity.mjs",
        )
        shutil.copy2(REPOSITORY / "scripts" / "render-cask.sh", scripts / "render-cask.sh")
        shutil.copy2(
            REPOSITORY / "scripts" / "verify_release_appcast.mjs",
            scripts / "verify_release_appcast.mjs",
        )
        node_binary = shutil.which("node")
        if node_binary is None:
            raise AssertionError("node is required on PATH to run release tests")
        os.symlink(node_binary, tools / "node")
        public_key = self.generate_keypair(tools / "node", root / "sparkle-private-key.pem")
        (assets / "sparkle-public-key").write_text(f"{public_key}\n", encoding="utf-8")
        self.write_executable(
            tools / "git",
            f"""#!/bin/bash
set -euo pipefail
case "$*" in
  "rev-parse HEAD") printf '%s\\n' '{self.commit}' ;;
  "status --porcelain --untracked-files=no") exit 0 ;;
  *) printf 'unexpected git invocation: %s\\n' "$*" >&2; exit 70 ;;
esac
""",
        )
        self.write_executable(
            scripts / "make-app.sh",
            """#!/bin/bash
set -euo pipefail
touch build-called
mkdir -p .build/artifacts/sparkle/Sparkle/bin
cp "$GENERATE_APPCAST" .build/artifacts/sparkle/Sparkle/bin/generate_appcast
mkdir -p dist/Portavoz.app.dSYM/Contents
printf 'symbols' > dist/Portavoz.app.dSYM/Contents/Info.plist
""",
        )
        self.write_executable(
            scripts / "make-dmg.sh",
            f"""#!/bin/bash
set -euo pipefail
mkdir -p dist
printf 'dmg' > 'dist/Portavoz-{self.version}.dmg'
""",
        )
        (casks / "portavoz.rb").write_text(
            '# Template header.\ncask "portavoz" do\n  version "__VERSION__"\n  sha256 "__SHA256__"\nend\n',
            encoding="utf-8",
        )
        self.make_security_stub(repository)
        return repository

    def make_signer(
        self,
        repository: Path,
        *,
        version: str | None = None,
        build: str | None = None,
        signature: str | None = None,
        url: str | None = None,
        length: int = 3,
        minimum_system: str = "15.0",
        symlink_appcast: bool = False,
        description: str | None = None,
        corrupts_notes: bool = False,
        include_bundle_identifier: bool = True,
        bundle_identifier: str = "app.portavoz.mac",
        sign_feed: bool = True,
        private_key_path: Path | None = None,
    ) -> Path:
        signer = repository / "tools" / "generate_appcast"
        resolved_version = self.version if version is None else version
        resolved_build = self.build if build is None else build
        resolved_url = url or (
            "https://github.com/johnny4young/portavoz/releases/latest/download/"
            f"Portavoz-{self.version}.dmg"
        )
        appcast_destination = (
            '"$PWD/outside-appcast.xml"'
            if symlink_appcast
            else '"$release_dir/appcast.xml"'
        )
        link_appcast = (
            'ln -s "$PWD/outside-appcast.xml" "$release_dir/appcast.xml"'
            if symlink_appcast
            else ""
        )
        resolved_description = (
            f'<description><![CDATA[$(cat "$release_dir/Portavoz-{self.version}.html")]]></description>'
            if description is None
            else description
        )
        bundle_identifier_line = (
            f"    <sparkle:bundleIdentifier>{bundle_identifier}</sparkle:bundleIdentifier>\n"
            if include_bundle_identifier
            else ""
        )
        resolved_private_key = (
            repository.parent / "sparkle-private-key.pem"
            if private_key_path is None
            else private_key_path
        )
        resolved_signature = (
            self.sign_dmg(repository / "tools" / "node", resolved_private_key)
            if signature is None
            else signature
        )
        sign_step = ""
        if sign_feed:
            sign_step = (
                f"node -e \""
                "const fs=require('node:fs'),c=require('node:crypto');"
                "const p=process.argv[1],k=c.createPrivateKey(fs.readFileSync(process.argv[2],'utf8'));"
                "const b=fs.readFileSync(p);"
                "const s=c.sign(null,b,k).toString('base64');"
                "fs.writeFileSync(p,Buffer.concat([b,Buffer.from('<!-- sparkle-signatures:\\nedSignature: '+s+'\\nlength: '+b.length+'\\n-->\\n','utf8')]));"
                f"\" {appcast_destination} {shlex.quote(str(resolved_private_key))}"
            )
        corrupt_notes = f"""printf '\\377' > "$release_dir/Portavoz-{self.version}.html\"""" if corrupts_notes else ""
        self.write_executable(
            signer,
            f"""#!/bin/bash
# Sparkle 2.11.0+ capability marker: sparkle:bundleIdentifier
set -euo pipefail
printf '%s\\n' "$*" > signer-arguments
release_dir="${{!#}}"
cat > {appcast_destination} <<XML
<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel>
{bundle_identifier_line}    <item>
      <sparkle:version>{resolved_build}</sparkle:version>
      <sparkle:shortVersionString>{resolved_version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{minimum_system}</sparkle:minimumSystemVersion>
      {resolved_description}
      <enclosure url="{resolved_url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{resolved_signature}"/>
    </item>
  </channel>
</rss>
XML
{sign_step}
{link_appcast}
{corrupt_notes}
""",
        )
        return signer

    def run_release(
        self,
        repository: Path,
        signer: Path,
        extra_env: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        environment = os.environ.copy()
        environment.pop("PORTAVOZ_ALLOW_LEGACY_SUB_CA", None)
        default_identity = (repository / "tools" / "default-sign-identity.txt").read_text(encoding="utf-8").strip()
        environment.update(
            {
                "PATH": f"{repository / 'tools'}:/usr/bin:/bin",
                "HOME": str(repository / "home"),
                "GENERATE_APPCAST": str(signer),
                "PORTAVOZ_BUILD": self.build,
                "PORTAVOZ_NOTARY_PROFILE": "test-notary",
                "PORTAVOZ_PROVISIONING_PROFILE": str(
                    repository / "tools" / "test.provisionprofile"
                ),
                "PORTAVOZ_RELEASE_COMMIT": self.commit,
                "PORTAVOZ_SIGN_IDENTITY": default_identity,
                "PORTAVOZ_POLAR_ORGANIZATION_ID": "11111111-2222-4333-8444-555555555555",
                "PORTAVOZ_POLAR_BENEFIT_ID": "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
                "PORTAVOZ_POLAR_CHECKOUT_URL": "https://buy.polar.sh/polar_cl_test",
            }
        )
        environment.update(extra_env or {})
        return subprocess.run(
            [str(repository / "scripts" / "make-release.sh"), self.version],
            cwd=repository,
            env=environment,
            check=False,
            capture_output=True,
            text=True,
        )

    @staticmethod
    def write_executable(path: Path, contents: str) -> None:
        path.write_text(contents, encoding="utf-8")
        path.chmod(0o755)


if __name__ == "__main__":
    unittest.main()
